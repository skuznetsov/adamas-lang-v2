module AdamasV2
  private enum ScalarFunctionState
    Unseen
    Checking
    Checked
  end

  # Owns signature indexing, reachability, per-function arenas, and the final
  # immutable ScalarProgram publication boundary.
  class ScalarProgramLowerer < ScalarCallResolver
    @revision : SourceRevision
    @syntax_tree : SyntaxTree
    @parse_result : ParseResult?
    @macro_call_admission : ProjectNativeMacroCallAdmission?
    @owner : FunctionProgramOwner
    @budget : ScalarCompileBudget
    @nominal_snapshot : NominalIndexSnapshot?
    @owner_context_certificate : OwnerContextCertificate?
    @nominal_method_index : NominalStaticMethodIndex?
    @definitions_by_name : Hash(String, Array(NodeRef))
    @definition_nodes : Hash(NodeRef, SyntaxNode)
    @states : Array(ScalarFunctionState)
    @records : Array(ScalarFunction?)
    @queue : Array(Int32)
    @queue_index : Int32
    @slot_definitions : Array(NodeRef)
    @slots_by_definition : Hash(NodeRef, Int32)
    @next_function : Int32

    def initialize(
      @revision : SourceRevision,
      @syntax_tree : SyntaxTree,
      @budget : ScalarCompileBudget = ScalarCompileBudget.new,
      parse_result : ParseResult? = nil,
      macro_call_admission : ProjectNativeMacroCallAdmission? = nil,
    )
      @parse_result = parse_result
      @macro_call_admission = macro_call_admission
      @nominal_snapshot = nil
      @owner_context_certificate = nil
      @nominal_method_index = nil
      @owner = FunctionProgramOwner.issue
      @definitions_by_name = Hash(String, Array(NodeRef)).new do |hash, key|
        hash[key] = [] of NodeRef
      end
      @definition_nodes = {} of NodeRef => SyntaxNode
      @states = [] of ScalarFunctionState
      @records = [] of ScalarFunction?
      @queue = [] of Int32
      @queue_index = 0
      @slot_definitions = [] of NodeRef
      @slots_by_definition = {} of NodeRef => Int32
      @next_function = 0
    end

    def lower : ScalarProgramLoweringResult
      unless @revision.valid_utf8? && @syntax_tree.revision.id == @revision.id
        return failure(NativeDiagnosticCode::InvalidScalarTree, "syntax tree belongs to another or invalid source revision")
      end

      @nominal_snapshot = nil
      @owner_context_certificate = nil
      @nominal_method_index = nil

      if parse_result = @parse_result
        unless parse_result.class == ParseResult && parse_result.status.complete? && parse_result.issue.nil? &&
               parse_result.revision.same?(@revision) && parse_result.tree.try(&.same?(@syntax_tree)) == true
          return failure(NativeDiagnosticCode::InvalidScalarTree, "parse result must own the exact source revision and syntax tree")
        end
      end

      if diagnostic = ScalarProgram.unchecked_effect(@syntax_tree)
        return ScalarProgramLoweringResult.new(nil, diagnostic)
      end
      if @syntax_tree.nodes.any?(&.kind.class_def?)
        unless parse_result = @parse_result
          return failure(NativeDiagnosticCode::UnsupportedSyntax, "class declarations require the actual parser result for owner validation")
        end
        if diagnostic = prepare_nominal_context(parse_result)
          return ScalarProgramLoweringResult.new(nil, diagnostic)
        end
      end

      top_level_refs.each do |ref|
        definition = @syntax_tree.resolve(ref)
        next unless definition.kind.function_def?

        name = definition.name || raise ArgumentError.new("FunctionDef has no name")
        @definitions_by_name[name] << ref
        @definition_nodes[ref] = definition
      end

      nominal_owner_refs = if index = @nominal_method_index
                             parse_result = @parse_result || raise ArgumentError.new("nominal method index has no bound parser result")
                             index.certified_nominal_declaration_refs(parse_result)
                           else
                             [] of NodeRef
                           end
      main_refs = top_level_refs.reject do |ref|
        node = @syntax_tree.resolve(ref)
        node.kind.function_def? || (node.kind.class_def? && nominal_owner_refs.includes?(ref))
      end
      main_span = sequence_span(main_refs)
      main_result = ScalarLowerer.new(@revision, macro_call_admission: @macro_call_admission).lower_roots(
        @syntax_tree,
        main_refs,
        main_span,
        call_resolver: self,
        budget: @budget,
        nominal_method_index: @nominal_method_index
      )
      unless main_tree = main_result.tree
        return ScalarProgramLoweringResult.new(nil, main_result.diagnostic)
      end

      while @queue_index < @queue.size
        slot = @queue[@queue_index]
        @queue_index += 1
        next if @states[slot].checked?
        lower_function(slot)
      end

      functions = @records.map do |record|
        record || raise ArgumentError.new("reachable function was not fully lowered")
      end
      if snapshot = @nominal_snapshot
        parse_result = @parse_result || raise ArgumentError.new("nominal owner context has no parser result")
        certificate = @owner_context_certificate || raise ArgumentError.new("nominal owner context has no certificate")
        index = @nominal_method_index || raise ArgumentError.new("nominal owner context has no method index")
        program = ScalarProgram.new(
          @revision,
          @syntax_tree,
          main_tree,
          @owner,
          functions,
          parse_result,
          snapshot,
          certificate,
          index
        )
      else
        program = ScalarProgram.new(@revision, @syntax_tree, main_tree, @owner, functions)
      end
      ScalarProgramLoweringResult.new(program, nil)
    rescue abort : ScalarCallResolutionError
      ScalarProgramLoweringResult.new(nil, abort.diagnostic)
    rescue abort : ScalarBudgetExceeded
      failure(NativeDiagnosticCode::BudgetExceeded, abort.message.not_nil!, abort.range)
    rescue error : ArgumentError
      failure(NativeDiagnosticCode::InvalidScalarTree, "scalar program validation failed: #{error.message}")
    end

    def zero_argument_function?(name : String) : Bool
      matches = @definitions_by_name[name]?
      return false unless matches && matches.size == 1

      definition = @definition_nodes[matches.first]
      signature = @syntax_tree.resolve(definition.children.first)
      return false unless signature.child_count == 1

      resolve_type(@syntax_tree.resolve(signature.children.first))
      true
    rescue ScalarCallResolutionError
      false
    end

    def resolve(name : String, argument_count : Int32, span : SourceSpan) : ScalarResolvedCall
      matches = @definitions_by_name[name]?
      unless matches
        raise ScalarCallResolutionError.new(NativeDiagnostic.new(
          NativeDiagnosticCode::UnresolvedImplicitCall,
          "no source function named #{name}",
          span
        ))
      end
      unless matches.size == 1
        raise ScalarCallResolutionError.new(NativeDiagnostic.new(
          NativeDiagnosticCode::UnsupportedSyntax,
          "reached function overloads are outside this slice",
          span
        ))
      end

      definition_ref = matches.first
      definition = @definition_nodes[definition_ref]
      signature = @syntax_tree.resolve(definition.children[0])
      signature_children = signature.children
      parameter_refs = signature_children[0...-1]
      unless parameter_refs.size == argument_count
        raise ScalarCallResolutionError.new(NativeDiagnostic.new(
          NativeDiagnosticCode::InvalidType,
          "function call argument count differs from its signature",
          span
        ))
      end

      parameter_types = parameter_refs.map do |parameter_ref|
        parameter = @syntax_tree.resolve(parameter_ref)
        type_name = @syntax_tree.resolve(parameter.children.first)
        resolve_type(type_name)
      end
      result_syntax = @syntax_tree.resolve(signature_children.last)
      result_type = resolve_type(result_syntax)
      slot = issue_or_get_slot(definition_ref, span)
      @budget.consume!(span) # one static call edge, including repeated call sites
      ScalarResolvedCall.new(FunctionRef.new(@owner, slot.to_i64), parameter_types, result_type)
    end

    private def lower_function(slot : Int32) : Nil
      return if @states[slot].checked? || @states[slot].checking?

      @states[slot] = ScalarFunctionState::Checking
      definition_ref = @slot_definitions[slot]
      definition = @definition_nodes[definition_ref]
      definition_children = definition.children
      signature = @syntax_tree.resolve(definition_children[0])
      body = @syntax_tree.resolve(definition_children[1])
      signature_children = signature.children
      parameter_refs = signature_children[0...-1]
      result_syntax = @syntax_tree.resolve(signature_children.last)
      result_type = resolve_type(result_syntax)

      parameters = parameter_refs.map do |parameter_ref|
        syntax_parameter = @syntax_tree.resolve(parameter_ref)
        type_syntax = @syntax_tree.resolve(syntax_parameter.children.first)
        ScalarParameter.new(
          syntax_parameter.name.not_nil!,
          resolve_type(type_syntax),
          syntax_parameter.name_span.not_nil!,
          parameter_ref
        )
      end
      body_roots = body.children.flat_map do |ref|
        child = @syntax_tree.resolve(ref)
        child.kind.expressions? ? child.children : [ref]
      end
      body_span = sequence_span(body_roots)
      body_result = ScalarLowerer.new(@revision, macro_call_admission: @macro_call_admission).lower_roots(
        @syntax_tree,
        body_roots,
        body_span,
        parameters,
        self,
        @budget,
        @nominal_method_index
      )
      unless body_tree = body_result.tree
        diagnostic = body_result.diagnostic.not_nil!
        raise ScalarCallResolutionError.new(diagnostic)
      end
      unless body_tree.result_type == result_type
        raise ScalarCallResolutionError.new(NativeDiagnostic.new(
          NativeDiagnosticCode::InvalidType,
          "function body result type differs from its declared result type",
          body.span
        ))
      end

      @budget.consume!(definition.span) # one published, fully checked function record
      @records[slot] = ScalarFunction.new(
        FunctionRef.new(@owner, slot.to_i64),
        definition.name.not_nil!,
        definition.name_span.not_nil!,
        definition.span,
        parameters,
        result_type,
        body_tree,
        definition_ref
      )
      @states[slot] = ScalarFunctionState::Checked
    rescue error : Exception
      @states[slot] = ScalarFunctionState::Unseen if slot < @states.size
      raise error
    end

    private def prepare_nominal_context(parse_result : ParseResult) : NativeDiagnostic?
      snapshot_result = NominalIndexBuilder.build(parse_result)
      snapshot = case snapshot_result
                 when NominalIndexIndexed
                   snapshot_result.index
                 when NominalIndexUnavailable
                   return NativeDiagnostic.new(
                     NativeDiagnosticCode::InvalidScalarTree,
                     snapshot_result.reason,
                     snapshot_result.issue.try(&.range)
                   )
                 when NominalIndexRejected
                   return NativeDiagnostic.new(
                     NativeDiagnosticCode::UnsupportedSyntax,
                     "nominal declarations cannot be registered as one source unit"
                   )
                 else
                   return NativeDiagnostic.new(NativeDiagnosticCode::InvalidScalarTree, "nominal index returned an unknown result")
                 end
      @nominal_snapshot = snapshot

      certificate_result = OwnerContextCertificate.issue(parse_result, @nominal_snapshot.not_nil!)
      certificate = case certificate_result
                    when OwnerContextIssued
                      certificate_result.certificate
                    when OwnerContextUnavailable
                      code = case certificate_result.reason
                             when OwnerContextUnavailableReason::InvalidParseResult,
                                  OwnerContextUnavailableReason::SnapshotMismatch,
                                  OwnerContextUnavailableReason::OwnerNotCertified
                               NativeDiagnosticCode::InvalidScalarTree
                             else
                               NativeDiagnosticCode::UnsupportedSyntax
                             end
                      return NativeDiagnostic.new(code, certificate_result.message)
                    else
                      return NativeDiagnostic.new(NativeDiagnosticCode::InvalidScalarTree, "owner context returned an unknown result")
                    end
      @owner_context_certificate = certificate

      index_result = NominalStaticMethodIndex.build(parse_result, @nominal_snapshot.not_nil!, certificate, @budget)
      case index_result
      when NominalStaticMethodIndexBuilt
        @nominal_method_index = index_result.index
        nil
      when NominalStaticMethodIndexUnavailable
        index_result.diagnostic
      else
        NativeDiagnostic.new(NativeDiagnosticCode::InvalidScalarTree, "nominal method index returned an unknown result")
      end
    end

    private def issue_or_get_slot(definition_ref : NodeRef, call_span : SourceSpan) : Int32
      if slot = @slots_by_definition[definition_ref]?
        return slot
      end

      @budget.consume!(call_span) # one reachable function work item
      slot = @next_function
      raise ScalarBudgetExceeded.new(call_span) if slot == Int32::MAX

      @next_function += 1
      @slots_by_definition[definition_ref] = slot
      @slot_definitions << definition_ref
      @states << ScalarFunctionState::Unseen
      @records << nil
      @queue << slot
      slot
    end

    private def resolve_type(type_syntax : SyntaxNode) : ScalarValueType
      if type_syntax.kind.nilable_type?
        raise ScalarCallResolutionError.new(NativeDiagnostic.new(
          NativeDiagnosticCode::UnsupportedSyntax,
          "nilable function types are outside the scalar slice",
          type_syntax.span
        ))
      elsif type_syntax.kind.generic_type? || type_syntax.kind.grouped_type? ||
            type_syntax.kind.union_type? || type_syntax.kind.pointer_type? ||
            type_syntax.kind.static_array_type?
        raise ScalarCallResolutionError.new(NativeDiagnostic.new(
          NativeDiagnosticCode::UnsupportedSyntax,
          "composed function types are outside the scalar slice",
          type_syntax.span
        ))
      end

      spelling = case type_syntax.kind
                 when .type_name?
                   type_syntax.value || invalid_type_tree!(type_syntax)
                 when .path?
                   unless !type_syntax.path_is_absolute && type_syntax.children.size == 1
                     raise ScalarCallResolutionError.new(NativeDiagnostic.new(
                       NativeDiagnosticCode::UnsupportedSyntax,
                       "qualified function types are outside the scalar slice",
                       type_syntax.span
                     ))
                   end
                   segment = @syntax_tree.resolve(type_syntax.children.first)
                   segment.name || invalid_type_tree!(segment)
                 else
                   invalid_type_tree!(type_syntax)
                 end
      case spelling
      when "Int32"
        ScalarValueType::Int32
      when "Bool"
        ScalarValueType::Bool
      else
        raise ScalarCallResolutionError.new(NativeDiagnostic.new(
          NativeDiagnosticCode::UnsupportedSyntax,
          "function type #{spelling} is outside the scalar slice",
          type_syntax.span
        ))
      end
    end

    private def invalid_type_tree!(type_syntax : SyntaxNode) : NoReturn
      raise ScalarCallResolutionError.new(NativeDiagnostic.new(
        NativeDiagnosticCode::InvalidScalarTree,
        "function signature contains an invalid type node",
        type_syntax.span
      ))
    end

    private def top_level_refs : Array(NodeRef)
      root = @syntax_tree.resolve(@syntax_tree.root)
      if root.kind.nop?
        [] of NodeRef
      elsif root.kind.expressions?
        root.children
      else
        [@syntax_tree.root]
      end
    end

    private def sequence_span(refs : Array(NodeRef)) : SourceSpan
      if refs.empty?
        SourceSpan.new(@revision, 0_i64, 0_i64)
      else
        first = @syntax_tree.resolve(refs.first).span
        last = @syntax_tree.resolve(refs.last).span
        SourceSpan.new(@revision, first.start_byte, last.end_byte)
      end
    end

    private def failure(
      code : NativeDiagnosticCode,
      message : String,
      range : SourceSpan | RawByteRange | Nil = nil,
    ) : ScalarProgramLoweringResult
      ScalarProgramLoweringResult.new(nil, NativeDiagnostic.new(code, message, range))
    end
  end
end
