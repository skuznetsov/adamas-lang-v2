require "./project_callable_candidate_catalog"
require "./project_hir/project_hir_type_unifier"
require "./project_hir/adamas_scalar_generic_body"

module AdamasV2
  # A short-lived declaration-selection session for one immutable callable
  # index. Symbolic body applications constrain selection. Executable body
  # checks and native graph publication belong to the consuming builder.
  class ProjectCallableBatchSession
    getter index : ProjectCallableIndex

    @generic_bodies : AdamasScalarGenericBody?
    private alias BodySelections = Hash(Array(ProjectCallableScalarType), ProjectCallableBatchSiteSelection)

    @candidate_catalog : ProjectCallableCandidateCatalog
    @sites : Array(ProjectDeclarationCallSite)
    @sites_by_invocation_ref : Hash(ProjectNominalNodeRef, Array(ProjectDeclarationCallSite))
    @declaration_sites_by_invocation_ref : Hash(ProjectNominalNodeRef, Array(ProjectDeclarationCallSite))
    @unknowns_by_source_ref : Hash(ProjectNominalNodeRef, Array(ProjectDeclarationUnknown))
    @selections : Array(ProjectCallableBatchSiteSelection)
    @selection_by_invocation_ref : Hash(ProjectNominalNodeRef, ProjectCallableBatchSiteSelection)
    @primitive_dispositions : Array(ProjectCallableBatchPrimitiveDisposition)
    @primitive_by_invocation_ref : Hash(ProjectNominalNodeRef, ProjectCallableBatchPrimitiveDisposition)
    @conflicted_invocation_refs : Hash(ProjectNominalNodeRef, Bool)

    def initialize(@index : ProjectCallableIndex)
      raise ArgumentError.new("callable batch requires an exact callable index") unless @index.class == ProjectCallableIndex
      @candidate_catalog = ProjectCallableCandidateCatalog.from_index(@index)
      @sites = @index.inventory.call_sites
      @sites_by_invocation_ref = {} of ProjectNominalNodeRef => Array(ProjectDeclarationCallSite)
      @declaration_sites_by_invocation_ref = {} of ProjectNominalNodeRef => Array(ProjectDeclarationCallSite)
      @sites.each do |site|
        ref = site.invocation.source_ref
        if sites = @sites_by_invocation_ref[ref]?
          sites << site
        else
          @sites_by_invocation_ref[ref] = [site]
        end
        next unless site.scope.declaration_scope?
        if sites = @declaration_sites_by_invocation_ref[ref]?
          sites << site
        else
          @declaration_sites_by_invocation_ref[ref] = [site]
        end
      end
      @unknowns_by_source_ref = {} of ProjectNominalNodeRef => Array(ProjectDeclarationUnknown)
      @index.inventory.unknowns.each do |unknown|
        ref = unknown.node.source_ref
        if entries = @unknowns_by_source_ref[ref]?
          entries << unknown
        else
          @unknowns_by_source_ref[ref] = [unknown]
        end
      end
      @body_selections = {} of ProjectNominalNodeRef => BodySelections
      @selections = [] of ProjectCallableBatchSiteSelection
      @selection_by_invocation_ref = {} of ProjectNominalNodeRef => ProjectCallableBatchSiteSelection
      @primitive_dispositions = [] of ProjectCallableBatchPrimitiveDisposition
      @primitive_by_invocation_ref = {} of ProjectNominalNodeRef => ProjectCallableBatchPrimitiveDisposition
      @conflicted_invocation_refs = {} of ProjectNominalNodeRef => Bool
    end

    # The demand is supplied by the active consumer after checking the call's
    # argument expressions. A Found result selects only the declared signature.
    def select(
      site : ProjectDeclarationCallSite,
      argument_types : Array(ProjectCallableScalarType),
    ) : ProjectCallableLookupResult
      return invalid_site unless issued_site?(site)
      if primitive_for(site) || explicit_generic_body_site?(site)
        mark_conflicted(site)
        return unknown_selection
      end

      if selection = selection_for(site)
        if selection.argument_types == argument_types
          return selection.result unless conflicted?(site)
        end
        mark_conflicted(site)
        return unknown_selection
      end

      if conflicted?(site)
        return unknown_selection
      end

      result = generic_forall_selection(site, argument_types) || @index.lookup_for_batch(site, argument_types)
      selection = ProjectCallableBatchSiteSelection.new(site, result, argument_types)
      @selections << selection
      @selection_by_invocation_ref[site.invocation.source_ref] = selection
      result
    end

    private def explicit_generic_body_site?(site : ProjectDeclarationCallSite) : Bool
      owner = site.enclosing_callable
      return false unless owner && @index.sources.tree_for(owner.source_ref.unit_key).language_profile.experimental_adamas?
      event = @index.declaration_event(owner.source_ref)
      !!(event && event.generic_callable? && !event.callable_forall_list)
    end

    def generic_body(declaration : ProjectHirNodeHandle)
      (@generic_bodies ||= AdamasScalarGenericBody.new(@index)).check(declaration)
    end

    # One rigid source edge can be instantiated in several callers. Only a
    # body-owned checked edge can enter this table. Top-level hooks and
    # ordinary calls keep their original single-demand conflict semantics.
    def select_generic_body_call(
      site : ProjectDeclarationCallSite,
      argument_types : Array(ProjectCallableScalarType),
      enclosing_bindings : Array(ProjectCallableScalarType),
    ) : ProjectCallableLookupResult
      return invalid_site unless issued_site?(site)
      owner = site.enclosing_callable
      return invalid_site unless owner && site.scope.non_declaration_scan? &&
                                 @index.sources.tree_for(owner.source_ref.unit_key).language_profile.experimental_adamas?
      proof = generic_body(owner)
      unless proof.is_a?(AdamasScalarGenericBody::Checked) && proof.formal_count == enclosing_bindings.size &&
             (edge = proof.edge(site)) && edge.accepts?(argument_types, enclosing_bindings) &&
             !primitive_for(site) && !selection_for(site) && !conflicted?(site)
        mark_conflicted(site)
        return unknown_selection
      end

      instances = @body_selections[site.invocation.source_ref] ||= BodySelections.new
      if existing = instances[enclosing_bindings]?
        return existing.result if existing.argument_types == argument_types
        mark_conflicted(site)
        return unknown_selection
      end
      result = generic_forall_selection(site, argument_types)
      unless result.is_a?(ProjectCallableLookupFound) && result.declaration.source_ref == edge.application.candidate_declaration_ref
        mark_conflicted(site)
        return result.is_a?(ProjectCallableLookupUnknown) ? result : unknown_selection
      end
      selection = ProjectCallableBatchSiteSelection.new(site, result, argument_types, enclosing_bindings)
      instances[enclosing_bindings.dup] = selection
      @selections << selection
      result
    end

    # Returns the recorded declaration demand/result for the exact issued site.
    def selection_for(site : ProjectDeclarationCallSite) : ProjectCallableBatchSiteSelection?
      return nil unless issued_site?(site)
      selection = @selection_by_invocation_ref[site.invocation.source_ref]?
      selection if selection.try(&.call_site.same?(site))
    end

    # Reports only source-authenticated generic candidates. Native callers use
    # this fact to choose the guarded route; other states remain subject to the
    # ordinary lookup refusal and admission checks.
    def has_generic_callable_candidate?(site : ProjectDeclarationCallSite) : Bool
      any_callable_candidate?(site) { |event| generic_candidate?(event) }
    end

    private def generic_candidate?(event : ProjectDeclarationEvent) : Bool
      event.generic_callable? || @index.private_signature(event).is_a?(ProjectHirPrivateGenericSignature)
    end

    def has_forall_candidate?(site : ProjectDeclarationCallSite) : Bool
      any_callable_candidate?(site) { |event| !event.callable_forall_list.nil? }
    end

    # Records a bounded primitive result only when it is tied to this exact
    # direct binary Operator site and its exact ordered source children.
    def record_primitive(
      site : ProjectDeclarationCallSite,
      operand_refs : Array(ProjectHirNodeHandle),
      operand_types : Array(ProjectCallableScalarType),
      result_type : ProjectCallableScalarType,
    ) : ProjectCallableBatchPrimitiveRecordResult
      return ProjectCallableBatchPrimitiveRejected.new(ProjectCallableBatchUnknownReason::ForeignOrStaleCallSite) unless issued_site?(site)
      return ProjectCallableBatchPrimitiveRejected.new(ProjectCallableBatchUnknownReason::ConflictingDemand) if conflicted?(site)

      if selection_for(site) || explicit_generic_body_site?(site)
        mark_conflicted(site)
        return ProjectCallableBatchPrimitiveRejected.new(ProjectCallableBatchUnknownReason::ConflictingDemand)
      end

      if existing = primitive_for(site)
        if same_primitive?(existing, site, operand_refs, operand_types, result_type)
          return ProjectCallableBatchPrimitiveRecorded.new(existing)
        end
        mark_conflicted(site)
        return ProjectCallableBatchPrimitiveRejected.new(ProjectCallableBatchUnknownReason::ConflictingDemand)
      end

      return ProjectCallableBatchPrimitiveRejected.new(ProjectCallableBatchUnknownReason::UnsupportedPrimitiveSite) unless valid_primitive_site?(site, operand_refs, operand_types, result_type)

      disposition = ProjectCallableBatchPrimitiveDisposition.issue(
        site,
        primitive_operator(site).not_nil!,
        operand_refs,
        operand_types,
        result_type
      )
      @primitive_dispositions << disposition
      @primitive_by_invocation_ref[site.invocation.source_ref] = disposition
      ProjectCallableBatchPrimitiveRecorded.new(disposition)
    end

    # Reconciles the raw declaration-hook stream. Non-hook barriers remain
    # blockers; this does not certify body traversal, body result types, or
    # executable graph publication.
    def finish : ProjectCallableBatchReconciliation
      blockers = [] of ProjectHirNodeHandle
      blocker_refs = {} of ProjectNominalNodeRef => Bool
      unknowns = @index.inventory.unknowns

      unknowns.each do |unknown|
        unless unknown.reason.unexpanded_hook?
          add_blocker(blockers, blocker_refs, unknown.node)
          next
        end

        matching_sites = (@declaration_sites_by_invocation_ref[unknown.node.source_ref]? || [] of ProjectDeclarationCallSite).select do |site|
          site.hook_barrier && site.hook_barrier_reason == unknown.reason
        end
        unless matching_sites.size == 1
          add_blocker(blockers, blocker_refs, unknown.node)
          next
        end

        site = matching_sites.first.not_nil!
        unless hook_owner_matches?(site, unknown)
          add_blocker(blockers, blocker_refs, unknown.node)
          next
        end

        selection = @selection_by_invocation_ref[site.invocation.source_ref]?
        primitive = primitive_for(site)
        found = selection.try(&.result.is_a?(ProjectCallableLookupFound)) || false
        if conflicted?(site) || (!selection.nil? && !primitive.nil?) || (!found && primitive.nil?)
          add_blocker(blockers, blocker_refs, unknown.node)
        end
      end

      @sites.each do |site|
        next unless site.scope.declaration_scope?
        barrier = site.hook_barrier
        matching_unknowns = if barrier
                              @unknowns_by_source_ref[barrier.not_nil!.source_ref]? || [] of ProjectDeclarationUnknown
                            else
                              [] of ProjectDeclarationUnknown
                            end
        unless barrier && site.hook_barrier_reason.try(&.unexpanded_hook?) &&
               matching_unknowns.count { |unknown| unknown.reason == site.hook_barrier_reason } == 1
          add_blocker(blockers, blocker_refs, barrier || site.invocation)
        end
      end

      # Conflicts at body sites are not declaration hooks, so the raw unknown
      # loop above cannot see them. They still invalidate this session's
      # recorded evidence and must prevent reconciliation.
      @conflicted_invocation_refs.each_key do |ref|
        (@sites_by_invocation_ref[ref]? || [] of ProjectDeclarationCallSite).each do |site|
          add_blocker(blockers, blocker_refs, site.invocation)
        end
      end

      if blockers.empty?
        ProjectCallableBatchReconciled.new(
          @index.inventory.coverage_state,
          @selections,
          @primitive_dispositions
        )
      else
        ProjectCallableBatchBlocked.new(@index.inventory.coverage_state, blockers)
      end
    end

    private def any_callable_candidate?(site : ProjectDeclarationCallSite, & : ProjectDeclarationEvent -> Bool) : Bool
      return false unless issued_site?(site)
      query = @candidate_catalog.query(site)
      query.is_a?(ProjectCallableCandidateCatalogProvisional) &&
        query.candidate_templates.any? { |candidate| yield candidate.event }
    rescue ArgumentError | IndexError
      false
    end

    private def issued_site?(site : ProjectDeclarationCallSite) : Bool
      @index.owns_call_site?(site)
    end

    # The native graph's bounded forall path still records its result through
    # this batch session, so finish reconciles the exact declaration hook in
    # the same way as an ordinary Found selection. The unifier only supplies
    # formal applicability; the native consumer remains responsible for
    # checking the substituted body and result.
    private def generic_forall_selection(
      site : ProjectDeclarationCallSite,
      argument_types : Array(ProjectCallableScalarType),
    ) : ProjectCallableLookupResult?
      query = @candidate_catalog.query(site)
      return nil unless query.is_a?(ProjectCallableCandidateCatalogProvisional)

      candidates = query.candidate_templates
      generic_candidates = candidates.select { |candidate| generic_candidate?(candidate.event) }
      return nil if generic_candidates.empty?

      # This slice admits one same-name declaration only. An unsupported
      # overload cannot be hidden by a generic formal match.
      return ProjectCallableLookupUnknown.new(ProjectCallableUnknownReason::UnsupportedCandidate) unless candidates.size == 1 && generic_candidates.size == 1
      return ProjectCallableLookupUnknown.new(ProjectCallableUnknownReason::UnsupportedTypeIdentity) unless primitive_source_profile_clear?

      candidate = generic_candidates.first
      event = candidate.event
      if event.visibility.private? && event.source_ref.unit_key != site.call.source_ref.unit_key
        return ProjectCallableLookupUnknown.new(ProjectCallableUnknownReason::UnsupportedCandidate)
      end
      actual_keys = argument_types.map do |type|
        primitive = case type
                    when ProjectCallableScalarType::Int32
                      ProjectHirPrimitiveType::Int32
                    when ProjectCallableScalarType::Bool
                      ProjectHirPrimitiveType::Bool
                    else
                      return ProjectCallableLookupUnknown.new(ProjectCallableUnknownReason::UnsupportedTypeIdentity)
                    end
        ProjectHirPrimitiveTypeKey.new(primitive)
      end
      applicability = ProjectHirTypeUnifier.match_formals(@index, site, candidate, actual_keys, @index.sources)
      case applicability
      when ProjectHirFormalApplicable
        return ProjectCallableLookupUnknown.new(ProjectCallableUnknownReason::UnsupportedCandidate) unless applicability.call_site.same?(site) && applicability.candidate_declaration_ref == event.source_ref &&
                                                                                                           applicability.type_bindings.all? do |binding|
                                                                                                             binding.parameter.declaration_ref == event.source_ref &&
                                                                                                             binding.argument.class == ProjectHirPrimitiveTypeKey
                                                                                                           end

        signature = event.signature
        return ProjectCallableLookupUnknown.new(ProjectCallableUnknownReason::UnsupportedCandidate) unless signature
        ProjectCallableLookupFound.new(
          event.declaration,
          signature.not_nil!,
          event.lexical_owner_namespace,
          argument_types,
          nil,
          event.source_capture_event_ordinal,
          event.project_source_capture_event_ordinal,
        )
      when ProjectHirFormalNotApplicable
        return ProjectCallableLookupUnknown.new(ProjectCallableUnknownReason::UnsupportedCandidate) unless applicability.call_site.same?(site) && applicability.candidate_declaration_ref == event.source_ref
        ProjectCallableLookupAbsent.new(event.lexical_owner_namespace, event.name, candidates.size.to_i32)
      else
        ProjectCallableLookupUnknown.new(ProjectCallableUnknownReason::UnsupportedCandidate)
      end
    rescue ArgumentError | IndexError
      ProjectCallableLookupUnknown.new(ProjectCallableUnknownReason::UnsupportedCandidate)
    end

    private def primitive_source_profile_clear? : Bool
      nominal = @index.sources.nominal_index
      root = nominal.root_namespace_ref
      return false if nominal.footprints.any? do |footprint|
                        footprint.could_affect?(root.id, "Int32") || footprint.could_affect?(root.id, "Bool")
                      end

      nominal.source_declaration_events.each do |event|
        next unless event.declaration_kind.in?(
                      ProjectDeclarationKind::Class,
                      ProjectDeclarationKind::Struct,
                      ProjectDeclarationKind::Module,
                      ProjectDeclarationKind::Enum,
                    )
        slot = nominal.slot_for_declaration(event.source_ref)
        return false unless slot
        parent = nominal.parent_slot(slot.not_nil!)
        return false unless parent
        return false if nominal.root_namespace?(parent.not_nil!.namespace_ref) && slot.not_nil!.name.in?("Int32", "Bool")
      end
      true
    rescue ArgumentError | IndexError | TypeCastError
      false
    end

    private def invalid_site : ProjectCallableLookupInvalidReference
      ProjectCallableLookupInvalidReference.new(ProjectCallableInvalidReferenceReason::ForeignOrStaleCallHandle)
    end

    private def unknown_selection : ProjectCallableLookupUnknown
      ProjectCallableLookupUnknown.new(ProjectCallableUnknownReason::UnsupportedCallShape)
    end

    private def conflicted?(site : ProjectDeclarationCallSite) : Bool
      @conflicted_invocation_refs.has_key?(site.invocation.source_ref)
    end

    private def mark_conflicted(site : ProjectDeclarationCallSite) : Nil
      unless conflicted?(site)
        @conflicted_invocation_refs[site.invocation.source_ref] = true
      end
    end

    private def primitive_for(site : ProjectDeclarationCallSite) : ProjectCallableBatchPrimitiveDisposition?
      disposition = @primitive_by_invocation_ref[site.invocation.source_ref]?
      disposition if disposition.try(&.call_site.same?(site))
    end

    private def hook_owner_matches?(site : ProjectDeclarationCallSite, unknown : ProjectDeclarationUnknown) : Bool
      site.lexical_owner.try(&.source_ref) == unknown.lexical_owner.try(&.source_ref) &&
        site.lexical_owner_namespace.id == unknown.lexical_owner_namespace.id &&
        site.source_capture_event_ordinal == unknown.source_capture_event_ordinal &&
        site.project_source_capture_event_ordinal == unknown.project_source_capture_event_ordinal
    end

    private def add_blocker(
      blockers : Array(ProjectHirNodeHandle),
      blocker_refs : Hash(ProjectNominalNodeRef, Bool),
      handle : ProjectHirNodeHandle,
    ) : Nil
      return if blocker_refs.has_key?(handle.source_ref)
      blocker_refs[handle.source_ref] = true
      blockers << handle
    end

    private def valid_primitive_site?(
      site : ProjectDeclarationCallSite,
      operand_refs : Array(ProjectHirNodeHandle),
      operand_types : Array(ProjectCallableScalarType),
      result_type : ProjectCallableScalarType,
    ) : Bool
      operator = primitive_operator(site)
      return false unless operator
      return false unless site.invocation_kind.call? && site.block.nil? && site.call_form.try(&.operator?)
      children = site.call_children
      return false unless children.size == 2 && operand_refs.size == 2 && operand_types.size == 2
      return false unless children.each_with_index.all? do |child, index|
                            operand = operand_refs[index]
                            child.source_ref == operand.source_ref && @index.sources.resolve(operand).ref == child.source_ref.node_ref
                          end

      case operator.not_nil!
      when ProjectCallablePrimitiveOperator::Add, ProjectCallablePrimitiveOperator::Multiply
        operand_types == [ProjectCallableScalarType::Int32, ProjectCallableScalarType::Int32] &&
          result_type.int32?
      when ProjectCallablePrimitiveOperator::GreaterThan
        operand_types == [ProjectCallableScalarType::Int32, ProjectCallableScalarType::Int32] &&
          result_type.bool?
      else
        false
      end
    rescue ArgumentError | IndexError
      false
    end

    private def primitive_operator(site : ProjectDeclarationCallSite) : ProjectCallablePrimitiveOperator?
      return nil unless site.call_form.try(&.operator?)
      call = @index.sources.resolve(site.call)
      return nil unless call.kind.call? && call.name
      case call.name.not_nil!
      when "+"
        ProjectCallablePrimitiveOperator::Add
      when "*"
        ProjectCallablePrimitiveOperator::Multiply
      when ">"
        ProjectCallablePrimitiveOperator::GreaterThan
      else
        nil
      end
    rescue ArgumentError | IndexError
      nil
    end

    private def same_primitive?(
      existing : ProjectCallableBatchPrimitiveDisposition,
      site : ProjectDeclarationCallSite,
      operand_refs : Array(ProjectHirNodeHandle),
      operand_types : Array(ProjectCallableScalarType),
      result_type : ProjectCallableScalarType,
    ) : Bool
      existing.call_site.same?(site) &&
        existing.operand_refs.map(&.source_ref) == operand_refs.map(&.source_ref) &&
        existing.operand_types == operand_types &&
        existing.result_type == result_type
    end
  end
end
