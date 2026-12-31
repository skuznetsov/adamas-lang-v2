require "set"
require "../semantic/project_callable_batch_session"
require "../semantic/project_hir/adamas_scalar_generic_body"
require "./project_hir_native_source_bridge"
require "./project_native_call_graph_emission_plan"
require "./project_native_call_graph_shape"
require "./project_scalar_lowering"
require "./project_native_call_graph_source_resolver"
require "../frontend/callable_type_formals"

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

  alias ProjectNativeCallGraphDemandKey = Tuple(SourceUnitKey, NodeRef, Array(ScalarValueType))

  # Refusal-only. A richer HIR explanation cannot select a graph,
  # provide scalar bindings or authorize publication.
  private struct ProjectNativeGenericDiagnostic
    def initialize(
      @origins : ProjectSourceOrigins, @bridge : ProjectHirNativeSourceBridge, @index : ProjectCallableIndex,
      @candidate_catalog : ProjectCallableCandidateCatalog, @macro_call_admission : ProjectNativeMacroCallAdmission?,
    )
    end

    # Never drop a bound when another native profile recognizes the root.
    # Diagnose invalid declarations even if they have no consumers.
    def self.named_constraint(origins : ProjectSourceOrigins, budget : ProjectNominalIndexBudget, clause : SourceSpan) : NativeDiagnostic
      unsupported = NativeDiagnostic.new(NativeDiagnosticCode::UnsupportedSyntax,
        "named constraints require a closed root contract and have no native lowering", clause)
      return unsupported unless origins.origin_count == 1
      bridge = ProjectHirNativeSourceBridge.capture(origins, budget)
      return unsupported unless bridge.is_a?(ProjectHirNativeSourceBridge)
      index = ProjectCallableIndex.from_snapshot(bridge.hir_snapshot)
      index.inventory.events.each do |event|
        next unless event.generic_callable?
        check = ProjectHirNamedConstraint.check(index, event)
        if check.is_a?(ProjectHirConstraintIssue)
          code = check.unsupported ? NativeDiagnosticCode::UnsupportedSyntax : NativeDiagnosticCode::InvalidType
          return NativeDiagnostic.new(code, check.message, index.sources.resolve(check.source).span)
        end
      end
      # The closed declaration check accounts for abstract headers locally.
      # A single direct demand can refine the refusal without granting
      # aggregate macro admission or changing ordinary candidate selection.
      origin = origins.root_origin
      tree = origin.tree
      root = tree.resolve(tree.root)
      return unsupported unless root.kind.expressions? && (last = root.children.last?)
      call = tree.resolve(last)
      return unsupported unless call.kind.call? && call.call_form.try(&.parenthesized_direct?)
      site = index.call_site_for_call(bridge.to_hir(origin.ref(last)))
      return unsupported unless site && site.scope.declaration_scope?
      query = ProjectCallableCandidateCatalog.from_index(index).query(site)
      return unsupported unless query.is_a?(ProjectCallableCandidateCatalogProvisional) && query.candidate_templates.size == 1
      candidate = query.candidate_templates.first
      return unsupported unless (signature = candidate.signature) && (marker = index.sources.resolve(signature).children.last?) &&
                                tree.resolve(marker).kind.named_constraint?
      result = ProjectHirTypeUnifier.match_local_formals(index, site, candidate, [] of ProjectHirArgumentTypeFact, index.sources)
      if result.is_a?(ProjectHirFormalNotApplicable) && (issue = result.constraint_issue)
        return NativeDiagnostic.new(NativeDiagnosticCode::InvalidType, issue.message, index.sources.resolve(issue.source).span)
      end
      unsupported
    rescue ArgumentError | IndexError
      NativeDiagnostic.new(NativeDiagnosticCode::UnsupportedSyntax, "cannot verify named constraint in this source", clause)
    end

    # A callback restriction lies outside scalar graph selection. Limit
    # this diagnostic to one definition and a single direct consuming call.
    def self.callback(origins : ProjectSourceOrigins, budget : ProjectNominalIndexBudget, admission : ProjectNativeMacroCallAdmission) : NativeDiagnostic?
      origin = origins.root_origin
      tree = origin.tree
      root = tree.resolve(tree.root)
      return nil unless root.kind.expressions? && root.children.size == 2 && origins.origins.size == 1
      definition = tree.resolve(root.children.first)
      call = tree.resolve(root.children.last)
      return nil unless definition.kind.method_def? && call.kind.call? && call.call_form.try(&.parenthesized_direct?) &&
                        call.children.any? { |ref| tree.resolve(ref).kind.proc_literal? }
      bridge = ProjectHirNativeSourceBridge.capture(origins, budget)
      return nil unless bridge.is_a?(ProjectHirNativeSourceBridge)
      index = ProjectCallableIndex.from_snapshot(bridge.hir_snapshot)
      new(origins, bridge, index, ProjectCallableCandidateCatalog.from_index(index), admission).diagnose(origin, [call.ref])
    end

    def diagnose(origin : ProjectSourceOrigin, roots : Array(NodeRef)) : NativeDiagnostic?
      return nil unless roots.size == 1 && origin.tree.language_profile.experimental_adamas?
      call = origin.tree.resolve(roots.first)
      return nil unless call.kind.call? && call.call_form.try(&.parenthesized_direct?)
      admission = @macro_call_admission
      return nil unless admission && admission.authenticates_project_origins?(@origins)
      return nil if admission.project_effects_refusal || admission.refusal_for_revision_call(origin.revision, origin.tree, call)
      site = @index.call_site_for_call(@bridge.to_hir(origin.ref(call.ref)))
      return nil unless site && site.scope.declaration_scope?
      query = @candidate_catalog.query(site)
      return nil unless query.is_a?(ProjectCallableCandidateCatalogProvisional) && query.candidate_templates.size == 1
      candidate = query.candidate_templates.first
      return nil unless (candidate.event.generic_callable? && !candidate.event.callable_forall_list) ||
                        @index.private_signature(candidate.event).is_a?(ProjectHirPrivateGenericSignature)
      callback = site.call_children.any? { |child| @index.sources.resolve(child).kind.proc_literal? }
      match = ProjectHirTypeUnifier.match_local_formals(
        @index, site, candidate, [] of ProjectHirArgumentTypeFact, @index.sources
      )
      case match
      when ProjectHirFormalNotApplicable
        return nil unless argument = match.conflicting_argument
        message = case match.reason
                  when .literal_annotation_required?
                    "cannot infer the element type of [] in '#{site.name}'. Add an annotation such as [] of Int32."
                  when .literal_out_of_range?
                    "integer literal outside #{match.literal_target} range in '#{site.name}'"
                  when .literal_type_mismatch?
                    "literal does not match #{match.literal_target} in '#{site.name}'"
                  when .callback_parameter_mismatch?, .repeated_type_variable_mismatch?
                    match.explanation.try(&.message) if callback
                  when .callback_annotation_required?
                    "cannot infer callback input in '#{site.name}'. Annotate its parameter."
                  when .callback_operand_mismatch?
                    "callback operation in '#{site.name}' requires Int32 operands"
                  when .callback_use_mismatch?
                    "'#{site.name}' must invoke each callback exactly once in a direct .call chain"
                  when .callback_capture_unsafe?
                    "callback in '#{site.name}' requires a live scalar capture"
                  when .arity_mismatch?
                    "expected a unary callback in '#{site.name}'" if callback
                  end
        NativeDiagnostic.new(NativeDiagnosticCode::InvalidType, message, @index.sources.resolve(argument).span) if message
      when ProjectHirFormalApplicable
        if proof = match.callback_evidence.first?
          return NativeDiagnostic.new(NativeDiagnosticCode::UnsupportedSyntax,
            "'#{site.name}' inferred callback #{proof.input_type} -> #{proof.output_type}. Native generic callbacks are unsupported.",
            @index.sources.resolve(proof.source).span)
        end
        if binding = match.type_bindings.find { |entry| !ProjectHirTypeKey.supported?(entry.argument) }
          NativeDiagnostic.new(NativeDiagnosticCode::UnsupportedSyntax,
            "'#{site.name}' inferred #{binding.argument}. Native scalar generics support only Int32 and Bool.", site.call_span)
        end
      end
    rescue ArgumentError | IndexError
      nil
    end
  end

  # Selects only a source-shaped graph profile before lowering. Once selected,
  # every lowering, selection, reconciliation, and publication failure is
  # terminal; there is deliberately no legacy retry in this builder.
  class ProjectNativeCallGraphBuilder
    MAX_ACTIVE_DEMANDS = 64

    @origins : ProjectSourceOrigins
    @bridge : ProjectHirNativeSourceBridge
    @index : ProjectCallableIndex
    @candidate_catalog : ProjectCallableCandidateCatalog
    @session : ProjectCallableBatchSession
    @profile : ProjectNativeCallGraphShapeProbe
    @budget : ScalarCompileBudget
    @macro_call_admission : ProjectNativeMacroCallAdmission?
    @function_owner : FunctionProgramOwner
    @method_owner : NominalStaticMethodTableOwner
    @callables_by_demand : Hash(ProjectNativeCallGraphDemandKey, ProjectNativeCallGraphCallable)
    @active_demands : Set(ProjectNativeCallGraphDemandKey)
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
      @macro_call_admission : ProjectNativeMacroCallAdmission?,
      @contract_inventory : ProjectFunctionInventory?,
    )
      @function_owner = FunctionProgramOwner.issue
      @method_owner = NominalStaticMethodTableOwner.issue
      @candidate_catalog = ProjectCallableCandidateCatalog.from_index(@index)
      @callables_by_demand = {} of ProjectNativeCallGraphDemandKey => ProjectNativeCallGraphCallable
      @active_demands = Set(ProjectNativeCallGraphDemandKey).new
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
      macro_call_admission : ProjectNativeMacroCallAdmission? = nil,
    ) : ProjectNativeCallGraphBuildResult
      return ProjectNativeCallGraphNotSelected.new if origins.adamas_modules?
      profile = ProjectNativeCallGraphShapeProbe.build(origins, compile_budget)
      root = origins.root_origin
      unless profile.selected_for_root?(root)
        if root.tree.language_profile.experimental_adamas? && macro_call_admission
          call = profile.first_implicit_root_call(root) do |node|
            macro_call_admission.zero_argument_graph_function?(root.tree, node)
          end
          if call && (name = call.name)
            return ProjectNativeCallGraphRefused.new(
              NativeDiagnostic.unresolved_implicit_call(name, call.span, suggest_parentheses: true)
            )
          end
          if detail = ProjectNativeGenericDiagnostic.callback(origins, source_budget, macro_call_admission)
            return ProjectNativeCallGraphRefused.new(detail)
          end
        end
        return ProjectNativeCallGraphNotSelected.new
      end
      if profile.failure_count > 0 || profile.no_alloc_count > 0 || profile.no_raise_count > 0
        inventory = ProjectFunctionInventory.build(origins)
        unless inventory.candidates.count(&.fallible?) == profile.failure_count &&
               inventory.no_alloc_count == profile.no_alloc_count &&
               inventory.no_raise_count == profile.no_raise_count
          return ProjectNativeCallGraphRefused.new(NativeDiagnostic.new(
            NativeDiagnosticCode::InvalidScalarTree, "graph contract declarations differ from the sealed scalar inventory",
            root.tree.resolve(root.tree.root).span,
          ))
        end
        checker = ProjectScalarProgramLowerer.new(origins, inventory, root, macro_call_admission: macro_call_admission)
        if diagnostic = checker.check_contract_bodies(compile_budget)
          return ProjectNativeCallGraphRefused.new(diagnostic)
        end
      end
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
        builder = new(origins, captured, index, session, profile, compile_budget, macro_call_admission, inventory)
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
      # Unsupported declarations and cycles must not disappear when their
      # last consumer is removed from the selected scalar graph.
      if main_origin.tree.language_profile.experimental_adamas?
        bodies = {} of ProjectNominalNodeRef => AdamasScalarGenericBody::Checked
        ProjectHirPrivateGenericSignature.root_candidates(main_origin.tree).each do |definition|
          @budget.consume!(definition.span)
          declaration = @bridge.to_hir(main_origin.ref(definition.ref))
          event = @index.declaration_event(declaration.source_ref)
          case proof = event && @index.private_signature(event)
          when ProjectHirPrivateGenericSignature
            bodies[declaration.source_ref] = check_generic_body!(declaration)
          when ProjectHirPrivateSignatureIssue
            abort!(NativeDiagnosticCode::InvalidType, proof.message, @index.sources.resolve(proof.source).span)
          else
            abort!(NativeDiagnosticCode::UnsupportedSyntax, "private declaration requires explicit type annotations", definition.span)
          end
        end
        @index.inventory.events.each do |event|
          next unless event.generic_callable? && !event.callable_forall_list && event.callable_owner_category.root? &&
                      event.visibility.public? && event.receiver_category.none? &&
                      @index.sources.tree_for(event.source_ref.unit_key).language_profile.experimental_adamas?
          @budget.consume!(@index.sources.resolve(event.declaration).span)
          bodies[event.source_ref] = check_generic_body!(event.declaration)
        end
        if issue = AdamasScalarGenericBody.cycle_issue(bodies)
          abort!(NativeDiagnosticCode::UnsupportedSyntax, issue.message, @index.sources.resolve(issue.node).span)
        end
      end
      root_refs = expression_roots(main_origin)
      resolver = source_resolver(main_origin)
      root_span = sequence_span(main_origin, root_refs)
      root_result = ScalarLowerer.new(main_origin.revision, macro_call_admission: @macro_call_admission).lower_roots(
        main_origin.tree,
        root_refs,
        root_span,
        budget: @budget,
        source_call_resolver: resolver,
      )
      main = root_result.tree
      unless main
        if diagnostic = root_result.diagnostic
          if diagnostic.code.invalid_type? || diagnostic.code.unsupported_syntax?
            generic = ProjectNativeGenericDiagnostic.new(@origins, @bridge, @index, @candidate_catalog, @macro_call_admission)
            if detail = generic.diagnose(main_origin, root_refs)
              return ProjectNativeCallGraphRefused.new(detail)
            end
          end
        end
        return ProjectNativeCallGraphRefused.new(root_result.diagnostic || NativeDiagnostic.new(
          NativeDiagnosticCode::InvalidScalarTree,
          "selected graph main lowering produced no scalar tree"
        ))
      end
      unless main.not_nil!.result_type.int32?
        return refused(NativeDiagnosticCode::InvalidType, "selected graph main expression must produce Int32", root_span)
      end

      case reconciliation = @session.finish
      when ProjectCallableBatchReconciled
        # Reconciliation certifies only raw declaration-hook coverage. The
        # demand traversal above separately checks every emitted body and call edge.
        reconciliation.raw_coverage_state
      when ProjectCallableBatchBlocked
        # The generic declaration pass does not interpret enum members.
        # A checked failure inventory can account only for the exact unit
        # members of admitted root enums. Other barriers still block emission.
        blockers = reconciliation.blockers
        unless blockers.all? { |blocker| checked_failure_member?(blocker) }
          return refused(
            NativeDiagnosticCode::UnsupportedSyntax,
            "selected graph declaration batch reconciliation is blocked (#{blockers.size} source barriers)",
            main_origin.tree.resolve(main_origin.tree.root).span,
          )
        end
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

    private def source_resolver(origin : ProjectSourceOrigin, enclosing_bindings : Array(ProjectCallableScalarType)? = nil) : ProjectNativeCallGraphSourceResolver
      registration = ->(found : ProjectCallableLookupFound, site : ProjectDeclarationCallSite, argument_types : Array(ScalarValueType)) do
        register_target(found, site, argument_types)
      end
      ProjectNativeCallGraphSourceResolver.new(@bridge, @index, @session, origin, registration, @macro_call_admission, @contract_inventory, enclosing_bindings)
    end

    private def register_target(
      found : ProjectCallableLookupFound,
      site : ProjectDeclarationCallSite,
      actual_types : Array(ScalarValueType),
    ) : ScalarSourceCallResolution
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

      parameters, parameter_types, declared_result_type = checked_signature(shape, found, site, actual_types)
      unless actual_types == parameter_types
        abort!(NativeDiagnosticCode::InvalidType, "checked actual types differ from graph callable formals", site.call_span)
      end
      key = {shape.origin.unit_key, shape.definition_ref, parameter_types.dup}
      if callable = @callables_by_demand[key]?
        return source_resolution(callable)
      end
      if @active_demands.includes?(key)
        abort!(NativeDiagnosticCode::InvalidScalarTree, "graph recursive callable cycle is outside the initial profile", site.call_span)
      end
      if @active_demands.size >= MAX_ACTIVE_DEMANDS
        abort!(
          NativeDiagnosticCode::BudgetExceeded,
          "graph callable elaboration depth exceeds #{MAX_ACTIVE_DEMANDS} active bodies",
          site.call_span,
        )
      end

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
      @budget.consume!(site.call_span, 2)
      @active_demands << key
      begin
        entry = lower_callable!(
          shape,
          reference,
          declaration,
          body,
          parameters,
          parameter_types,
          declared_result_type,
        )
        @callables_by_demand[key] = entry
        @entries << entry
        source_resolution(entry)
      ensure
        @active_demands.delete(key)
      end
    end

    private def check_generic_body!(declaration : ProjectHirNodeHandle) : AdamasScalarGenericBody::Checked
      proof = @session.generic_body(declaration)
      if proof.is_a?(AdamasScalarGenericBody::Issue)
        code = proof.unsupported ? NativeDiagnosticCode::UnsupportedSyntax : NativeDiagnosticCode::InvalidType
        abort!(code, proof.message, @index.sources.resolve(proof.node).span)
      end
      proof
    end

    private def checked_signature(
      shape : ProjectNativeCallGraphSourceShape,
      found : ProjectCallableLookupFound,
      site : ProjectDeclarationCallSite,
      actual_types : Array(ScalarValueType),
    ) : Tuple(Array(ScalarParameter), Array(ScalarValueType), ScalarValueType?)
      tree = shape.origin.tree
      if proof = private_forwarder(found.declaration)
        unless site.call.source_ref.unit_key == shape.origin.unit_key && shape.parameter_refs == [proof.parameter.source_ref.node_ref] &&
               shape.body_ref == proof.body.source_ref.node_ref && !shape.result_ref && !found.result_type &&
               actual_types.size == 1 && found.argument_types == [callable_type(actual_types.first, site.call_span)]
          abort!(NativeDiagnosticCode::InvalidType, "private forwarder differs from the checked source instance", site.call_span)
        end
        parameter = @index.sources.resolve(proof.parameter)
        type = actual_types.first
        formal = ScalarParameter.new(parameter.name.not_nil!, type, parameter.name_span.not_nil!, parameter.ref)
        return {[formal], [type], type}
      end
      if !shape.type_formal_names.empty?
        check_generic_body!(found.declaration) if tree.language_profile.experimental_adamas? && !shape.forall_ref
        bindings = generic_binding_types(shape, found, site, actual_types)
        unless shape.parameter_refs.size == found.argument_types.size && actual_types == found.argument_types.map { |type| scalar_type(type, site.call_span) }
          abort!(NativeDiagnosticCode::InvalidType, "generic graph formals differ from checked scalar actuals", site.call_span)
        end

        parameters = [] of ScalarParameter
        scalar_types = [] of ScalarValueType
        shape.parameter_refs.each_with_index do |parameter_ref, index|
          parameter = tree.resolve(parameter_ref)
          unless parameter.kind.method_parameter? && parameter.children.size == 1 && parameter.external_parameter_name.nil?
            abort!(NativeDiagnosticCode::UnsupportedSyntax, "generic graph formals must be ordinary positional parameters", parameter.span)
          end
          name = CallableTypeFormals.bare_name(tree, tree.resolve(parameter.children.first)) ||
                 abort!(NativeDiagnosticCode::InvalidType, "generic graph formal type is not a declared callable type variable", parameter.span)
          position = shape.type_formal_names.index(name) || abort!(NativeDiagnosticCode::InvalidType, "generic graph formal names an unbound callable type variable", parameter.span)
          type = bindings[position.to_i32]? || abort!(NativeDiagnosticCode::InvalidType, "generic graph formal has no checked type binding", parameter.span)
          unless actual_types[index]? == type && found.argument_types[index]? == callable_type(type, site.call_span)
            abort!(NativeDiagnosticCode::InvalidType, "generic graph formal differs from its checked actual type", site.call_span)
          end
          formal_name = parameter.name || abort!(NativeDiagnosticCode::InvalidScalarTree, "graph formal has no source name", parameter.span)
          name_span = parameter.name_span || abort!(NativeDiagnosticCode::InvalidScalarTree, "graph formal has no source name span", parameter.span)
          parameters << ScalarParameter.new(formal_name, type, name_span, parameter.ref)
          scalar_types << type
        end

        declared_result_type = shape.result_ref.try do |result_ref|
          result_node = tree.resolve(result_ref)
          result_name = CallableTypeFormals.bare_name(tree, result_node) ||
                        abort!(NativeDiagnosticCode::InvalidType, "generic graph result is not a declared callable type variable", result_node.span)
          position = shape.type_formal_names.index(result_name) ||
                     abort!(NativeDiagnosticCode::InvalidType, "generic graph result names an unbound callable type variable", result_node.span)
          bindings[position.to_i32]? || abort!(NativeDiagnosticCode::InvalidType, "generic graph result has no checked type binding", result_node.span)
        end
        abort!(NativeDiagnosticCode::InvalidType, "generic graph selection cannot carry an unverified semantic result type", site.call_span) if found.result_type
        return {parameters, scalar_types, declared_result_type}
      end

      signature = tree.resolve(shape.signature_ref)
      declared_result_type = shape.result_ref.try do |result_ref|
        result_node = tree.resolve(result_ref)
        type = if explicit_int32?(tree, result_node)
                 ScalarValueType::Int32
               elsif explicit_bool?(tree, result_node)
                 ScalarValueType::Bool
               else
                 abort!(NativeDiagnosticCode::InvalidType, "graph callable result annotation must be explicit ::Int32 or ::Bool", site.call_span)
               end
        semantic_type = found.result_type.try { |value| scalar_type(value, site.call_span) }
        abort!(NativeDiagnosticCode::InvalidType, "semantic and source graph result annotations differ", site.call_span) unless semantic_type == type
        type
      end
      if shape.result_ref.nil? && found.result_type
        abort!(NativeDiagnosticCode::InvalidType, "semantic result annotation is absent from the exact source declaration", site.call_span)
      end
      argument_types = found.argument_types
      unless shape.parameter_refs.size == argument_types.size
        abort!(NativeDiagnosticCode::InvalidType, "semantic and source graph formal counts differ", site.call_span)
      end

      parameters = [] of ScalarParameter
      scalar_types = [] of ScalarValueType
      shape.parameter_refs.each_with_index do |parameter_ref, index|
        parameter = tree.resolve(parameter_ref)
        is_method = shape.kind.method? || shape.root_method
        valid_parameter_kind = is_method ? parameter.kind.method_parameter? : parameter.kind.parameter?
        unless valid_parameter_kind && parameter.children.size == 1
          abort!(NativeDiagnosticCode::InvalidType, "graph callable formals must be ordinary explicit ::Int32", parameter.span)
        end
        parameter_type = tree.resolve(parameter.children.first)
        unless explicit_int32?(tree, parameter_type)
          abort!(NativeDiagnosticCode::InvalidType, "concrete graph callable parameters require ::Int32", parameter_type.span)
        end
        if is_method && parameter.external_parameter_name
          abort!(NativeDiagnosticCode::UnsupportedSyntax, "graph methods do not admit labelled formals", parameter.span)
        end
        name = parameter.name || abort!(NativeDiagnosticCode::InvalidScalarTree, "graph formal has no source name", parameter.span)
        name_span = parameter.name_span || abort!(NativeDiagnosticCode::InvalidScalarTree, "graph formal has no source name span", parameter.span)
        parameters << ScalarParameter.new(name, ScalarValueType::Int32, name_span, parameter.ref)
        scalar_types << ScalarValueType::Int32
        abort!(NativeDiagnosticCode::InvalidType, "semantic and source graph formal types differ", site.call_span) unless argument_types[index].int32?
      end
      {parameters, scalar_types, declared_result_type}
    rescue ArgumentError | IndexError
      abort!(NativeDiagnosticCode::InvalidScalarTree, "graph callable signature is not owned by its exact source origin", site.call_span)
    end

    private def generic_binding_types(
      shape : ProjectNativeCallGraphSourceShape,
      found : ProjectCallableLookupFound,
      site : ProjectDeclarationCallSite,
      actual_types : Array(ScalarValueType),
    ) : Hash(Int32, ScalarValueType)
      query = @candidate_catalog.query(site)
      unless query.is_a?(ProjectCallableCandidateCatalogProvisional)
        abort!(NativeDiagnosticCode::UnsupportedSyntax, "generic graph candidate query is not source-authenticated", site.call_span)
      end
      candidates = query.candidate_templates
      candidate = candidates.first? || abort!(NativeDiagnosticCode::UnsupportedSyntax, "generic graph candidate is absent", site.call_span)
      event = candidate.event
      exact_formal_provenance = if forall_ref = shape.forall_ref
                                  forall_list = event.callable_forall_list
                                  !forall_list.nil? && forall_list.source_ref.node_ref == forall_ref
                                else
                                  event.callable_forall_list.nil? && shape.type_formal_refs.all? do |ref|
                                    formal = shape.origin.tree.resolve(ref)
                                    formal.kind.path_segment? && formal.children.empty? && !formal.name.nil?
                                  end
                                end
      unless candidates.size == 1 && event.source_ref == found.declaration.source_ref &&
             event.signature.try(&.same?(found.signature)) && event.generic_callable? && exact_formal_provenance &&
             @index.sources.same?(@bridge.hir_snapshot)
        abort!(NativeDiagnosticCode::UnsupportedSyntax, "generic graph selection differs from its exact root candidate", site.call_span)
      end

      actual_keys = actual_types.map do |type|
        primitive = case type
                    when ScalarValueType::Int32
                      ProjectHirPrimitiveType::Int32
                    when ScalarValueType::Bool
                      ProjectHirPrimitiveType::Bool
                    else
                      abort!(NativeDiagnosticCode::InvalidType, "generic graph actual type is outside the primitive profile", site.call_span)
                    end
        ProjectHirPrimitiveTypeKey.new(primitive)
      end
      applicability = ProjectHirTypeUnifier.match_formals(@index, site, candidate, actual_keys, @index.sources)
      unless applicability.is_a?(ProjectHirFormalApplicable) &&
             applicability.call_site.same?(site) && applicability.candidate_declaration_ref == event.source_ref
        abort!(NativeDiagnosticCode::InvalidType, "generic graph formals do not have one supported substitution", site.call_span)
      end

      bindings = {} of Int32 => ScalarValueType
      applicability.type_bindings.each do |binding|
        unless binding.parameter.declaration_ref == event.source_ref && binding.argument.is_a?(ProjectHirPrimitiveTypeKey)
          abort!(NativeDiagnosticCode::UnsupportedSyntax, "generic graph binding is not a method-owned primitive substitution", site.call_span)
        end
        position = binding.parameter.position
        primitive = binding.argument.as(ProjectHirPrimitiveTypeKey).kind
        type = primitive.int32? ? ScalarValueType::Int32 : ScalarValueType::Bool
        abort!(NativeDiagnosticCode::InvalidType, "generic graph substitution has a duplicate forall binding", site.call_span) if bindings.has_key?(position)
        bindings[position] = type
      end
      unless bindings.size == shape.type_formal_names.size
        abort!(NativeDiagnosticCode::InvalidType, "generic graph substitution does not bind every callable type formal", site.call_span)
      end
      bindings
    end

    private def callable_type(type : ScalarValueType, span : SourceSpan) : ProjectCallableScalarType
      case type
      when ScalarValueType::Int32
        ProjectCallableScalarType::Int32
      when ScalarValueType::Bool
        ProjectCallableScalarType::Bool
      else
        abort!(NativeDiagnosticCode::InvalidType, "generic graph actual type is outside the primitive profile", span)
      end
    end

    private def private_forwarder(declaration : ProjectHirNodeHandle) : ProjectHirPrivateGenericSignature?
      event = @index.declaration_event(declaration.source_ref)
      @index.private_signature(event).as?(ProjectHirPrivateGenericSignature) if event
    end

    private def lower_callable!(
      shape : ProjectNativeCallGraphSourceShape,
      reference : FunctionRef | NominalStaticMethodRef,
      declaration : ProjectHirNodeHandle,
      body_handle : ProjectHirNodeHandle,
      parameters : Array(ScalarParameter),
      parameter_types : Array(ScalarValueType),
      declared_result_type : ScalarValueType?,
    ) : ProjectNativeCallGraphCallable
      origin = shape.origin
      body_node = origin.tree.resolve(shape.body_ref)
      roots = body_expression_roots(origin, body_node)
      enclosing_bindings = nil
      if proof = private_forwarder(declaration)
        roots = [proof.expression.source_ref.node_ref]
      elsif origin.tree.language_profile.experimental_adamas? && !shape.forall_ref && !shape.type_formal_names.empty?
        # The scalar profile binds every formal at its first parameter.
        enclosing_bindings = [] of ProjectCallableScalarType
        shape.parameter_refs.each_with_index do |ref, i|
          parameter = origin.tree.resolve(ref)
          enclosing_bindings << callable_type(parameter_types[i], parameter.span) if CallableTypeFormals.inline_binder?(parameter)
        end
        # A checked single final return has no intervening control flow.
        expression = origin.tree.resolve(roots.first)
        if roots.size == 1 && expression.kind.return? && ScalarScopeSyntax.return_value?(origin.tree, expression)
          roots = expression.children
        end
      end
      resolver = source_resolver(origin, enclosing_bindings)
      lowered = ScalarLowerer.new(origin.revision, macro_call_admission: @macro_call_admission).lower_roots(
        origin.tree,
        roots,
        sequence_span(origin, roots, body_node.span),
        parameters,
        budget: @budget,
        source_call_resolver: resolver,
      )
      body = lowered.tree
      unless body
        diagnostic = lowered.diagnostic || NativeDiagnostic.new(NativeDiagnosticCode::InvalidScalarTree, "graph callable body lowering returned no scalar tree", body_node.span)
        raise ScalarCallResolutionError.new(diagnostic)
      end
      actual_result_type = body.not_nil!.result_type
      unless actual_result_type.int32? || actual_result_type.bool?
        abort!(NativeDiagnosticCode::InvalidType, "graph callable body must infer Int32 or Bool", body_node.span)
      end
      if declared_result_type && declared_result_type.not_nil! != actual_result_type
        abort!(NativeDiagnosticCode::InvalidType, "graph callable body result differs from its explicit result annotation", body_node.span)
      end
      @budget.consume!(body_node.span)
      ProjectNativeCallGraphCallable.issue(
        reference,
        declaration,
        origin,
        declaration,
        body_handle,
        body.not_nil!,
        parameter_types,
        actual_result_type,
      )
    end

    private def source_resolution(entry : ProjectNativeCallGraphCallable) : ScalarSourceCallResolution
      ScalarSourceCallResolution.new(
        ScalarCallTarget.new(entry.reference),
        entry.parameter_types,
        entry.result_type,
      )
    end

    private def checked_failure_member?(blocker : ProjectHirNodeHandle) : Bool
      inventory = @contract_inventory
      return false unless inventory
      resolved = @origins.resolve(@bridge.to_native(blocker))
      inventory.failure_member?(resolved.origin, resolved.node)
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
        node.kind.function_def? || node.kind.method_def? || node.kind.class_def? || node.kind.module_def? || node.kind.require? ||
          ProjectHirPrivateGenericSignature.candidate_definition(origin.tree, node) ||
          @contract_inventory.try(&.failure_declaration?(origin, node))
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

    private def explicit_bool?(tree : SyntaxTree, node : SyntaxNode) : Bool
      node.kind.path? && node.path_is_absolute && node.children.size == 1 &&
        tree.resolve(node.children.first).kind.path_segment? &&
        tree.resolve(node.children.first).name == "Bool"
    end

    private def scalar_type(type : ProjectCallableScalarType, span : SourceSpan) : ScalarValueType
      case type
      when ProjectCallableScalarType::Int32
        ScalarValueType::Int32
      when ProjectCallableScalarType::Bool
        ScalarValueType::Bool
      else
        abort!(NativeDiagnosticCode::InvalidType, "graph callable has an unsupported declared result type", span)
      end
    end

    private def abort!(code : NativeDiagnosticCode, message : String, span : SourceSpan?) : NoReturn
      raise ProjectNativeCallGraphBuildAbort.new(NativeDiagnostic.new(code, message, span))
    end

    private def refused(code : NativeDiagnosticCode, message : String, span : SourceSpan?) : ProjectNativeCallGraphRefused
      ProjectNativeCallGraphRefused.new(NativeDiagnostic.new(code, message, span))
    end
  end
end
