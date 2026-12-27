require "set"

module AdamasV2
  class ScalarCompileBudget
    MAX_ITEMS              = 100_000
    MAX_ACTIVE_LOWER_NODES =     512

    @used : Int32
    @active_lower_nodes : Int32

    def initialize
      @used = 0
      @active_lower_nodes = 0
    end

    def consume!(span : SourceSpan, count : Int32 = 1) : Nil
      raise ArgumentError.new("compile budget count must be positive") if count <= 0
      raise ScalarBudgetExceeded.new(span) unless @used <= MAX_ITEMS - count

      @used += count
    end

    def used : Int32
      @used
    end

    # Bound the combined recursive descent through source expressions and
    # callable demands. Graph-demanded lowerers share this budget, so nested
    # bodies consume the same active-depth allowance.
    def enter_lower_node!(span : SourceSpan) : Nil
      if @active_lower_nodes >= MAX_ACTIVE_LOWER_NODES
        raise ScalarBudgetExceeded.new(span, "active scalar lower-node depth exceeds #{MAX_ACTIVE_LOWER_NODES}")
      end

      @active_lower_nodes += 1
    end

    def leave_lower_node! : Nil
      raise ArgumentError.new("active scalar lower-node count underflow") unless @active_lower_nodes > 0

      @active_lower_nodes -= 1
    end
  end

  class ScalarBudgetExceeded < Exception
    getter range : SourceSpan

    def initialize(
      @range : SourceSpan,
      message : String = "aggregate scalar function compilation budget exceeded",
    )
      super(message)
    end
  end

  class ScalarCallResolutionError < Exception
    getter diagnostic : NativeDiagnostic

    def initialize(@diagnostic : NativeDiagnostic)
      super(@diagnostic.message)
    end
  end

  class ScalarParameter
    getter name : String
    getter value_type : ScalarValueType
    getter name_span : SourceSpan
    getter syntax_ref : NodeRef

    def initialize(@name : String, @value_type : ScalarValueType, @name_span : SourceSpan, @syntax_ref : NodeRef)
      raise ArgumentError.new("scalar parameter name cannot be empty") if @name.empty?
      raise ArgumentError.new("scalar parameter cannot have NoValue type") if @value_type.no_value?
    end
  end

  class ScalarResolvedCall
    getter reference : FunctionRef
    getter result_type : ScalarValueType
    getter failure_type : ScalarValueType?
    getter failure_domain : DeclaredFailureDomain?

    @parameter_types : Array(ScalarValueType)

    def initialize(
      @reference : FunctionRef,
      parameter_types : Array(ScalarValueType),
      @result_type : ScalarValueType,
      @failure_type : ScalarValueType? = nil,
      @failure_domain : DeclaredFailureDomain? = nil,
    )
      @parameter_types = parameter_types.dup
      raise ArgumentError.new("function call result type must carry a value") if @result_type.no_value?
      raise ArgumentError.new("function parameter types must carry values") if @parameter_types.any?(&.no_value?)
      if (failure_type = @failure_type) && !failure_type.typed_failure_payload? && !(failure_type.enum_value? && @failure_domain)
        raise ArgumentError.new("function error type is outside the typed scalar failure slice")
      end
    end

    def parameter_types : Array(ScalarValueType)
      @parameter_types.dup
    end
  end

  # Result of the explicit-owner method lane. A failed resolution carries no
  # reference or result type, so callers cannot accidentally treat a diagnostic
  # as a partially valid table entry.
  class NominalStaticMethodResolution
    getter reference : NominalStaticMethodRef?
    getter result_type : ScalarValueType?
    getter diagnostic : NativeDiagnostic?
    @parameter_types : Array(ScalarValueType)

    def initialize(
      @reference : NominalStaticMethodRef?,
      @result_type : ScalarValueType?,
      parameter_types : Array(ScalarValueType),
      @diagnostic : NativeDiagnostic?,
    )
      @parameter_types = parameter_types.dup
      if @diagnostic.nil?
        unless @reference && @result_type && !@result_type.not_nil!.no_value?
          raise ArgumentError.new("resolved nominal method requires a reference and value result type")
        end
        raise ArgumentError.new("nominal method parameters must carry values") if @parameter_types.any?(&.no_value?)
      else
        unless @reference.nil? && @result_type.nil? && @parameter_types.empty?
          raise ArgumentError.new("unavailable nominal method cannot carry a target or signature")
        end
      end
    end

    def parameter_types : Array(ScalarValueType)
      @parameter_types.dup
    end

    def success? : Bool
      @diagnostic.nil?
    end
  end

  abstract class ScalarCallResolver
    abstract def resolve(name : String, argument_count : Int32, span : SourceSpan) : ScalarResolvedCall

    # Contextual failure forms never claim a user-declared function name.
    def declared_function?(_name : String) : Bool
      false
    end

    # Diagnostic queries must not register a call or consume lowering budget.
    def fallible_zero_argument_function?(_name : String) : Bool
      false
    end

    def zero_argument_function?(_name : String) : Bool
      false
    end
  end

  class ScalarFunction
    getter reference : FunctionRef
    getter name : String
    getter name_span : SourceSpan
    getter definition_span : SourceSpan
    getter result_type : ScalarValueType
    getter body : ScalarTree
    getter definition_ref : NodeRef

    def initialize(
      @reference : FunctionRef,
      @name : String,
      @name_span : SourceSpan,
      @definition_span : SourceSpan,
      parameters : Array(ScalarParameter),
      @result_type : ScalarValueType,
      @body : ScalarTree,
      @definition_ref : NodeRef,
    )
      @parameters = parameters.dup
      raise ArgumentError.new("scalar function name cannot be empty") if @name.empty?
      raise ArgumentError.new("scalar function result type must carry a value") if @result_type.no_value?
    end

    def parameters : Array(ScalarParameter)
      @parameters.dup
    end
  end

  # A fully typed, immutable source program. Raw declarations and unresolved
  # signatures never cross this publication boundary.
  class ScalarProgram
    getter revision : SourceRevision
    getter syntax_tree : SyntaxTree
    getter main : ScalarTree
    getter owner : FunctionProgramOwner
    getter nominal_method_index : NominalStaticMethodIndex?

    @functions : Array(ScalarFunction)
    @syntax_node_count : Int64
    @parse_result : ParseResult?
    @nominal_snapshot : NominalIndexSnapshot?
    @owner_context_certificate : OwnerContextCertificate?

    def initialize(
      @revision : SourceRevision,
      @syntax_tree : SyntaxTree,
      @main : ScalarTree,
      @owner : FunctionProgramOwner,
      functions : Array(ScalarFunction),
      @parse_result : ParseResult? = nil,
      @nominal_snapshot : NominalIndexSnapshot? = nil,
      @owner_context_certificate : OwnerContextCertificate? = nil,
      @nominal_method_index : NominalStaticMethodIndex? = nil,
    )
      @functions = functions.dup
      @syntax_node_count = @syntax_tree.nodes.size.to_i64
      validate!
    end

    def functions : Array(ScalarFunction)
      @functions.dup
    end

    def resolve(reference : FunctionRef) : ScalarFunction
      reference.validate_for!(@owner, @functions.size.to_i64)
      function = @functions[reference.slot.to_i32]
      unless function.reference == reference
        raise ArgumentError.new("function table entry does not match its reference")
      end
      function
    end

    # The single-unit API skips unreachable definitions. Only a sealed
    # project can certify an effect on an unused declaration or its helpers.
    def self.unchecked_effect(tree : SyntaxTree) : NativeDiagnostic?
      return unless tree.language_profile.experimental_adamas?
      tree.nodes.each do |node|
        if ScalarScopeSyntax.obligation?(tree, node)
          return NativeDiagnostic.new(NativeDiagnosticCode::UnsupportedSyntax,
            "#{node.name} requires checked project lowering", node.span)
        elsif node.kind.no_raise_restriction?
          return NativeDiagnostic.new(NativeDiagnosticCode::NoRaiseUnproven,
            "no raise requires checked project lowering", node.span)
        elsif node.kind.no_alloc_restriction?
          return NativeDiagnostic.new(NativeDiagnosticCode::NoAllocUnproven,
            "no alloc requires checked project lowering", node.span)
        end
      end
      nil
    end

    def validate! : Nil
      raise ArgumentError.new("scalar program source must have valid UTF-8") unless @revision.valid_utf8?
      unless @syntax_tree.revision.id == @revision.id && @main.revision.id == @revision.id
        raise ArgumentError.new("scalar program trees must use its source revision")
      end
      raise ArgumentError.new("function count exceeds supported indexing") if @functions.size > Int32::MAX

      if diagnostic = ScalarProgram.unchecked_effect(@syntax_tree)
        raise ArgumentError.new(diagnostic.message)
      end
      validate_nominal_context!

      arenas = Set(ArenaId).new
      unless arenas.add?(@main.arena_id)
        raise ArgumentError.new("scalar program trees must have distinct arenas")
      end
      if index = @nominal_method_index
        index.records.each do |record|
          unless record.body.revision.id == @revision.id && arenas.add?(record.body.arena_id)
            raise ArgumentError.new("nominal method bodies must use distinct arenas on the program revision")
          end
        end
      end
      top_level_refs = all_top_level_refs
      top_level_function_refs = Set(NodeRef).new(top_level_refs.select do |ref|
        @syntax_tree.resolve(ref).kind.function_def?
      end)
      seen_function_names = Set(String).new
      seen_definition_refs = Set(NodeRef).new
      validate_sequence_source!(@main, main_statement_refs)

      @functions.each_with_index do |function, slot|
        function.reference.validate_for!(@owner, @functions.size.to_i64)
        unless function.reference.slot == slot.to_i64
          raise ArgumentError.new("function table slots must be contiguous and ordered")
        end
        unless seen_function_names.add?(function.name) && seen_definition_refs.add?(function.definition_ref)
          raise ArgumentError.new("typed function names and source definitions must be unique")
        end
        unless function.name_span.start_byte >= function.definition_span.start_byte &&
               function.name_span.end_byte <= function.definition_span.end_byte
          raise ArgumentError.new("function name span must be within its definition")
        end
        function.name_span.validate_for!(@revision)
        function.definition_span.validate_for!(@revision)
        unless top_level_function_refs.includes?(function.definition_ref)
          raise ArgumentError.new("typed function must refer to a top-level source definition")
        end
        unless function.body.revision.id == @revision.id && arenas.add?(function.body.arena_id)
          raise ArgumentError.new("function bodies must use distinct arenas on the program revision")
        end

        definition = @syntax_tree.resolve(function.definition_ref)
        unless definition.kind.function_def? && definition.name == function.name &&
               same_span?(definition.span, function.definition_span) &&
               same_span?(definition.name_span.not_nil!, function.name_span)
          raise ArgumentError.new("function record does not match its source definition")
        end
        validate_signature!(function, definition)
        validate_parameter_prefix!(function)
        validate_function_body_source!(function, definition)
        unless function.body.result_type == function.result_type
          raise ArgumentError.new("function body result type differs from its declaration")
        end
      end

      validate_calls!(@main)
      @functions.each { |function| validate_calls!(function.body) }
      if index = @nominal_method_index
        index.records.each { |record| validate_calls!(record.body) }
      end
    end

    private def validate_signature!(function : ScalarFunction, definition : SyntaxNode) : Nil
      definition_children = definition.children
      unless definition.kind.function_def? && definition_children.size == 2
        raise ArgumentError.new("typed function source has an invalid definition shape")
      end
      signature = @syntax_tree.resolve(definition_children[0])
      signature_children = signature.children
      parameters = function.parameters
      unless signature.kind.function_signature? && signature_children.size == parameters.size + 1
        raise ArgumentError.new("function signature shape differs from its typed record")
      end

      parameters.each_with_index do |parameter, index|
        parameter.name_span.validate_for!(@revision)
        parameter.syntax_ref.validate_for!(@syntax_tree.arena_id, @syntax_node_count)
        syntax_parameter = @syntax_tree.resolve(signature_children[index])
        syntax_type = @syntax_tree.resolve(syntax_parameter.children.first)
        unless syntax_parameter.kind.parameter? && syntax_parameter.name == parameter.name &&
               same_span?(syntax_parameter.name_span.not_nil!, parameter.name_span) &&
               scalar_source_type_matches?(syntax_type, parameter.value_type) &&
               syntax_parameter.ref == parameter.syntax_ref
          raise ArgumentError.new("typed parameter does not match its source signature")
        end
      end

      result_syntax = @syntax_tree.resolve(signature_children.last)
      unless scalar_source_type_matches?(result_syntax, function.result_type)
        raise ArgumentError.new("typed result does not match its source signature")
      end
    end

    private def scalar_source_type_matches?(syntax_type : SyntaxNode, expected : ScalarValueType) : Bool
      expected_name = expected.to_s
      return syntax_type.value == expected_name if syntax_type.kind.type_name?
      return false unless syntax_type.kind.path? && !syntax_type.path_is_absolute

      segments = syntax_type.children
      return false unless segments.size == 1

      segment = @syntax_tree.resolve(segments.first)
      segment.kind.path_segment? && segment.name == expected_name
    end

    private def validate_parameter_prefix!(function : ScalarFunction) : Nil
      names = function.body.local_names
      types = function.body.local_types
      count = function.parameters.size
      unless names.size == types.size && names.size == function.body.local_count && names.size >= count
        raise ArgumentError.new("function body local metadata is incomplete")
      end
      parameters = function.parameters
      parameters.each_with_index do |parameter, index|
        unless names[index] == parameter.name && types[index] == parameter.value_type
          raise ArgumentError.new("function parameter slots must match the ordered signature")
        end
      end
    end

    private def validate_calls!(tree : ScalarTree) : Nil
      syntax_count = @syntax_node_count
      tree.nodes.each do |node|
        next unless node.kind.function_call?

        call_target = node.call_target || raise ArgumentError.new("FunctionCall has no target reference")
        syntax_ref = node.function_syntax_ref || raise ArgumentError.new("FunctionCall has no source call reference")
        syntax_ref.validate_for!(@syntax_tree.arena_id, syntax_count)
        syntax_call = @syntax_tree.resolve(syntax_ref)
        name_span = node.function_name_span || raise ArgumentError.new("FunctionCall has no source name span")
        name_span.validate_for!(@revision)
        syntax_name_span = syntax_call.name_span
        call_form = syntax_call.call_form
        unless syntax_call.kind.call? && call_form && syntax_call.name == node.name && syntax_name_span &&
               same_span?(syntax_name_span, name_span) && same_span?(syntax_call.span, node.span)
          raise ArgumentError.new("FunctionCall does not match its source call")
        end

        case reference = call_target.reference
        when FunctionRef
          target = resolve(reference) # owner and bounds are checked before table access
          unless call_form.parenthesized_direct? && node.name == target.name && node.call_result_type == target.result_type
            raise ArgumentError.new("FunctionCall function target differs from its direct source call")
          end
          validate_function_call_arguments!(tree, node, syntax_call, target.parameters.map(&.value_type))
        when NominalStaticMethodRef
          validate_nominal_static_method_call!(tree, node, syntax_call, reference, name_span, call_form)
        end
      end
    end

    private def validate_nominal_static_method_call!(
      tree : ScalarTree,
      node : ScalarNode,
      syntax_call : SyntaxNode,
      reference : NominalStaticMethodRef,
      name_span : SourceSpan,
      call_form : CallForm,
    ) : Nil
      unless call_form.receiver_parenthesized? && !syntax_call.children.empty?
        raise ArgumentError.new("nominal static method call must be an explicit receiver call")
      end
      parse_result = @parse_result || raise ArgumentError.new("nominal static method call has no bound parse result")
      index = @nominal_method_index || raise ArgumentError.new("nominal static method call has no bound method index")
      owner_ref = syntax_call.children.first
      argument_count = (syntax_call.children.size - 1).to_i32
      method_name = node.name || raise ArgumentError.new("nominal static method call has no name")
      resolution = index.resolve_source_call(
        parse_result,
        owner_ref,
        syntax_call.ref,
        method_name,
        argument_count,
        node.span,
        name_span
      )
      unless resolution.success? && resolution.reference == reference && resolution.result_type == node.call_result_type
        raise ArgumentError.new("nominal static method target does not match its authenticated source owner and member")
      end
      validate_nominal_call_arguments!(tree, node, syntax_call, resolution.parameter_types)
    end

    private def validate_nominal_call_arguments!(
      tree : ScalarTree,
      node : ScalarNode,
      syntax_call : SyntaxNode,
      parameter_types : Array(ScalarValueType),
    ) : Nil
      arguments = node.children
      syntax_children = syntax_call.children
      unless syntax_children.size == arguments.size + 1 && arguments.size == parameter_types.size
        raise ArgumentError.new("nominal method argument count differs from its exact target signature")
      end
      arguments.each_with_index do |argument, index|
        scalar_argument = tree.resolve(argument)
        source_argument = @syntax_tree.resolve(syntax_children[index + 1])
        unless same_span?(scalar_argument.span, source_argument.span) && tree.value_type(argument) == parameter_types[index]
          raise ArgumentError.new("nominal method argument differs from its exact source span or parameter type")
        end
      end
    end

    private def validate_function_call_arguments!(
      tree : ScalarTree,
      node : ScalarNode,
      syntax_call : SyntaxNode,
      parameter_types : Array(ScalarValueType),
    ) : Nil
      arguments = node.children
      syntax_arguments = syntax_call.children
      unless arguments.size == parameter_types.size && syntax_arguments.size == arguments.size
        raise ArgumentError.new("FunctionCall argument count differs from its target")
      end
      arguments.each_with_index do |argument, index|
        ir_argument = tree.resolve(argument)
        syntax_argument = @syntax_tree.resolve(syntax_arguments[index])
        unless same_span?(ir_argument.span, syntax_argument.span) && tree.value_type(argument) == parameter_types[index]
          raise ArgumentError.new("FunctionCall argument type differs from its target")
        end
      end
    end

    private def main_statement_refs : Array(NodeRef)
      covered_nominal_refs = certified_nominal_declaration_refs
      all_top_level_refs.reject do |ref|
        node = @syntax_tree.resolve(ref)
        node.kind.function_def? || (node.kind.class_def? && covered_nominal_refs.includes?(ref))
      end
    end

    private def certified_nominal_declaration_refs : Array(NodeRef)
      index = @nominal_method_index
      return [] of NodeRef unless index

      parse_result = @parse_result || raise ArgumentError.new("nominal declaration partition has no bound parse result")
      refs = index.certified_nominal_declaration_refs(parse_result)
      record_refs = index.records.map(&.owner_declaration_ref)
      unless Set(NodeRef).new(refs) == Set(NodeRef).new(record_refs)
        raise ArgumentError.new("nominal index declaration refs differ from its immutable records")
      end
      raise ArgumentError.new("nominal method index returned duplicate owner declarations") unless refs.uniq.size == refs.size
      top_level = Set(NodeRef).new(all_top_level_refs)
      source_class_refs = all_top_level_refs.select { |ref| @syntax_tree.resolve(ref).kind.class_def? }
      unless Set(NodeRef).new(source_class_refs) == Set(NodeRef).new(refs)
        raise ArgumentError.new("nominal index must cover every direct top-level ClassDef exactly once")
      end
      refs.each do |ref|
        ref.validate_for!(@syntax_tree.arena_id, @syntax_node_count)
        unless top_level.includes?(ref) && @syntax_tree.resolve(ref).kind.class_def?
          raise ArgumentError.new("nominal index may consume only direct top-level ClassDef nodes")
        end
      end
      refs
    end

    private def validate_nominal_context! : Nil
      supplied = [!@parse_result.nil?, !@nominal_snapshot.nil?, !@owner_context_certificate.nil?, !@nominal_method_index.nil?]
      if supplied.none?
        return
      end
      unless supplied.all?
        raise ArgumentError.new("nominal program context must be supplied as one complete binding")
      end

      parse_result = @parse_result.not_nil!
      snapshot = @nominal_snapshot.not_nil!
      certificate = @owner_context_certificate.not_nil!
      index = @nominal_method_index.not_nil!
      unless certificate.class == OwnerContextCertificate
        raise ArgumentError.new("nominal publication requires the concrete issuer-owned owner certificate")
      end
      unless index.class == NominalStaticMethodIndex
        raise ArgumentError.new("nominal publication requires the concrete issuer-built method index")
      end
      unless parse_result.status.complete? && parse_result.tree.try(&.same?(@syntax_tree)) == true &&
             parse_result.revision.id == @revision.id && snapshot.source_revision.id == @revision.id &&
             snapshot.arena_id == @syntax_tree.arena_id && certificate.bound_to?(@revision, @syntax_tree, snapshot) &&
             index.bound_to?(@revision, @syntax_tree, snapshot, certificate) &&
             index.revision.same?(@revision) && index.syntax_tree.same?(@syntax_tree) &&
             index.parse_result.same?(parse_result) && index.snapshot.same?(snapshot) &&
             index.certificate.same?(certificate)
        raise ArgumentError.new("nominal method index is not bound to this parse, snapshot, and owner certificate")
      end
      validate_nominal_records!(index, certificate)
      index.validate_publication!(parse_result, @revision, @syntax_tree, snapshot, certificate)
      certified_nominal_declaration_refs
    end

    private def validate_nominal_records!(index : NominalStaticMethodIndex, certificate : OwnerContextCertificate) : Nil
      seen_references = Set(NominalStaticMethodRef).new
      seen_owners = Set(NodeRef).new
      index.records.each do |record|
        unless record.class == NominalStaticMethodRecord && seen_references.add?(record.reference) &&
               seen_owners.add?(record.owner_declaration_ref)
          raise ArgumentError.new("nominal index records must be exact, unique value records")
        end
        unless record.parameter_count == 0
          raise ArgumentError.new("local nominal method emission does not support typed parameters")
        end
        record.reference.validate_for!(index.table_owner, index.records.size.to_i64)
        resolved_record = index.resolve(record.reference)
        unless resolved_record.reference == record.reference &&
               resolved_record.owner_declaration_ref == record.owner_declaration_ref &&
               resolved_record.definition_ref == record.definition_ref &&
               resolved_record.body.same?(record.body)
          raise ArgumentError.new("nominal method ref does not resolve to its immutable source record")
        end
        proof = record.owner_proof
        unless proof.class == FreshRootClassOwner && proof.owned_by?(certificate) &&
               proof.declaration_ref == record.owner_declaration_ref && proof.name == record.owner_name
          raise ArgumentError.new("nominal method record does not carry its issuer-owned root-class proof")
        end
        owner_node = @syntax_tree.resolve(record.owner_declaration_ref)
        unless owner_node.kind.class_def? && owner_node.children.size == 2
          raise ArgumentError.new("nominal method record does not match its source owner")
        end
        owner_path = @syntax_tree.resolve(owner_node.children.first)
        unless owner_path.kind.path? && !owner_path.path_is_absolute && owner_path.children.size == 1 &&
               owner_path.ref == proof.name_path_ref && owner_path.children.first == proof.name_ref
          raise ArgumentError.new("nominal method owner proof does not match its source path")
        end
        owner_name = @syntax_tree.resolve(owner_path.children.first)
        unless owner_name.kind.path_segment? && owner_name.name == record.owner_name &&
               same_span?(owner_node.span, record.owner_span) && record.body.revision.id == @revision.id &&
               record.body.result_type == record.result_type
          raise ArgumentError.new("nominal method record does not match its source owner or typed body")
        end
      end
      unless index.records.size == seen_owners.size
        raise ArgumentError.new("nominal index contains incomplete method records")
      end
    end

    private def all_top_level_refs : Array(NodeRef)
      root = @syntax_tree.resolve(@syntax_tree.root)
      root.kind.nop? ? [] of NodeRef : root.kind.expressions? ? root.children : [@syntax_tree.root]
    end

    private def validate_function_body_source!(function : ScalarFunction, definition : SyntaxNode) : Nil
      definition_children = definition.children
      unless definition_children.size == 2
        raise ArgumentError.new("typed function source has an invalid definition shape")
      end
      body = @syntax_tree.resolve(definition_children[1])
      unless body.kind.function_body?
        raise ArgumentError.new("typed function source does not contain a FunctionBody")
      end

      expression_refs = body.children.flat_map do |ref|
        expression = @syntax_tree.resolve(ref)
        expression.kind.expressions? ? expression.children : [ref]
      end
      validate_sequence_source!(function.body, expression_refs)
    end

    private def validate_sequence_source!(tree : ScalarTree, source_refs : Array(NodeRef)) : Nil
      root = tree.resolve(tree.root)
      unless root.kind.sequence?
        raise ArgumentError.new("scalar program body root must be a Sequence")
      end

      children = root.children
      unless children.size == source_refs.size
        raise ArgumentError.new("scalar Sequence children differ from its executable source forms")
      end

      source_refs.each_with_index do |source_ref, index|
        source_node = @syntax_tree.resolve(source_ref)
        scalar_node = tree.resolve(children[index])
        unless same_span?(source_node.span, scalar_node.span)
          raise ArgumentError.new("scalar Sequence child span does not match its executable source form")
        end
      end

      expected_start, expected_end = if source_refs.empty?
                                       {0_i64, 0_i64}
                                     else
                                       first = @syntax_tree.resolve(source_refs.first).span
                                       last = @syntax_tree.resolve(source_refs.last).span
                                       {first.start_byte, last.end_byte}
                                     end
      unless root.span.start_byte == expected_start && root.span.end_byte == expected_end
        raise ArgumentError.new("scalar Sequence span does not match its executable source forms")
      end
    end

    private def same_span?(left : SourceSpan, right : SourceSpan) : Bool
      left.start_byte == right.start_byte && left.end_byte == right.end_byte
    end
  end

  class ScalarProgramLoweringResult
    getter program : ScalarProgram?
    getter diagnostic : NativeDiagnostic?

    def initialize(@program : ScalarProgram?, @diagnostic : NativeDiagnostic?)
      raise ArgumentError.new("program lowering requires exactly one outcome") if @program.nil? == @diagnostic.nil?
    end

    def success? : Bool
      !@program.nil?
    end
  end
end
