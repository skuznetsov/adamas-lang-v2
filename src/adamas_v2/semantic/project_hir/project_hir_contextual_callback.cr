require "./project_hir_formal_shape"
require "./project_hir_contextual_literal"

module AdamasV2
  # All handles are issued for the current candidate's captured syntax.
  # An invocation is a unique synchronous .call in the declaration.
  record ProjectHirCallbackCapture,
    read : ProjectHirNodeHandle, declaration : ProjectHirNodeHandle, type_key : ProjectHirTypeKey

  class ProjectHirCallbackEvidence
    def initialize(
      @source : ProjectHirNodeHandle,
      @parameter : ProjectHirNodeHandle,
      @input_type : ProjectHirTypeKey,
      @result : ProjectHirNodeHandle,
      @output_type : ProjectHirTypeKey,
      @invocation : ProjectHirNodeHandle,
      captures : Array(ProjectHirCallbackCapture),
      @allocation : ProjectHirNodeHandle?,
      @no_alloc_contract : ProjectHirNodeHandle?,
    )
      @captures = captures.dup
    end

    getter source, parameter, input_type, result, output_type, invocation, allocation, no_alloc_contract

    def captures : Array(ProjectHirCallbackCapture)
      @captures.dup
    end
  end

  # One candidate-local obligation. Its expression is checked only when the
  # parameter has a closed type. No expected output enters synthesis.
  private class ProjectHirContextualCallback
    alias Handle = ProjectHirNodeHandle
    alias Reason = ProjectHirFormalNotApplicableReason
    alias Failure = ProjectHirFormalNotApplicable | ProjectHirFormalApplicabilityUnknown
    alias Literal = ProjectHirContextualLiteral

    getter index : Int32
    getter input : Int32
    getter output : Int32
    getter parameter : Handle
    getter result : Handle
    getter declared_type : ProjectHirTypeKey?
    getter literal : Literal?
    property invocation : Handle?

    def initialize(
      @sources : ProjectHirSourceSnapshot, @site : ProjectDeclarationCallSite,
      @candidate : ProjectNominalNodeRef, @types : ProjectHirLocalTypes,
      @index : Int32, @input : Int32, @output : Int32,
      @source : Handle, @parameter : Handle, @result : Handle, @declared_type : ProjectHirTypeKey?,
    )
      @tree = @sources.tree_for(@source.source_ref.unit_key)
      @captures = [] of ProjectHirCallbackCapture
      @owner = @site.enclosing_callable.try { |owner| @sources.resolve(owner) }
      @signature = @owner.try { |owner| @tree.resolve(owner.children.first) }
      if contract = @signature.try(&.children.find { |ref| @tree.resolve(ref).kind.no_alloc_restriction? })
        @no_alloc_contract = handle(contract)
      end
    end

    @owner : SyntaxNode?
    @signature : SyntaxNode?
    @no_alloc_contract : Handle?
    @allocation : Handle?

    def self.prepare(
      sources : ProjectHirSourceSnapshot, site : ProjectDeclarationCallSite,
      candidate : ProjectNominalNodeRef, types : ProjectHirLocalTypes,
      index : Int32, restriction : ProjectHirFormalRestriction, source : Handle,
    ) : self | Failure
      proc = sources.resolve(source)
      unit = source.source_ref.unit_key
      tree = sources.tree_for(unit)
      unless proc.kind.proc_literal? && proc.children.size == 3
        return ProjectHirFormalNotApplicable.new(site, candidate, Reason::ArityMismatch, source)
      end
      parameter = sources.handle(unit, tree, proc.children[1])
      param = sources.resolve(parameter)
      body = tree.resolve(proc.children.last)
      if ref = param.children.first?
        declared_type = types.resolve_root_annotation(sources.handle(unit, tree, ref))
      end
      unless param.kind.proc_literal_parameter? && (param.children.empty? || declared_type) &&
             body.kind.proc_literal_body? && body.children.size == 1
        return ProjectHirFormalApplicabilityUnknown.new(site, candidate, ProjectHirFormalUnknownReason::UnsupportedCallbackBody,
          [site.call.source_ref, candidate, source.source_ref])
      end
      new(sources, site, candidate, types, index, restriction.formal_position, restriction.callback_result.not_nil!,
        source, parameter, sources.handle(unit, tree, body.children.first), declared_type)
    end

    def synthesize(input_type : ProjectHirTypeKey, evidence : Array(ProjectHirLiteralEvidence)) : ProjectHirTypeKey | Failure | Nil
      node = @sources.resolve(@result)
      if node.kind.array_literal? || node.kind.nonempty_array_literal?
        @allocation = @result
        return failure(Reason::CallbackAllocates, @result) if @no_alloc_contract
      end
      # Implicit destruction and copying of non-scalar values have no
      # effect summary in this profile.
      return unknown(@parameter) if @no_alloc_contract && !input_type.is_a?(ProjectHirPrimitiveTypeKey)
      if node.kind.var?
        return variable(node, input_type)
      elsif node.kind.call? && node.call_form.try(&.operator?)
        return operator(node, input_type, evidence)
      elsif Literal.literal?(node)
        if node.kind.nonempty_array_literal? && node.children.size == 1 && (item = @tree.resolve(node.children.first)).kind.var?
          key = variable(item, input_type)
          return key unless key.is_a?(ProjectHirTypeKey)
          array = ProjectHirApplicationTypeKey.new(ProjectHirBuiltinTypeConstructor::Array, key)
          return @types.valid?(array) ? array : unknown(@result)
        end
        literal = Literal.capture(@result, @sources, @types)
        return unknown(@result) unless literal
        @literal = literal
        return literal.known
      end
      unknown(@result)
    end

    # Ordinary argument type facts carry no effect summary. Under a
    # no alloc contract only direct scalar reads and literals are known.
    def check_argument_effects(
      arguments : Array(Handle), restrictions : Array(ProjectHirFormalRestriction),
      actual_types : Array(ProjectHirTypeKey?),
    ) : Failure?
      return nil unless @no_alloc_contract
      return unknown(@source) unless (owner = @owner) && direct_capture_frame?(owner)
      arguments.each_with_index do |argument, i|
        next if restrictions[i].callback_result
        node = @sources.resolve(argument)
        if node.kind.array_literal? || node.kind.nonempty_array_literal?
          return failure(Reason::CallbackAllocates, argument)
        end
        next if node.kind.number_literal? || node.kind.bool_literal?
        if node.kind.var? && (declaration = scalar_parameter(node))
          next if declaration.type_key == actual_types[i]
        end
        return unknown(argument)
      end
      nil
    end

    # Walk the one return expression backwards, checking the declaration's
    # rigid formal ordinals. Each argument can occur as a receiver exactly
    # once. No branch, loop, saved closure or unrelated call can hide here.
    def self.verify_uses(
      callbacks : Array(ProjectHirContextualCallback), sources : ProjectHirSourceSnapshot,
      site : ProjectDeclarationCallSite, candidate : ProjectNominalNodeRef, shape : ProjectHirFormalShape,
    ) : Failure?
      tree = sources.tree_for(candidate.unit_key)
      declaration = tree.resolve(candidate.node_ref)
      parameters = tree.resolve(declaration.children.first).children
      names = shape.restrictions.map_with_index { |_, i| tree.resolve(parameters[i]).name }
      body = tree.resolve(declaration.children.last)
      return bad_use(site, candidate, sources, tree, body) unless body.children.size == 1
      node = tree.resolve(body.children.first)
      required = shape.result_position
      shape.result_array_depth.times do
        return bad_use(site, candidate, sources, tree, node) unless node.kind.nonempty_array_literal? && node.children.size == 1
        if callbacks.first.no_alloc_contract
          return ProjectHirFormalNotApplicable.new(site, candidate, Reason::CallbackAllocates,
            sources.handle(candidate.unit_key, tree, node.ref), no_alloc_contract: callbacks.first.no_alloc_contract)
        end
        node = tree.resolve(node.children.first)
      end
      remaining = callbacks.dup
      while node.kind.call? && node.name == "call" && node.call_form.try(&.receiver_parenthesized?) && node.children.size == 2
        receiver = tree.resolve(node.children.first)
        callback = remaining.find { |entry| names[entry.index] == receiver.name }
        unless receiver.kind.var? && callback && callback.output == required
          return bad_use(site, candidate, sources, tree, node)
        end
        callback.invocation = sources.handle(candidate.unit_key, tree, node.ref)
        remaining.delete(callback)
        required = callback.input
        node = tree.resolve(node.children.last)
      end
      index = names.index(node.name) if node.kind.var?
      base = shape.restrictions[index] if index
      unless remaining.empty? && base && !base.callback_result && base.array_depth.zero? && base.formal_position == required
        return bad_use(site, candidate, sources, tree, node)
      end
      nil
    end

    protected getter no_alloc_contract

    private def self.bad_use(site, candidate, sources, tree, node)
      ProjectHirFormalNotApplicable.new(site, candidate, Reason::CallbackUseMismatch,
        sources.handle(candidate.unit_key, tree, node.ref))
    end

    def evidence(solved : Hash(Int32, ProjectHirTypeKey)) : ProjectHirCallbackEvidence
      ProjectHirCallbackEvidence.new(@source, @parameter, solved[@input], @result, solved[@output],
        @invocation.not_nil!, @captures, @allocation, @no_alloc_contract)
    end

    # A captured name must have exactly one live scalar declaration in a
    # direct root frame. The inventory alone cannot exclude an intervening
    # block, a second Proc or an assignment that changed its type.
    private def variable(node : SyntaxNode, input_type : ProjectHirTypeKey) : ProjectHirTypeKey | Failure
      return input_type if node.name == @sources.resolve(@parameter).name
      if capture = scalar_parameter(node)
        @captures << capture
        return capture.type_key
      end
      failure(Reason::CallbackCaptureUnsafe, handle(node.ref))
    end

    # A name-shaped read alone can also denote an implicit call. Match
    # the exact typed parameter before trusting a scalar argument fact.
    private def scalar_parameter(node : SyntaxNode) : ProjectHirCallbackCapture?
      owner = @owner
      signature = @signature
      return nil unless owner && signature && direct_capture_frame?(owner)
      signature.children.each do |ref|
        param = @tree.resolve(ref)
        next unless (param.kind.method_parameter? || param.kind.parameter?) && param.name == node.name &&
                    param.children.size == 1 && !param.external_parameter_name
        key = @types.resolve_root_annotation(handle(param.children.first))
        if key.is_a?(ProjectHirPrimitiveTypeKey)
          return ProjectHirCallbackCapture.new(handle(node.ref), handle(ref), key)
        end
      end
      nil
    end

    private def direct_capture_frame?(owner : SyntaxNode) : Bool
      body = @tree.resolve(owner.children.last)
      return false unless body.children.size == 1
      statement = @tree.resolve(body.children.first)
      statement.ref == @site.call.source_ref.node_ref
    end

    # Only a primitive Int32 binary operation on two checked atoms. A
    # receiver call spelled like an operator has no such authority.
    private def operator(node : SyntaxNode, input_type : ProjectHirTypeKey, evidence : Array(ProjectHirLiteralEvidence)) : ProjectHirTypeKey | Failure
      return unknown(@result) unless node.children.size == 2 && node.name.in?("+", "-", "*", "<", ">", "<=", ">=", "==", "!=")
      integer = ProjectHirPrimitiveTypeKey.new(ProjectHirPrimitiveType::Int32)
      return unknown(@result) unless @types.valid?(integer)
      node.children.each do |ref|
        operand = @tree.resolve(ref)
        source = handle(ref)
        if operand.kind.var?
          actual = variable(operand, input_type)
          return actual unless actual.is_a?(ProjectHirTypeKey)
          return failure(Reason::CallbackOperandMismatch, source) unless actual == integer
        elsif operand.kind.number_literal?
          literal = Literal.capture(source, @sources, @types)
          return unknown(source) unless literal
          if issue = literal.check(integer, evidence)
            return ProjectHirFormalNotApplicable.new(@site, @candidate, issue.reason, issue.literal, literal_target: issue.target)
          end
        else
          return unknown(source)
        end
      end
      node.name.in?("+", "-", "*") ? integer : ProjectHirPrimitiveTypeKey.new(ProjectHirPrimitiveType::Bool)
    end

    private def handle(ref : NodeRef) : Handle
      @sources.handle(@source.source_ref.unit_key, @tree, ref)
    end

    private def failure(reason : Reason, node : Handle) : ProjectHirFormalNotApplicable
      ProjectHirFormalNotApplicable.new(@site, @candidate, reason, node, no_alloc_contract: @no_alloc_contract)
    end

    private def unknown(node : Handle) : ProjectHirFormalApplicabilityUnknown
      ProjectHirFormalApplicabilityUnknown.new(@site, @candidate, ProjectHirFormalUnknownReason::UnsupportedCallbackBody,
        [@site.call.source_ref, @candidate, node.source_ref])
    end
  end
end
