require "set"
require "../frontend/callable_type_formals"
require "./project_scalar_program"
require "./project_nominal_static_method_call_resolver"
require "./project_nominal_static_method_program_validator"

module AdamasV2
  private NATIVE_CALL_GRAPH_ENTRY_HINT = "To select the graph through a concrete root function, write ::Int32 for each parameter and ::Int32 or ::Bool for the result, as in 'def answer(x : ::Int32) : ::Int32'"

  enum ProjectScalarProgramUnavailableReason
    ProjectLoweringUnavailable
  end

  # A structured refusal keeps the exact source owner of the failing caller.
  # This is a candidate capability result, not a Crystal language diagnostic.
  class ProjectScalarProgramUnavailable
    getter reason : ProjectScalarProgramUnavailableReason
    getter caller_origin : ProjectSourceOrigin
    getter diagnostic : NativeDiagnostic
    getter call_failure_kind : ProjectCallResolutionFailureKind?

    def initialize(
      @reason : ProjectScalarProgramUnavailableReason,
      @caller_origin : ProjectSourceOrigin,
      @diagnostic : NativeDiagnostic,
      @call_failure_kind : ProjectCallResolutionFailureKind? = nil,
    )
      if range = @diagnostic.range.as?(SourceSpan)
        range.validate_for!(@caller_origin.revision)
      end
    end
  end

  class ProjectScalarProgramLoweringResult
    getter program : ProjectScalarProgram?
    getter unavailable : ProjectScalarProgramUnavailable?

    def initialize(@program : ProjectScalarProgram?, @unavailable : ProjectScalarProgramUnavailable?)
      raise ArgumentError.new("project lowering requires exactly one outcome") if @program.nil? == @unavailable.nil?
    end

    def success? : Bool
      !@program.nil?
    end
  end

  private class ProjectScalarProgramDraft
    getter source_origins : ProjectSourceOrigins
    getter inventory : ProjectFunctionInventory
    getter root_origin : ProjectSourceOrigin
    getter main : ScalarTree
    getter export : ProjectScalarExport?
    getter root_statement_refs : Array(ProjectSourceRef)
    getter reachable_bodies : Hash(FunctionRef, ProjectScalarFunctionBody)
    getter nominal_method_inventory : ProjectNominalStaticMethodInventory?
    getter reachable_nominal_methods : Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry)

    def initialize(
      @source_origins : ProjectSourceOrigins,
      @inventory : ProjectFunctionInventory,
      @root_origin : ProjectSourceOrigin,
      @main : ScalarTree,
      root_statement_refs : Array(ProjectSourceRef),
      reachable_bodies : Hash(FunctionRef, ProjectScalarFunctionBody),
      @nominal_method_inventory : ProjectNominalStaticMethodInventory?,
      reachable_nominal_methods : Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry),
      @export : ProjectScalarExport?,
    )
      # This private draft receives fresh engine-owned collections. The
      # public program copies them only after charging publication work.
      @root_statement_refs = root_statement_refs
      @reachable_bodies = reachable_bodies
      @reachable_nominal_methods = reachable_nominal_methods
    end
  end

  private class ProjectScalarProgramDraftResult
    getter draft : ProjectScalarProgramDraft?
    getter unavailable : ProjectScalarProgramUnavailable?

    def initialize(@draft : ProjectScalarProgramDraft?, @unavailable : ProjectScalarProgramUnavailable?)
      raise ArgumentError.new("project draft requires exactly one outcome") if @draft.nil? == @unavailable.nil?
    end
  end

  private class ProjectScalarProgramLoweringAbort < Exception
    getter unavailable : ProjectScalarProgramUnavailable

    def initialize(@unavailable : ProjectScalarProgramUnavailable)
      super(@unavailable.diagnostic.message)
    end
  end

  private class ProjectScalarCallSite
    getter span : SourceSpan
    getter reference : FunctionRef

    def initialize(@span : SourceSpan, @reference : FunctionRef)
    end
  end

  # The scalar lowerer intentionally catches ScalarCallResolutionError and
  # returns only its NativeDiagnostic. This adapter records the exact project
  # error before rethrowing and keeps call/reach accounting project-local.
  private class ProjectScalarCallResolverAdapter < ScalarCallResolver
    getter caller_origin : ProjectSourceOrigin

    @resolver : ProjectCallResolver
    @budget : ScalarCompileBudget
    @call_sites : Array(ProjectScalarCallSite)
    @failure : ProjectCallResolutionError?

    def initialize(
      source_origins : ProjectSourceOrigins,
      inventory : ProjectFunctionInventory,
      @caller_origin : ProjectSourceOrigin,
      @budget : ScalarCompileBudget,
      @deferred_generic_definitions : Hash(String, SourceSpan),
      @mapped_entry : FunctionRef? = nil,
    )
      @resolver = ProjectCallResolver.new(source_origins, inventory, @caller_origin)
      @call_sites = [] of ProjectScalarCallSite
      @failure = nil
    end

    def declared_function?(name : String) : Bool
      !@resolver.inventory.candidates_named(name, @caller_origin).empty? || @deferred_generic_definitions.has_key?(name)
    end

    def fallible_zero_argument_function?(name : String) : Bool
      match = @resolver.inventory.lookup_top_level_free_function(name, @caller_origin).as?(ProjectFunctionUnique)
      !!(match && match.candidate.supported? && match.candidate.fallible? && match.candidate.parameter_count.zero?)
    end

    def zero_argument_function?(name : String) : Bool
      @resolver.zero_argument_function?(name)
    end

    def resolve(name : String, argument_count : Int32, span : SourceSpan) : ScalarResolvedCall
      span.validate_for!(@caller_origin.revision)
      @budget.consume!(span) # one edge for every static call, including repeats
      if lookup = @resolver.inventory.lookup_top_level_free_function(name, @caller_origin).as?(ProjectFunctionUnique)
        # The resolver, ScalarResolvedCall, and ScalarLowerer each retain or
        # request an owned parameter-type array on a successful call.
        count = lookup.candidate.parameter_count.to_i64 * 3_i64
        raise ScalarBudgetExceeded.new(span) if count > ScalarCompileBudget::MAX_ITEMS
        @budget.consume!(span, count.to_i32) if count > 0
      end
      resolved = @resolver.resolve(name, argument_count, span)
      if @mapped_entry == resolved.reference
        raise ProjectCallResolutionError.new(@caller_origin, ProjectCallResolutionFailureKind::UnsupportedSignature,
          NativeDiagnosticCode::InvalidType, "a status-mapped C entry cannot be called as a scalar helper", span)
      end
      @call_sites << ProjectScalarCallSite.new(span, resolved.reference)
      resolved
    rescue error : ProjectCallResolutionError
      failure = error
      if error.failure_kind.missing_captured_function? &&
         @caller_origin.same?(@resolver.inventory.source_origins.root_origin) &&
         @deferred_generic_definitions.has_key?(name)
        message = if @resolver.inventory.typed_failure_mode?
                    "generic call '#{name}' is outside the concrete typed failure profile"
                  else
                    "generic call '#{name}' requires native call-graph lowering. #{NATIVE_CALL_GRAPH_ENTRY_HINT}"
                  end
        failure = ProjectCallResolutionError.new(
          @caller_origin,
          ProjectCallResolutionFailureKind::UnsupportedSignature,
          NativeDiagnosticCode::UnsupportedSyntax,
          message,
          span,
        )
      end
      @failure = failure
      raise failure
    end

    def call_sites : Array(ProjectScalarCallSite)
      @call_sites.dup
    end

    def call_site_count : Int32
      @call_sites.size
    end

    def failure : ProjectCallResolutionError?
      @failure
    end
  end

  # B2 lowers the root and each statically reached free-function body in its
  # own source arena. One aggregate budget covers input walks, calls, bodies,
  # scalar nodes, and publication validation.
  private class ProjectScalarProgramLoweringEngine
    @source_origins : ProjectSourceOrigins
    @inventory : ProjectFunctionInventory
    @root_origin : ProjectSourceOrigin
    @nominal_method_inventory : ProjectNominalStaticMethodInventory?
    @macro_call_admission : ProjectNativeMacroCallAdmission?
    @deferred_generic_definitions = {} of String => SourceSpan

    @stack_object_profile : ScalarStackObjectProfile? = nil

    def initialize(
      @source_origins : ProjectSourceOrigins,
      @inventory : ProjectFunctionInventory,
      @root_origin : ProjectSourceOrigin,
      @nominal_method_inventory : ProjectNominalStaticMethodInventory? = nil,
      @macro_call_admission : ProjectNativeMacroCallAdmission? = nil,
    )
      unless @inventory.source_origins.same?(@source_origins) &&
             @root_origin.same?(@source_origins.root_origin) &&
             @source_origins.owns?(@root_origin)
        raise ArgumentError.new("project lowerer requires the exact sealed root and its inventory")
      end
      if methods = @nominal_method_inventory
        unless methods.class == ProjectNominalStaticMethodInventory && methods.source_origins.same?(@source_origins)
          raise ArgumentError.new("project nominal method inventory belongs to another source seal")
        end
      end
    end

    def lower_draft(budget : ScalarCompileBudget) : ProjectScalarProgramDraftResult
      root_span = @root_origin.tree.resolve(@root_origin.tree.root).span
      charge_inputs!(budget, root_span)
      validate_project_sources!(budget)
      export = ProjectScalarExport.capture(@source_origins, @inventory, budget)
      admit_inventory!(budget, export)

      @stack_object_profile = ScalarStackObjectProfile.build(@source_origins) if @inventory.no_alloc_count > 0
      root_refs = top_level_refs(@root_origin)
      tree = @root_origin.tree
      root_statements = root_refs.reject do |ref|
        node = tree.resolve(ref)
        ProjectFunctionInventory.candidate_definition?(@source_origins, @root_origin, node) ||
          @inventory.failure_declaration?(@root_origin, node) || node.kind.require? ||
          @stack_object_profile.try(&.owns?(ref)) || defer_generic_definition?(tree, node, budget)
      end
      bodies = lower_effect_bodies(budget, export)
      root_span = sequence_span(@root_origin, root_statements)
      root_resolver = ProjectScalarCallResolverAdapter.new(
        @source_origins,
        @inventory,
        @root_origin,
        budget,
        @deferred_generic_definitions,
        export && export.abi.status_map ? export.reference : nil,
      )
      root_result = ScalarLowerer.new(
        @root_origin.revision,
        match_context: ScalarMatchContext.for(@inventory),
        macro_call_admission: @macro_call_admission,
        allow_typed_failure: @inventory.typed_failure_mode?,
      ).lower_roots(
        @root_origin.tree,
        root_statements,
        root_span,
        call_resolver: root_resolver,
        budget: budget,
        project_nominal_method_resolver: project_method_resolver,
      )
      main = root_result.tree || raise_lowering_failure(root_result.diagnostic.not_nil!, @root_origin, root_resolver.failure)

      lower_bodies(budget, export, root_resolver, bodies)

      @deferred_generic_definitions.each do |name, span|
        unsupported!(@root_origin, span, "generic definition '#{name}' requires native call-graph lowering. #{NATIVE_CALL_GRAPH_ENTRY_HINT}")
      end

      charge_count!(budget, @root_origin.tree.resolve(@root_origin.tree.root).span, root_statements.size.to_i64)
      root_refs_owned = root_statements.map { |ref| @root_origin.ref(ref) }
      nominal_methods = reachable_nominal_methods(main, budget)
      draft = ProjectScalarProgramDraft.new(
        @source_origins,
        @inventory,
        @root_origin,
        main,
        root_refs_owned,
        bodies,
        @nominal_method_inventory,
        nominal_methods,
        export,
      )
      ProjectScalarProgramDraftResult.new(draft, nil)
    rescue refusal : ProjectScalarExportRefusal
      ProjectScalarProgramDraftResult.new(nil, ProjectScalarProgramUnavailable.new(
        ProjectScalarProgramUnavailableReason::ProjectLoweringUnavailable, @root_origin, refusal.diagnostic
      ))
    rescue abort : ProjectScalarProgramLoweringAbort
      ProjectScalarProgramDraftResult.new(nil, abort.unavailable)
    rescue abort : ScalarBudgetExceeded
      range = abort.range
      caller = origin_for_span(range) || @root_origin
      ProjectScalarProgramDraftResult.new(
        nil,
        ProjectScalarProgramUnavailable.new(
          ProjectScalarProgramUnavailableReason::ProjectLoweringUnavailable,
          caller,
          NativeDiagnostic.new(NativeDiagnosticCode::BudgetExceeded, abort.message.not_nil!, range)
        )
      )
    rescue error : ArgumentError | IndexError | OverflowError
      ProjectScalarProgramDraftResult.new(
        nil,
        ProjectScalarProgramUnavailable.new(
          ProjectScalarProgramUnavailableReason::ProjectLoweringUnavailable,
          @root_origin,
          NativeDiagnostic.new(
            NativeDiagnosticCode::InvalidScalarTree,
            "project scalar program lowering failed: #{error.message}",
            @root_origin.tree.resolve(@root_origin.tree.root).span
          )
        )
      )
    end

    # A graph-selected root has its own typed main and callable identities.
    # Check the disjoint, non-emitted contract closure on the same source seal.
    def check_contract_bodies(budget : ScalarCompileBudget) : NativeDiagnostic?
      root_span = @root_origin.tree.resolve(@root_origin.tree.root).span
      charge_inputs!(budget, root_span)
      validate_project_sources!(budget)
      @stack_object_profile = ScalarStackObjectProfile.build(@source_origins) if @inventory.no_alloc_count > 0
      names = Set(String).new
      top_level_refs(@root_origin).each do |ref|
        node = @root_origin.tree.resolve(ref)
        budget.consume!(node.span)
        case node.kind
        when .function_def?, .method_def?
          # Include generic MethodDefs that the concrete inventory cannot resolve.
          unless (name = node.name) && names.add?(name)
            unsupported!(@root_origin, node.name_span || node.span, "mixed contract and graph declarations require unique root function names")
          end
          defer_generic_definition?(@root_origin.tree, node, budget)
        end
      end
      bodies = lower_effect_bodies(budget, nil, check_signatures: true)
      lower_bodies(budget, nil, nil, bodies)
      ProjectScalarProgramValidator.validate_body_closure!(@source_origins, @inventory, bodies, budget)
      nil
    rescue abort : ProjectScalarProgramLoweringAbort
      abort.unavailable.diagnostic
    end

    private def lower_effect_bodies(
      budget : ScalarCompileBudget,
      export : ProjectScalarExport?,
      *, check_signatures : Bool = false,
    ) : Hash(FunctionRef, ProjectScalarFunctionBody)
      bodies = {} of FunctionRef => ProjectScalarFunctionBody
      # Check allocation first so shared bodies retain any proven stack
      # placement. A second promise reuses the body, never the first proof.
      {ScalarEffect::NoAlloc, ScalarEffect::NoRaise}.each do |effect|
        next if (effect.no_alloc? ? @inventory.no_alloc_count : @inventory.no_raise_count) == 0
        proof = ProjectScalarEffectCheck.new(@inventory, budget, effect)
        refusal = proof.check do |candidate|
          if body = bodies[candidate.reference]?
            next body.tree
          end
          begin
            admit_candidate!(candidate, budget, export) if check_signatures
            body, _ = lower_function_body(candidate, budget, export, allow_stack_objects: effect.no_alloc?)
            bodies[candidate.reference] = body
            body.tree
          rescue abort : ProjectScalarProgramLoweringAbort
            previous = abort.unavailable
            diagnostic = proof.explain(candidate, previous.caller_origin, previous.diagnostic)
            raise ProjectScalarProgramLoweringAbort.new(ProjectScalarProgramUnavailable.new(
              previous.reason, previous.caller_origin, diagnostic, previous.call_failure_kind))
          end
        end
        if refusal
          span = refusal.range.as(SourceSpan)
          raise_lowering_failure(refusal, origin_for_span(span) || @root_origin, nil)
        end
      end
      bodies
    end

    private def lower_bodies(
      budget : ScalarCompileBudget,
      export : ProjectScalarExport?,
      root_resolver : ProjectScalarCallResolverAdapter?,
      bodies : Hash(FunctionRef, ProjectScalarFunctionBody),
    ) : Nil
      reachable = Set(FunctionRef).new
      pending = [] of ProjectFunctionCandidate
      if export
        budget.consume!(export.span)
        reachable << export.reference
        pending << @inventory.resolve(export.reference)
      end
      @inventory.candidates.each do |candidate|
        next unless @source_origins.adamas_modules? || candidate.fallible? || ScalarContractSyntax.requires_validation?(candidate)
        next unless reachable.add?(candidate.reference)
        budget.consume!(candidate.definition_span)
        pending << candidate
      end
      enqueue_reached!(root_resolver, reachable, pending, budget) if root_resolver

      cursor = 0
      while cursor < pending.size
        candidate = pending[cursor]
        cursor += 1
        reference = candidate.reference
        next if bodies.has_key?(reference)

        candidate = @inventory.resolve(reference)
        admit_candidate!(candidate, budget, nil) unless root_resolver
        body, resolver = lower_function_body(candidate, budget, export)
        budget.consume!(candidate.definition_span) # publish each reached body once
        bodies[reference] = body
        enqueue_reached!(resolver, reachable, pending, budget)
      end
    end

    private def charge_inputs!(budget : ScalarCompileBudget, span : SourceSpan) : Nil
      charge_count!(budget, span, @source_origins.origin_count.to_i64)
      charge_count!(budget, span, @source_origins.require_edge_count.to_i64)
      charge_count!(budget, span, @inventory.candidate_count.to_i64)
      if methods = @nominal_method_inventory
        charge_count!(budget, span, methods.entry_count.to_i64)
      end
    end

    private def project_method_resolver : ProjectNominalStaticMethodCallResolver?
      if methods = @nominal_method_inventory
        ProjectNominalStaticMethodCallResolver.new(@source_origins, methods, @root_origin)
      end
    end

    private def reachable_nominal_methods(
      main : ScalarTree,
      budget : ScalarCompileBudget,
    ) : Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry)
      methods = @nominal_method_inventory
      return {} of NominalStaticMethodRef => ProjectNominalStaticMethodEntry unless methods

      root_span = main.resolve(main.root).span
      canonicalized = canonical_nominal_method_entries(methods.not_nil!, budget, root_span)
      canonical = canonicalized[0]
      canonical_index = canonicalized[1]
      result = {} of NominalStaticMethodRef => ProjectNominalStaticMethodEntry
      pending = [] of NominalStaticMethodRef
      charge_count!(budget, root_span, main.root.index + 1_i64)
      main.nodes.each do |node|
        unless node.class == ScalarNode
          raise ArgumentError.new("project main contains an inexact scalar node")
        end
        reference = node.nominal_static_method_ref
        next unless reference

        enqueue_nominal_method!(reference, node.span, canonical, canonical_index, result, pending, budget)
        budget.consume!(node.span)
      end

      cursor = 0
      while cursor < pending.size
        reference = pending[cursor]
        cursor += 1
        entry = result[reference]?
        raise ArgumentError.new("reachable nominal method is absent from its canonical map") unless entry

        body = entry.not_nil!.method_record.body
        body_span = body.resolve(body.root).span
        charge_count!(budget, body_span, body.root.index + 1_i64)
        body.nodes.each do |node|
          unless node.class == ScalarNode
            raise ArgumentError.new("nominal method body contains an inexact scalar node")
          end
          next unless node.kind.function_call?

          target = node.call_target
          unless target && target.class == ScalarCallTarget && target.function_ref.nil?
            raise ArgumentError.new("nominal helper call does not carry an exact nominal target")
          end
          child_reference = target.not_nil!.nominal_static_method_ref
          raise ArgumentError.new("nominal helper call has no method reference") unless child_reference
          enqueue_nominal_method!(child_reference.not_nil!, node.span, canonical, canonical_index, result, pending, budget)
          budget.consume!(node.span)
        end
      end
      result
    end

    private def canonical_nominal_method_entries(
      methods : ProjectNominalStaticMethodInventory,
      budget : ScalarCompileBudget,
      span : SourceSpan,
    ) : Tuple(Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry), NominalStaticMethodIndex?)
      count = methods.entry_count.to_i64
      # Charge the defensive entry snapshot and the ref-keyed map before either
      # collection is materialized or grows.
      charge_count!(budget, span, count)
      entries = methods.entries
      unless entries.size.to_i64 == count
        raise ArgumentError.new("nominal method inventory changed while taking its entry snapshot")
      end
      charge_count!(budget, span, count)
      canonical = {} of NominalStaticMethodRef => ProjectNominalStaticMethodEntry
      canonical_index : NominalStaticMethodIndex? = nil
      entries.each do |entry|
        methods.authenticate_entry!(entry, budget)
        record = entry.method_record
        reference = record.reference
        unless reference.class == NominalStaticMethodRef &&
               entry.method_index.resolve(reference) == record
          raise ArgumentError.new("nominal inventory entry has no canonical method reference")
        end
        if owner_index = canonical_index
          unless entry.method_index.table_owner == owner_index.table_owner &&
                 entry.method_index.parse_result.same?(owner_index.parse_result) &&
                 entry.method_index.syntax_tree.same?(owner_index.syntax_tree)
            raise ArgumentError.new("nominal inventory entries do not share one helper index")
          end
        else
          canonical_index = entry.method_index
        end
        if canonical.has_key?(reference)
          raise ArgumentError.new("nominal inventory contains a duplicate method reference")
        end
        canonical[reference] = entry
      end
      {canonical, canonical_index}
    end

    private def enqueue_nominal_method!(
      reference : NominalStaticMethodRef,
      span : SourceSpan,
      canonical : Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry),
      canonical_index : NominalStaticMethodIndex?,
      reached : Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry),
      pending : Array(NominalStaticMethodRef),
      budget : ScalarCompileBudget,
    ) : Nil
      unless reference.class == NominalStaticMethodRef
        raise ArgumentError.new("nominal call has an inexact method reference")
      end
      index = canonical_index || raise ArgumentError.new("nominal call has no authenticated helper index")
      # The owner's class/slot must be checked before invoking the ref's hash.
      record = index.resolve(reference)
      entry = canonical[reference]?
      unless entry && entry.not_nil!.method_record.reference == reference && entry.not_nil!.method_record == record
        raise ArgumentError.new("nominal call target is not in the authenticated helper unit")
      end
      return if reached.has_key?(reference)

      # A new map entry and work-queue slot are both charged before insertion.
      budget.consume!(span, 2)
      reached[reference] = entry.not_nil!
      pending << reference
    end

    private def charge_count!(budget : ScalarCompileBudget, span : SourceSpan, count : Int64) : Nil
      return if count <= 0
      raise ScalarBudgetExceeded.new(span) if count > ScalarCompileBudget::MAX_ITEMS

      budget.consume!(span, count.to_i32)
    end

    # Defer a root generic definition so lowering can locate a reached call.
    # The publication guard also refuses definitions with no reached call.
    private def defer_generic_definition?(tree : SyntaxTree, node : SyntaxNode, budget : ScalarCompileBudget) : Bool
      return false unless tree.language_profile.experimental_adamas? && node.kind.method_def?
      signature = tree.resolve(node.children.first)
      return false if CallableTypeFormals.refs(tree, signature).empty?

      budget.consume!(node.span)
      @deferred_generic_definitions[node.name.not_nil!] ||= node.name_span || node.span
      true
    end

    private def validate_project_sources!(budget : ScalarCompileBudget) : Nil
      ProjectScalarProgramValidator.validate_source_graph!(@source_origins, budget)
      root_span = @root_origin.tree.resolve(@root_origin.tree.root).span
      charge_count!(budget, root_span, @source_origins.origin_count.to_i64)
      origins = @source_origins.origins
      charge_count!(budget, root_span, @source_origins.require_edge_count.to_i64)
      all_edges = @source_origins.require_edges
      no_alloc_count = 0
      no_raise_count = 0
      origins.each do |origin|
        charge_count!(budget, origin.tree.resolve(origin.tree.root).span, origin.tree.node_count)
        top_refs = top_level_refs(origin)
        top_set = top_refs.to_set
        require_refs = [] of NodeRef
        charge_count!(budget, origin.tree.resolve(origin.tree.root).span, origin.tree.node_count)
        origin_nodes = origin.tree.nodes
        origin_nodes.each do |node|
          no_alloc_count += 1 if node.kind.no_alloc_restriction?
          no_raise_count += 1 if node.kind.no_raise_restriction?
          next unless node.kind.require?
          require_refs << node.ref
          unless top_set.includes?(node.ref)
            unsupported!(origin, node.span, "Require is only admitted as a project top-level declaration")
          end
        end
        validate_unit_requires!(origin, require_refs, all_edges, budget)

        next if origin.same?(@root_origin)
        if @source_origins.adamas_modules? && (entry = origin.tree.root_c_exports.first?)
          unsupported!(origin, entry.span, "only the root module can declare a C entry. Use export def for a module function")
        end
        top_refs.each do |ref|
          node = origin.tree.resolve(ref)
          unless node.kind.function_def? || node.kind.require? ||
                 (!@source_origins.adamas_modules? && @nominal_method_inventory && @nominal_method_inventory.not_nil!.owns_dependency_class?(origin, ref))
            unsupported!(origin, node.span, "dependency units may contain only free functions, validated Require declarations, and the admitted method class")
          end
        end
      end
      unless no_raise_count == @inventory.no_raise_count
        raise ArgumentError.new("no raise declarations differ from the sealed scalar inventory")
      end
      unless no_alloc_count == @inventory.no_alloc_count
        raise ArgumentError.new("no alloc declarations differ from the sealed scalar inventory")
      end
    end

    private def validate_unit_requires!(
      origin : ProjectSourceOrigin,
      require_refs : Array(NodeRef),
      all_edges : Array(LocalRequireEdge),
      budget : ScalarCompileBudget,
    ) : Nil
      refs = require_refs.sort_by do |ref|
        node = origin.tree.resolve(ref)
        {node.span.start_byte, node.span.end_byte}
      end
      charge_count!(budget, origin.tree.resolve(origin.tree.root).span, @source_origins.require_edge_count_for(origin).to_i64)
      edges = @source_origins.require_edges_for(origin)
      unless refs.size == edges.size
        span = refs.first?.try { |ref| origin.tree.resolve(ref).span } || origin.tree.resolve(origin.tree.root).span
        unsupported!(origin, span, "authored Require nodes differ from the sealed consumer edge list")
      end
      refs.each_with_index do |ref, index|
        node = origin.tree.resolve(ref)
        edge = edges[index]
        global_edge = edge.ordinal < all_edges.size.to_u64 ? all_edges[edge.ordinal.to_i]? : nil
        unless global_edge.try(&.same?(edge)) == true && edge.class == LocalRequireEdge &&
               edge.consumer == origin.unit_key && edge.consumer_revision.same?(origin.revision) &&
               edge.resolution.resolved? && edge.target && node.kind.require? &&
               node.value == edge.literal && same_span?(node.span, edge.source_range, origin.revision)
          unsupported!(origin, node.span, "authored Require does not match its exact sealed edge, target, and source owner")
        end
      end
    end

    private def admit_inventory!(budget : ScalarCompileBudget, export : ProjectScalarExport?) : Nil
      charge_count!(budget, @root_origin.tree.resolve(@root_origin.tree.root).span, @inventory.candidate_count.to_i64)
      if conflict = @inventory.name_conflict
        message = @source_origins.adamas_modules? ? "ambiguous module function '#{conflict.name}' in the same file scope" : "duplicate top-level free-function names are outside the B2 profile"
        unsupported!(conflict.origin, conflict.definition_span, message)
      end
      @inventory.candidates.each do |candidate|
        admit_candidate!(candidate, budget, export)
      end
    end

    private def admit_candidate!(candidate : ProjectFunctionCandidate, budget : ScalarCompileBudget, export : ProjectScalarExport?) : Nil
      budget.consume!(candidate.definition_span)
      charge_count!(budget, candidate.definition_span, candidate.parameter_count.to_i64)
      parameter_types = candidate.parameter_types
      export_kind = export.try(&.kind) || ScalarExportKind::Scalar
      if candidate.fallible? && !candidate.failure_type
        failure_span = candidate.failure_type_span || candidate.failure_restriction_span || candidate.definition_span
        unsupported!(candidate.origin, failure_span, candidate.unsupported_reason || "unsupported typed failure error type")
      end
      unless candidate.supported? && candidate.signature_fact.try(&.supported_shape) == true &&
             !candidate.result_type.nil? && parameter_types.size == candidate.parameter_count
        if !export && candidate.origin.tree.language_profile.experimental_adamas?
          refuse_qualified_concrete_type!(candidate)
        end
        unsupported!(candidate.origin, candidate.definition_span, "every captured free function requires an explicit supported scalar signature")
      end
      if message = candidate.export_scope_error(export_kind)
        unsupported!(candidate.origin, candidate.definition_span, message)
      end
    end

    private def refuse_qualified_concrete_type!(candidate : ProjectFunctionCandidate) : Nil
      signature = candidate.signature_fact
      return unless signature && signature.supported_shape

      parameter = signature.parameters.find { |fact| fact.scalar_type.nil? }
      type_ref = if parameter
                   parameter.type_ref
                 elsif signature.result_scalar_type.nil?
                   signature.result_type_ref
                 end
      return unless type_ref

      node = @source_origins.resolve(type_ref).node
      return unless node.kind.path? && node.path_is_absolute && node.children.size == 1
      name = candidate.origin.tree.resolve(node.children.first).name
      return unless name.in?("Int32", "Bool")

      unsupported!(candidate.origin, node.span,
        "type '::#{name}' is outside concrete scalar lowering. #{NATIVE_CALL_GRAPH_ENTRY_HINT}. For calls without generics, concrete lowering uses unqualified types")
    end

    private def lower_function_body(
      candidate : ProjectFunctionCandidate,
      budget : ScalarCompileBudget,
      export : ProjectScalarExport?,
      allow_stack_objects : Bool = false,
    ) : Tuple(ProjectScalarFunctionBody, ProjectScalarCallResolverAdapter)
      origin = candidate.origin
      definition = @source_origins.resolve(candidate.definition_ref).node
      unless ProjectFunctionInventory.candidate_definition?(@source_origins, origin, definition) &&
             definition.children.size == 2 && definition.name == candidate.name
        unsupported!(origin, candidate.definition_span, "function candidate no longer matches its source definition")
      end
      signature = origin.tree.resolve(definition.children.first)
      body_source = origin.tree.resolve(definition.children.last)
      signature_fact = candidate.signature_fact || raise ArgumentError.new("supported candidate lost its signature facts")
      charge_count!(budget, signature.span, signature_fact.parameter_count.to_i64)
      parameter_facts = signature_fact.parameters
      parameters = [] of ScalarParameter
      parameter_facts.each do |fact|
        parameter_node = @source_origins.resolve(fact.syntax_ref).node
        name = fact.name || unsupported!(origin, fact.span, "supported parameter has no source name")
        name_span = fact.name_span || unsupported!(origin, fact.span, "supported parameter has no source name span")
        scalar_type = fact.scalar_type || unsupported!(origin, fact.span, "supported parameter has no scalar type")
        type_ref = fact.type_ref || unsupported!(origin, fact.span, "supported parameter has no exact type child")
        type_node = @source_origins.resolve(type_ref).node
        expected_parameter_kind = signature.kind.function_signature? ? parameter_node.kind.parameter? : parameter_node.kind.method_parameter?
        unless expected_parameter_kind && parameter_node.children.size == 1 &&
               parameter_node.name == name && parameter_node.name_span.try { |span| same_span?(span, name_span, origin.revision) } == true &&
               type_node.ref == parameter_node.children.first && fact.supported_shape
          unsupported!(origin, fact.span, "parameter facts do not match the exact supported source shape")
        end
        parameters << ScalarParameter.new(name, scalar_type, name_span, fact.syntax_ref.node_ref)
      end

      result_type = candidate.result_type || unsupported!(origin, candidate.definition_span, "supported candidate has no result type")
      body_roots = body_source.children.flat_map do |ref|
        child = origin.tree.resolve(ref)
        child.kind.expressions? ? child.children : [ref]
      end
      body_span = sequence_span(origin, body_roots)
      resolver = ProjectScalarCallResolverAdapter.new(
        @source_origins, @inventory, origin, budget, @deferred_generic_definitions,
        export && export.abi.status_map ? export.reference : nil,
      )
      body_result = ScalarLowerer.new(
        origin.revision,
        match_context: ScalarMatchContext.for(@inventory, candidate),
        macro_call_admission: @macro_call_admission,
        export_kind: export.try(&.kind) || ScalarExportKind::Scalar,
        allows_local_union: !candidate.fallible? && export.try(&.allows_local_union?) == true,
        failure_domain: candidate.failure_domain,
        status_map: export && export.reference == candidate.reference ? export.abi.status_map : nil,
        scope_result: origin.tree.language_profile.experimental_adamas? ? result_type : nil,
        allow_typed_failure: @inventory.typed_failure_mode?,
        failure_type: candidate.fallible? ? candidate.failure_type : nil,
      ).lower_roots(
        origin.tree,
        body_roots,
        body_span,
        parameters,
        resolver,
        budget,
        stack_object_profile: (allow_stack_objects && origin.same?(@root_origin)) ? @stack_object_profile : nil,
        contract_result: result_type,
      )
      tree = body_result.tree || raise_lowering_failure(body_result.diagnostic.not_nil!, origin, resolver.failure)
      unless tree.result_type == result_type || tree.terminates?(tree.root)
        message, span = if body_roots.empty?
                          callable = export && export.reference != candidate.reference ? "scalar def helper" : "function"
                          {"#{callable} '#{candidate.name}' requires a body that returns #{result_type}", candidate.name_span}
                        else
                          {"function body result differs from its declared scalar type", body_source.span}
                        end
        unavailable = ProjectScalarProgramUnavailable.new(
          ProjectScalarProgramUnavailableReason::ProjectLoweringUnavailable,
          origin,
          NativeDiagnostic.new(NativeDiagnosticCode::InvalidType, message, span)
        )
        raise ProjectScalarProgramLoweringAbort.new(unavailable)
      end

      charge_count!(budget, definition.span, parameters.size.to_i64)
      body = ProjectScalarFunctionBody.issue(
        candidate,
        origin,
        origin.ref(body_source.ref),
        tree,
        parameters
      )
      {body, resolver}
    end

    private def enqueue_reached!(
      resolver : ProjectScalarCallResolverAdapter,
      reachable : Set(FunctionRef),
      pending : Array(ProjectFunctionCandidate),
      budget : ScalarCompileBudget,
    ) : Nil
      span = resolver.caller_origin.tree.resolve(resolver.caller_origin.tree.root).span
      charge_count!(budget, span, resolver.call_site_count.to_i64)
      enqueue_reached!(resolver.call_sites, reachable, pending, budget)
    end

    private def enqueue_reached!(
      call_sites : Array(ProjectScalarCallSite),
      reachable : Set(FunctionRef),
      pending : Array(ProjectFunctionCandidate),
      budget : ScalarCompileBudget,
    ) : Nil
      call_sites.sort_by! { |site| {site.span.start_byte, site.span.end_byte} }
      call_sites.each do |site|
        candidate = @inventory.resolve(site.reference)
        next unless reachable.add?(candidate.reference)
        budget.consume!(site.span) # first reach and queue publication
        pending << candidate
      end
    end

    private def raise_lowering_failure(
      diagnostic : NativeDiagnostic,
      fallback_origin : ProjectSourceOrigin,
      call_error : ProjectCallResolutionError?,
    ) : NoReturn
      caller = call_error.try(&.caller_origin) || fallback_origin
      failure_kind = call_error.try(&.failure_kind)
      unavailable = ProjectScalarProgramUnavailable.new(
        ProjectScalarProgramUnavailableReason::ProjectLoweringUnavailable,
        caller,
        diagnostic,
        failure_kind
      )
      raise ProjectScalarProgramLoweringAbort.new(unavailable)
    end

    private def unsupported!(origin : ProjectSourceOrigin, span : SourceSpan, message : String) : NoReturn
      raise ProjectScalarProgramLoweringAbort.new(
        ProjectScalarProgramUnavailable.new(
          ProjectScalarProgramUnavailableReason::ProjectLoweringUnavailable,
          origin,
          NativeDiagnostic.new(NativeDiagnosticCode::UnsupportedSyntax, message, span)
        )
      )
    end

    private def origin_for_span(span : SourceSpan) : ProjectSourceOrigin?
      @source_origins.origin_for_span(span)
    end

    private def top_level_refs(origin : ProjectSourceOrigin) : Array(NodeRef)
      root = origin.tree.resolve(origin.tree.root)
      if root.kind.nop?
        [] of NodeRef
      elsif root.kind.expressions?
        root.children
      else
        [origin.tree.root]
      end
    end

    private def sequence_span(origin : ProjectSourceOrigin, refs : Array(NodeRef)) : SourceSpan
      if refs.empty?
        SourceSpan.new(origin.revision, 0_i64, 0_i64)
      else
        first = origin.tree.resolve(refs.first).span
        last = origin.tree.resolve(refs.last).span
        SourceSpan.new(origin.revision, first.start_byte, last.end_byte)
      end
    end

    private def same_span?(left : SourceSpan, right : SourceSpan, revision : SourceRevision) : Bool
      left.validate_for!(revision)
      right.validate_for!(revision)
      left.start_byte == right.start_byte && left.end_byte == right.end_byte
    rescue ArgumentError
      false
    end
  end

  # The only program issuer accepts sealed source inputs and runs the exact
  # lowering engine itself. No caller-supplied ScalarTree can cross this
  # publication boundary.
  class ProjectScalarProgram
    def self.lower(
      source_origins : ProjectSourceOrigins,
      inventory : ProjectFunctionInventory,
      root_origin : ProjectSourceOrigin,
      budget : ScalarCompileBudget = ScalarCompileBudget.new,
      nominal_method_inventory : ProjectNominalStaticMethodInventory? = nil,
      macro_call_admission : ProjectNativeMacroCallAdmission? = nil,
    ) : ProjectScalarProgramLoweringResult
      unless source_origins.class == ProjectSourceOrigins &&
             inventory.class == ProjectFunctionInventory &&
             root_origin.class == ProjectSourceOrigin
        raise ArgumentError.new("project program issuer requires exact sealed input classes")
      end
      unless budget.class == ScalarCompileBudget
        raise ArgumentError.new("project program issuer requires the exact aggregate budget class")
      end
      if methods = nominal_method_inventory
        unless methods.class == ProjectNominalStaticMethodInventory && methods.source_origins.same?(source_origins)
          raise ArgumentError.new("project program issuer requires a method inventory for this exact source seal")
        end
      end

      engine = ProjectScalarProgramLoweringEngine.new(
        source_origins,
        inventory,
        root_origin,
        nominal_method_inventory,
        macro_call_admission,
      )
      result = engine.lower_draft(budget)
      if unavailable = result.unavailable
        return ProjectScalarProgramLoweringResult.new(nil, unavailable)
      end

      draft = result.draft.not_nil!
      root_span = draft.root_origin.tree.resolve(draft.root_origin.tree.root).span
      charge_count!(budget, root_span, draft.root_statement_refs.size.to_i64)
      charge_count!(budget, root_span, draft.reachable_bodies.size.to_i64)
      ProjectScalarProgramValidator.validate!(
        draft.source_origins,
        draft.inventory,
        draft.root_origin,
        draft.main,
        draft.root_statement_refs,
        draft.reachable_bodies,
        budget,
        draft.nominal_method_inventory,
        draft.export,
      )
      nominal_methods = ProjectScalarProgram.copy_reachable_nominal_methods(
        draft.source_origins,
        draft.nominal_method_inventory,
        draft.reachable_nominal_methods,
        budget,
      )
      if methods = draft.nominal_method_inventory
        ProjectNominalStaticMethodProgramValidator.validate!(
          draft.source_origins,
          draft.inventory,
          methods,
          draft.root_origin,
          draft.main,
          nominal_methods,
          budget,
        )
      end
      program = new(
        draft.source_origins,
        draft.inventory,
        draft.root_origin,
        draft.main,
        draft.root_statement_refs,
        draft.reachable_bodies,
        draft.nominal_method_inventory,
        nominal_methods,
        budget,
        draft.export,
      )
      ProjectScalarProgramLoweringResult.new(program, nil)
    rescue abort : ScalarBudgetExceeded
      unavailable_for_error(
        source_origins,
        source_origins.root_origin,
        NativeDiagnostic.new(NativeDiagnosticCode::BudgetExceeded, abort.message.not_nil!, abort.range)
      )
    rescue error : ScalarMatchError
      unavailable_for_error(source_origins, source_origins.root_origin,
        NativeDiagnostic.new(NativeDiagnosticCode::InvalidType, error.message.not_nil!, error.span))
    rescue error : ArgumentError | IndexError | OverflowError
      # Never consult virtual getters on an input subclass during refusal.
      raise error unless source_origins.class == ProjectSourceOrigins

      unavailable_for_error(
        source_origins,
        source_origins.root_origin,
        NativeDiagnostic.new(
          NativeDiagnosticCode::InvalidScalarTree,
          "project scalar program validation failed: #{error.message}",
          source_origins.root_origin.tree.resolve(source_origins.root_origin.tree.root).span
        )
      )
    end

    private def self.unavailable_for_error(
      source_origins : ProjectSourceOrigins,
      root_origin : ProjectSourceOrigin,
      diagnostic : NativeDiagnostic,
    ) : ProjectScalarProgramLoweringResult
      caller = root_origin
      if range = diagnostic.range.as?(SourceSpan)
        caller = source_origins.origin_for_span(range) || root_origin
      end
      ProjectScalarProgramLoweringResult.new(
        nil,
        ProjectScalarProgramUnavailable.new(
          ProjectScalarProgramUnavailableReason::ProjectLoweringUnavailable,
          caller,
          diagnostic
        )
      )
    end

    private def self.charge_count!(budget : ScalarCompileBudget, span : SourceSpan, count : Int64) : Nil
      return if count <= 0
      raise ScalarBudgetExceeded.new(span) if count > ScalarCompileBudget::MAX_ITEMS
      budget.consume!(span, count.to_i32)
    end
  end

  # Preserve the original small B2 call surface while routing all issuance
  # through ProjectScalarProgram's source-only entry.
  class ProjectScalarProgramLowerer
    @source_origins : ProjectSourceOrigins
    @inventory : ProjectFunctionInventory
    @root_origin : ProjectSourceOrigin
    @nominal_method_inventory : ProjectNominalStaticMethodInventory?
    @macro_call_admission : ProjectNativeMacroCallAdmission?

    def initialize(
      @source_origins : ProjectSourceOrigins,
      @inventory : ProjectFunctionInventory,
      @root_origin : ProjectSourceOrigin,
      nominal_method_inventory : ProjectNominalStaticMethodInventory? = nil,
      macro_call_admission : ProjectNativeMacroCallAdmission? = nil,
    )
      unless @source_origins.class == ProjectSourceOrigins &&
             @inventory.class == ProjectFunctionInventory &&
             @root_origin.class == ProjectSourceOrigin
        raise ArgumentError.new("project lowerer requires exact sealed input classes")
      end

      unless @inventory.source_origins.same?(@source_origins) &&
             @root_origin.same?(@source_origins.root_origin) &&
             @source_origins.owns?(@root_origin)
        raise ArgumentError.new("project lowerer requires the exact sealed root and its inventory")
      end
      if methods = nominal_method_inventory
        unless methods.class == ProjectNominalStaticMethodInventory && methods.source_origins.same?(@source_origins)
          raise ArgumentError.new("project lowerer requires a method inventory for this exact source seal")
        end
      end
      @nominal_method_inventory = nominal_method_inventory
      @macro_call_admission = macro_call_admission
    end

    def check_contract_bodies(budget : ScalarCompileBudget) : NativeDiagnostic?
      ProjectScalarProgramLoweringEngine.new(
        @source_origins, @inventory, @root_origin, macro_call_admission: @macro_call_admission).check_contract_bodies(budget)
    end

    def lower(budget : ScalarCompileBudget = ScalarCompileBudget.new) : ProjectScalarProgramLoweringResult
      ProjectScalarProgram.lower(
        @source_origins,
        @inventory,
        @root_origin,
        budget,
        @nominal_method_inventory,
        @macro_call_admission,
      )
    end
  end
end
