require "./project_scalar_effect_check"
require "./project_native_core_bindings"
require "./scalar_emission_plan"

module AdamasV2
  # A closed program has one source revision, one callable table, and one
  # scalar ABI. Only the builder sees the declarations and the mutable graph.
  # There is no entry point that accepts pre-lowered bodies or external refs.
  private class MixedStackPlan
    getter main : ScalarTree
    @entries : Hash(FunctionRef, ScalarEmissionEntry)
    @outputs : Set(NodeRef)

    private def initialize(@main : ScalarTree, @entries : Hash(FunctionRef, ScalarEmissionEntry), @outputs : Set(NodeRef))
    end

    def self.build(origins : ProjectSourceOrigins, profile : ScalarStackObjectProfile,
                   admission : ProjectNativeMacroCallAdmission, environment : PinnedCrystalSourceEnvironment?) : MixedStackPlan
      unless origins.origin_count == 1 && profile.mixed? && profile.tree.same?(origins.root_origin.tree)
        raise ArgumentError.new("mixed object proof requires one sealed source")
      end
      builder = MixedStackLowering.new(origins, profile, admission, environment)
      new(builder.lower, builder.entries, builder.outputs)
    end

    def callable_entries : Array(ScalarEmissionEntry)
      @entries.values
    end

    def resolve(target : ScalarCallTarget) : ScalarEmissionEntry
      ref = target.function_ref || raise ArgumentError.new("mixed call has no function identity")
      @entries[ref]? || raise ArgumentError.new("mixed call target belongs to another program")
    end

    def prints? : Bool
      !@outputs.empty?
    end

    def prints?(ref : NodeRef) : Bool
      @outputs.includes?(ref)
    end
  end

  private class MixedStackLowering < ScalarCallResolver
    private INHERITED_NAMES = (PinnedCrystalMacroProfileRows.object_instance_def_stops +
                               PinnedCrystalMacroProfileRows.reference_instance_def_stops).to_set

    private record Declaration, name : String, reference : FunctionRef, definition : SyntaxNode,
      receiver : ScalarStackObjectProfile::Shape?, parameters : Array(ScalarParameter),
      result : ScalarValueType, marker : NodeRef?, raise_marker : NodeRef?

    getter entries = {} of FunctionRef => ScalarEmissionEntry
    getter outputs = Set(NodeRef).new
    @tree : SyntaxTree
    @owner = FunctionProgramOwner.issue
    @budget = ScalarCompileBudget.new
    @declarations = {} of String => Declaration
    @functions = {} of FunctionRef => Declaration
    @active = [] of Declaration
    @peaks = {} of FunctionRef => Int32

    def initialize(@origins : ProjectSourceOrigins, @profile : ScalarStackObjectProfile,
                   @admission : ProjectNativeMacroCallAdmission, @environment : PinnedCrystalSourceEnvironment?)
      @tree = @profile.tree
    end

    def lower : ScalarTree
      root = @tree.resolve(@tree.root)
      @budget.consume!(root.span, @tree.node_count.to_i32)
      statements = [] of NodeRef
      refs = root.kind.expressions? ? root.children : [root.ref]
      refs.each do |ref|
        next if @profile.owns?(ref)
        node = @tree.resolve(ref)
        if node.kind.function_def?
          declare(node, nil)
        else
          statements << ref
        end
      end
      @profile.methods.each { |ref, shape| declare(@tree.resolve(ref), shape) }
      # A nested or otherwise unsupported declaration must not disappear
      # when a different entry point selects this lowering.
      owned = @functions.values.flat_map { |decl| [decl.marker, decl.raise_marker].compact }.to_set
      @tree.nodes.each do |node|
        if node.kind.no_alloc_restriction? && !owned.includes?(node.ref)
          refuse(node.span, "unbound no alloc declaration")
        elsif node.kind.no_raise_restriction? && !owned.includes?(node.ref)
          refuse(node.span, "unbound no raise declaration")
        end
      end
      @profile.validate_invariants!(@budget)
      @functions.each_value do |decl|
        if decl.marker || decl.raise_marker || ScalarContractSyntax.contains?(@tree, [decl.definition.ref])
          prove(decl, decl.definition.span)
        end
      end
      lower_main(statements)
    rescue error : ScalarContractError
      raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidContract, error.message.not_nil!, error.span)
    end

    private def declare(node : SyntaxNode, receiver : ScalarStackObjectProfile::Shape?) : Nil
      name = node.name || refuse(node.span, "anonymous callable")
      name = "#{receiver.owner}##{name}" if receiver
      refuse(node.span, "duplicate declaration #{name}") if @declarations.has_key?(name)
      refuse(node.span, "unsupported declaration #{name}") unless node.children.size == 2
      signature, body = node.children.map { |ref| @tree.resolve(ref) }
      unless receiver ? (signature.kind.method_signature? && body.kind.method_body?) : signature.kind.function_signature?
        refuse(node.span, "unsupported signature of #{name}")
      end
      refs = signature.children
      raise_marker = refs.pop if refs.last?.try { |ref| @tree.resolve(ref).kind.no_raise_restriction? }
      marker = refs.pop if refs.last?.try { |ref| @tree.resolve(ref).kind.no_alloc_restriction? }
      result = refs.last?.try { |ref| @profile.field_type(@tree.resolve(ref)) }
      refuse(signature.span, "#{name} requires an explicit scalar result") unless result
      parameters = refs.first(refs.size - 1).map do |ref|
        param = @tree.resolve(ref)
        expected = receiver ? param.kind.method_parameter? : param.kind.parameter?
        type = @profile.field_type(@tree.resolve(param.children.first)) if param.children.size == 1
        unless expected && type && (key = param.name) && (span = param.name_span)
          refuse(param.span, "#{name} requires named scalar parameters")
        end
        ScalarParameter.new(key, type, span, ref)
      end
      reference = FunctionRef.new(@owner, @functions.size.to_i64)
      decl = Declaration.new(name, reference, node, receiver, parameters, result, marker, raise_marker)
      @declarations[name] = @functions[reference] = decl
    end

    def declared_function?(name : String) : Bool
      @declarations.has_key?(name)
    end

    def resolve(name : String, argument_count : Int32, span : SourceSpan) : ScalarResolvedCall
      if (receiver = @active.last?.try(&.receiver)) &&
         (@declarations.has_key?("#{receiver.owner}##{name}") || INHERITED_NAMES.includes?(name))
        refuse(span, "implicit receiver call '#{name}' could shadow a root function")
      end
      target = @declarations[name]? || refuse(span, "unknown #{operation_effect.description} effect of call '#{name}'")
      refuse(span, "wrong argument count for #{name}") unless target.parameters.size == argument_count
      ScalarResolvedCall.new(target.reference, target.parameters.map(&.value_type), target.result)
    end

    # Receiver fields are passed by value, in initializer order. There is no
    # address to store, return or retain. Only explicit arguments use the
    # caller's argument list and source spans.
    private def parameters(decl : Declaration) : Array(ScalarParameter)
      shape = decl.receiver || return decl.parameters
      signature = @tree.resolve(shape.initializer)
      fields = shape.fields
      signature.children.map_with_index do |ref, i|
        param = @tree.resolve(ref)
        ScalarParameter.new("@#{fields[i]}", shape.field_type(i), param.name_span || param.span, ref)
      end + decl.parameters
    end

    private def prove(decl : Declaration, site : SourceSpan) : Int32
      if cached = @peaks[decl.reference]?
        return cached
      end
      if @active.any? { |current| current.reference == decl.reference }
        refuse(site, "recursive mixed call to #{decl.name} has no bounded stack proof")
      end
      @budget.enter_lower_node!(site)
      @active << decl
      begin
        body = @tree.resolve(decl.definition.children.last)
        roots = body.children.flat_map do |ref|
          child = @tree.resolve(ref)
          child.kind.expressions? ? child.children : [ref]
        end
        args = parameters(decl)
        result = lower_roots(roots, args)
        refuse(body.span, "result differs from the declared #{decl.result}") unless result.result_type == decl.result
        peak = live_peak(result)
        slot = decl.reference.slot.to_i32
        @entries[decl.reference] = ScalarEmissionEntry.issue(decl.reference, slot, "adamas_mixed_#{slot}",
          result, args.map(&.value_type), decl.result)
        @peaks[decl.reference] = peak
      ensure
        @active.pop
        @budget.leave_lower_node!
      end
    end

    # Sibling calls run in sequence. Their storage can be reused after
    # return, while every slot in the caller stays live for the full call.
    private def live_peak(tree : ScalarTree) : Int32
      peak = tree.stack_object_bytes
      tree.nodes.each do |node|
        next if ProjectScalarEffectCheck.closed_primitive?(node.kind)
        unless (node.kind.stack_method_call? || node.kind.function_call?) &&
               (ref = node.function_ref) && (decl = @functions[ref]?)
          refuse(node.span, "unproved #{operation_effect.description} effect of #{node.kind}")
        end
        shape = node.kind.stack_method_call? ? tree.stack_receiver(node.ref) : nil
        unless shape == decl.receiver && node.call_result_type == decl.result &&
               node.name == decl.definition.name && node.children.size == decl.parameters.size &&
               node.children.each_with_index.all? { |arg, i| tree.value_type(arg) == decl.parameters[i].value_type }
          refuse(node.span, "call does not match the exact receiver and signature")
        end
        combined = tree.stack_object_bytes + prove(decl, node.span)
        if combined > ScalarStackObjectProfile::MAX_BYTES
          refuse(node.span, "call to #{decl.name} needs #{combined} live object bytes, limit is #{ScalarStackObjectProfile::MAX_BYTES}")
        end
        peak = Math.max(peak, combined)
      end
      peak
    end

    private def lower_main(refs : Array(NodeRef)) : ScalarTree
      outputs = [] of Int32
      roots = refs.map_with_index do |ref, i|
        node = @tree.resolve(ref)
        next ref unless node.kind.call? && node.name == "puts" && node.call_form.try(&.parenthesized_direct?) && !declared_function?("puts")
        unless node.children.size == 1 && !@admission.refusal_for_revision_call(@tree.revision, @tree, node)
          refuse(node.span, "root puts requires one direct argument")
        end
        if outputs.empty?
          environment = @environment || refuse(node.span, "root puts requires the pinned Crystal source profile")
          ProjectNativeCoreBindingSet.validate_scalar_puts!(environment, @origins)
        end
        outputs << i
        node.children.first
      end
      main = lower_roots(roots, [] of ScalarParameter)
      children = main.resolve(main.root).children
      outputs.each do |i|
        arg = children[i]
        refuse(main.resolve(arg).span, "root puts requires an Int32") unless main.value_type(arg).int32?
        @outputs << arg
      end
      live_peak(main)
      unless main.result_type.no_value? || main.result_type.bool? || main.result_type.int32?
        refuse(span_for(roots), "mixed executable result must be Int32, Bool or empty")
      end
      main
    end

    private def span_for(roots : Array(NodeRef)) : SourceSpan
      return SourceSpan.new(@tree.revision, 0_i64, 0_i64) if roots.empty?
      SourceSpan.new(@tree.revision, @tree.resolve(roots.first).span.start_byte, @tree.resolve(roots.last).span.end_byte)
    end

    private def lower_roots(roots : Array(NodeRef), args : Array(ScalarParameter)) : ScalarTree
      span = span_for(roots)
      lowered = ScalarLowerer.new(@tree.revision, macro_call_admission: @admission).lower_roots(
        @tree, roots, span, args, self, @budget, stack_object_profile: @profile,
        contract_result: @active.last?.try(&.result))
      if tree = lowered.tree
        return tree
      end
      diagnostic = lowered.diagnostic.not_nil!
      location = diagnostic.range.as?(SourceSpan) || span
      if diagnostic.code.budget_exceeded? || diagnostic.code.invalid_contract? || @active.empty?
        raise NativeBackendAbort.new(diagnostic.code, diagnostic.message, location)
      end
      reason = if diagnostic.code.unsupported_syntax? || diagnostic.code.unresolved_implicit_call?
                 ProjectScalarEffectCheck.source_reason(@tree, location, diagnostic, @budget, operation_effect)
               else
                 diagnostic.message
               end
      refuse(location, reason)
    end

    private def active_effect : ScalarEffect?
      @active.each do |decl|
        return ScalarEffect::NoAlloc if decl.marker
        return ScalarEffect::NoRaise if decl.raise_marker
      end
      return ScalarEffect::NoAlloc if @tree.nodes.any?(&.kind.no_alloc_restriction?)
      return ScalarEffect::NoRaise if @tree.nodes.any?(&.kind.no_raise_restriction?)
      nil
    end

    private def operation_effect : ScalarEffect
      active_effect || ScalarEffect::NoAlloc
    end

    private def refuse(span : SourceSpan, reason : String) : NoReturn
      path = @active.empty? ? "mixed program" : @active.map(&.name).join(" -> ")
      unless effect = active_effect
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidContract, "cannot check contracts for #{path}: #{reason}", span)
      end
      raise NativeBackendAbort.new(effect.diagnostic_code, "cannot prove #{effect.label} for #{path}: #{reason}", span)
    end
  end
end
