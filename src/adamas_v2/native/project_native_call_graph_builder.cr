require "set"
require "../semantic/project_callable_batch_session"
require "./project_hir_native_source_bridge"
require "./project_native_call_graph_emission_plan"
require "./project_native_call_graph_shape"
require "./project_native_call_graph_source_resolver"

module AdamasV2
  abstract class ProjectNativeCallGraphBuildResult
  end

  class ProjectNativeCallGraphNotSelected < ProjectNativeCallGraphBuildResult
  end

  class ProjectNativeCallGraphReady < ProjectNativeCallGraphBuildResult
    getter program : ProjectNativeCallGraphProgram

    def initialize(@program : ProjectNativeCallGraphProgram)
    end
  end

  class ProjectNativeCallGraphRefused < ProjectNativeCallGraphBuildResult
    getter diagnostic : NativeDiagnostic

    def initialize(@diagnostic : NativeDiagnostic)
    end
  end

  private class ProjectNativeCallGraphBuildAbort < Exception
    getter diagnostic : NativeDiagnostic

    def initialize(@diagnostic : NativeDiagnostic)
      super(@diagnostic.message)
    end
  end

  private class ProjectNativeCallGraphQueuedCallable
    getter shape : ProjectNativeCallGraphSourceShape
    getter reference : FunctionRef | NominalStaticMethodRef
    getter declaration : ProjectHirNodeHandle
    getter body : ProjectHirNodeHandle
    getter parameters : Array(ScalarParameter)
    getter parameter_types : Array(ScalarValueType)
    getter result_type : ScalarValueType

    def initialize(
      @shape : ProjectNativeCallGraphSourceShape,
      @reference : FunctionRef | NominalStaticMethodRef,
      @declaration : ProjectHirNodeHandle,
      @body : ProjectHirNodeHandle,
      parameters : Array(ScalarParameter),
      parameter_types : Array(ScalarValueType),
      @result_type : ScalarValueType,
    )
      @parameters = parameters.dup
      @parameter_types = parameter_types.dup
    end
  end

  # Selects only a source-shaped graph profile before lowering. Once selected,
  # every lowering, selection, reconciliation, and publication failure is
  # terminal; there is deliberately no legacy retry in this builder.
  class ProjectNativeCallGraphBuilder
    @origins : ProjectSourceOrigins
    @bridge : ProjectHirNativeSourceBridge
    @index : ProjectCallableIndex
    @session : ProjectCallableBatchSession
    @profile : ProjectNativeCallGraphShapeProbe
    @budget : ScalarCompileBudget
    @function_owner : FunctionProgramOwner
    @method_owner : NominalStaticMethodTableOwner
    @queued_by_source : Hash(Tuple(SourceUnitKey, NodeRef), ProjectNativeCallGraphQueuedCallable)
    @pending : Array(ProjectNativeCallGraphQueuedCallable)
    @entries : Array(ProjectNativeCallGraphCallable)
    @next_function_slot : Int64
    @next_method_slot : Int64

    private def initialize(
      @origins : ProjectSourceOrigins,
      @bridge : ProjectHirNativeSourceBridge,
      @index : ProjectCallableIndex,
      @session : ProjectCallableBatchSession,
      @profile : ProjectNativeCallGraphShapeProbe,
      @budget : ScalarCompileBudget,
    )
      @function_owner = FunctionProgramOwner.issue
      @method_owner = NominalStaticMethodTableOwner.issue
      @queued_by_source = {} of Tuple(SourceUnitKey, NodeRef) => ProjectNativeCallGraphQueuedCallable
      @pending = [] of ProjectNativeCallGraphQueuedCallable
      @entries = [] of ProjectNativeCallGraphCallable
      @next_function_slot = 0_i64
      @next_method_slot = 0_i64
    end

    def execute : ProjectNativeCallGraphBuildResult
      lower
    end

    def self.build(
      origins : ProjectSourceOrigins,
      source_budget : ProjectNominalIndexBudget,
      compile_budget : ScalarCompileBudget = ScalarCompileBudget.new,
    ) : ProjectNativeCallGraphBuildResult
      profile = ProjectNativeCallGraphShapeProbe.build(origins, compile_budget)
      return ProjectNativeCallGraphNotSelected.new unless profile.selected_for_root?(origins.root_origin)
      if unsupported_header = profile.first_unsupported_owner_header
        return ProjectNativeCallGraphRefused.new(NativeDiagnostic.new(
          NativeDiagnosticCode::UnsupportedSyntax,
          "selected graph requires simple relative module/class declaration headers",
          unsupported_header.origin.tree.resolve(unsupported_header.definition_ref).span,
        ))
      end

      case captured = ProjectHirNativeSourceBridge.capture(origins, source_budget)
      when ProjectHirRejected
        return ProjectNativeCallGraphRefused.new(NativeDiagnostic.new(
          NativeDiagnosticCode::InvalidScalarTree,
          "selected graph source/HIR capture was refused: #{captured.message}"
        ))
      when ProjectHirNativeSourceBridge
        index = ProjectCallableIndex.from_snapshot(captured.hir_snapshot)
        session = ProjectCallableBatchSession.new(index)
        builder = new(origins, captured, index, session, profile, compile_budget)
        builder.execute
      else
        ProjectNativeCallGraphRefused.new(NativeDiagnostic.new(
          NativeDiagnosticCode::InvalidScalarTree,
          "selected graph source/HIR capture returned an unsupported result"
        ))
      end
    rescue error : ScalarBudgetExceeded
      ProjectNativeCallGraphRefused.new(NativeDiagnostic.new(NativeDiagnosticCode::BudgetExceeded, error.message || "graph compile budget exceeded", error.range))
    rescue error : ArgumentError | IndexError | OverflowError
      ProjectNativeCallGraphRefused.new(NativeDiagnostic.new(NativeDiagnosticCode::InvalidScalarTree, "graph profile preparation failed: #{error.message}"))
    end

    private def lower : ProjectNativeCallGraphBuildResult
      main_origin = @origins.root_origin
      if unsupported_span = @profile.first_unsupported_declaration_body_span(@origins)
        return refused(
          NativeDiagnosticCode::UnsupportedSyntax,
          "selected graph refuses executable or unsupported module/class body statements",
          unsupported_span,
        )
      end
      root_refs = expression_roots(main_origin)
      resolver = source_resolver(main_origin)
      root_span = sequence_span(main_origin, root_refs)
      root_result = ScalarLowerer.new(main_origin.revision).lower_roots(
        main_origin.tree,
        root_refs,
        root_span,
        budget: @budget,
        source_call_resolver: resolver,
      )
      main = root_result.tree
      unless main
        return ProjectNativeCallGraphRefused.new(root_result.diagnostic || NativeDiagnostic.new(
          NativeDiagnosticCode::InvalidScalarTree,
          "selected graph main lowering produced no scalar tree"
        ))
      end
      unless main.not_nil!.result_type.int32?
        return refused(NativeDiagnosticCode::InvalidType, "selected graph main expression must produce Int32", root_span)
      end

      cursor = 0
      while cursor < @pending.size
        queued = @pending[cursor]
        cursor += 1
        lower_callable!(queued)
      end

      case reconciliation = @session.finish
      when ProjectCallableBatchReconciled
        # Reconciliation certifies only raw declaration-hook coverage. The
        # worklist above separately checks every emitted body and call edge.
        reconciliation.raw_coverage_state
      when ProjectCallableBatchBlocked
        return refused(
          NativeDiagnosticCode::UnsupportedSyntax,
          "selected graph declaration batch reconciliation is blocked (#{reconciliation.blockers.size} source barriers)",
          main_origin.tree.resolve(main_origin.tree.root).span,
        )
      else
        return refused(NativeDiagnosticCode::InvalidScalarTree, "selected graph batch returned an unsupported reconciliation", nil)
      end

      program = ProjectNativeCallGraphProgram.issue(
        @bridge,
        main_origin,
        main.not_nil!,
        @entries,
        @function_owner,
        @method_owner,
        @budget,
      )
      ProjectNativeCallGraphReady.new(program)
    rescue abort : ProjectNativeCallGraphBuildAbort
      ProjectNativeCallGraphRefused.new(abort.diagnostic)
    rescue error : ScalarCallResolutionError
      ProjectNativeCallGraphRefused.new(error.diagnostic)
    rescue error : ScalarBudgetExceeded
      ProjectNativeCallGraphRefused.new(NativeDiagnostic.new(NativeDiagnosticCode::BudgetExceeded, error.message || "graph compile budget exceeded", error.range))
    rescue error : ArgumentError | IndexError | OverflowError
      message = error.message || "selected graph validation failed"
      if message.includes?("recursive callable cycles")
        message = "graph recursive callable cycle is outside the initial profile"
      end
      ProjectNativeCallGraphRefused.new(NativeDiagnostic.new(
        NativeDiagnosticCode::InvalidScalarTree,
        "selected graph was refused: #{message}",
        @origins.root_origin.tree.resolve(@origins.root_origin.tree.root).span,
      ))
    end

    private def source_resolver(origin : ProjectSourceOrigin) : ProjectNativeCallGraphSourceResolver
      registration = ->(found : ProjectCallableLookupFound, site : ProjectDeclarationCallSite) do
        register_target(found, site)
      end
      ProjectNativeCallGraphSourceResolver.new(@bridge, @index, @session, origin, registration)
    end

    private def register_target(
      found : ProjectCallableLookupFound,
      site : ProjectDeclarationCallSite,
    ) : ScalarCallTarget
      @budget.consume!(site.call_span)
      native = @bridge.to_native(found.declaration)
      origin = @origins.origin_for(native.unit_key) || abort!(NativeDiagnosticCode::InvalidScalarTree, "selected graph declaration is outside the sealed source closure", site.call_span)
      shape = @profile.shape_for(origin, native.node_ref) || abort!(NativeDiagnosticCode::UnsupportedSyntax, "selected graph target is outside the direct callable profile", site.call_span)
      unless shape.owner_header_supported
        abort!(NativeDiagnosticCode::UnsupportedSyntax, "selected graph requires simple relative module/class declaration headers", site.call_span)
      end
      if @profile.family_count(shape, @bridge) != 1
        abort!(NativeDiagnosticCode::InvalidType, "ambiguous graph callable declaration family", site.call_span)
      end

      key = shape.key
      if queued = @queued_by_source[key]?
        return ScalarCallTarget.new(queued.reference)
      end

      parameters, parameter_types, result_type = checked_signature(shape, found, site)
      reference = case shape.kind
                  when ProjectNativeCallGraphCallableKind::Function
                    slot = @next_function_slot
                    @next_function_slot += 1_i64
                    FunctionRef.new(@function_owner, slot)
                  when ProjectNativeCallGraphCallableKind::Method
                    slot = @next_method_slot
                    @next_method_slot += 1_i64
                    NominalStaticMethodRef.issue(@method_owner, slot)
                  else
                    abort!(NativeDiagnosticCode::InvalidScalarTree, "graph callable has an unsupported source kind", site.call_span)
                  end
      declaration = found.declaration
      body = @bridge.to_hir(origin.ref(shape.body_ref))
      entry = ProjectNativeCallGraphQueuedCallable.new(
        shape,
        reference,
        declaration,
        body,
        parameters,
        parameter_types,
        result_type,
      )
      @budget.consume!(site.call_span, 2)
      @queued_by_source[key] = entry
      @pending << entry
      ScalarCallTarget.new(reference)
    end

    private def checked_signature(
      shape : ProjectNativeCallGraphSourceShape,
      found : ProjectCallableLookupFound,
      site : ProjectDeclarationCallSite,
    ) : Tuple(Array(ScalarParameter), Array(ScalarValueType), ScalarValueType)
      tree = shape.origin.tree
      signature = tree.resolve(shape.signature_ref)
      declared_result = tree.resolve(shape.result_ref)
      unless explicit_int32?(tree, declared_result) && found.result_type.int32?
        abort!(NativeDiagnosticCode::InvalidType, "graph callable result must be explicit ::Int32", site.call_span)
      end
      unless shape.parameter_refs.size == found.argument_types.size && found.argument_types.all?(&.int32?)
        abort!(NativeDiagnosticCode::InvalidType, "graph callable formals must be ordinary explicit ::Int32", site.call_span)
      end

      parameters = [] of ScalarParameter
      scalar_types = [] of ScalarValueType
      shape.parameter_refs.each_with_index do |parameter_ref, index|
        parameter = tree.resolve(parameter_ref)
        is_method = shape.kind.method?
        valid_parameter_kind = is_method ? parameter.kind.method_parameter? : parameter.kind.parameter?
        unless valid_parameter_kind && parameter.children.size == 1 && explicit_int32?(tree, tree.resolve(parameter.children.first))
          abort!(NativeDiagnosticCode::InvalidType, "graph callable formals must be ordinary explicit ::Int32", parameter.span)
        end
        if is_method && parameter.external_parameter_name
          abort!(NativeDiagnosticCode::UnsupportedSyntax, "graph methods do not admit labelled formals", parameter.span)
        end
        name = parameter.name || abort!(NativeDiagnosticCode::InvalidScalarTree, "graph formal has no source name", parameter.span)
        name_span = parameter.name_span || abort!(NativeDiagnosticCode::InvalidScalarTree, "graph formal has no source name span", parameter.span)
        parameters << ScalarParameter.new(name, ScalarValueType::Int32, name_span, parameter.ref)
        scalar_types << ScalarValueType::Int32
        abort!(NativeDiagnosticCode::InvalidType, "semantic and source graph formal types differ", site.call_span) unless found.argument_types[index].int32?
      end
      {parameters, scalar_types, ScalarValueType::Int32}
    rescue ArgumentError | IndexError
      abort!(NativeDiagnosticCode::InvalidScalarTree, "graph callable signature is not owned by its exact source origin", site.call_span)
    end

    private def lower_callable!(queued : ProjectNativeCallGraphQueuedCallable) : Nil
      shape = queued.shape
      origin = shape.origin
      body_node = origin.tree.resolve(shape.body_ref)
      roots = body_expression_roots(origin, body_node)
      resolver = source_resolver(origin)
      lowered = ScalarLowerer.new(origin.revision).lower_roots(
        origin.tree,
        roots,
        sequence_span(origin, roots, body_node.span),
        queued.parameters,
        budget: @budget,
        source_call_resolver: resolver,
      )
      body = lowered.tree
      unless body
        diagnostic = lowered.diagnostic || NativeDiagnostic.new(NativeDiagnosticCode::InvalidScalarTree, "graph callable body lowering returned no scalar tree", body_node.span)
        raise ScalarCallResolutionError.new(diagnostic)
      end
      unless body.not_nil!.result_type == queued.result_type
        abort!(NativeDiagnosticCode::InvalidType, "graph callable body result differs from its declared ::Int32 result", body_node.span)
      end
      @budget.consume!(body_node.span)
      @entries << ProjectNativeCallGraphCallable.issue(
        queued.reference,
        queued.declaration,
        origin,
        queued.declaration,
        queued.body,
        body.not_nil!,
        queued.parameter_types,
        queued.result_type,
      )
    end

    private def expression_roots(origin : ProjectSourceOrigin) : Array(NodeRef)
      root = origin.tree.resolve(origin.tree.root)
      refs = if root.kind.nop?
               [] of NodeRef
             elsif root.kind.expressions?
               root.children
             else
               [root.ref]
             end
      refs.reject do |ref|
        node = origin.tree.resolve(ref)
        node.kind.function_def? || node.kind.class_def? || node.kind.module_def? || node.kind.require?
      end
    end

    private def body_expression_roots(origin : ProjectSourceOrigin, body : SyntaxNode) : Array(NodeRef)
      body.children.flat_map do |ref|
        child = origin.tree.resolve(ref)
        child.kind.expressions? ? child.children : [ref]
      end
    end

    private def sequence_span(origin : ProjectSourceOrigin, refs : Array(NodeRef), empty_span : SourceSpan? = nil) : SourceSpan
      if refs.empty?
        return empty_span || SourceSpan.new(origin.revision, 0_i64, 0_i64)
      end
      first = origin.tree.resolve(refs.first).span
      last = origin.tree.resolve(refs.last).span
      SourceSpan.new(origin.revision, first.start_byte, last.end_byte)
    end

    private def explicit_int32?(tree : SyntaxTree, node : SyntaxNode) : Bool
      node.kind.path? && node.path_is_absolute && node.children.size == 1 &&
        tree.resolve(node.children.first).kind.path_segment? &&
        tree.resolve(node.children.first).name == "Int32"
    end

    private def abort!(code : NativeDiagnosticCode, message : String, span : SourceSpan?) : NoReturn
      raise ProjectNativeCallGraphBuildAbort.new(NativeDiagnostic.new(code, message, span))
    end

    private def refused(code : NativeDiagnosticCode, message : String, span : SourceSpan?) : ProjectNativeCallGraphRefused
      ProjectNativeCallGraphRefused.new(NativeDiagnostic.new(code, message, span))
    end
  end
end
