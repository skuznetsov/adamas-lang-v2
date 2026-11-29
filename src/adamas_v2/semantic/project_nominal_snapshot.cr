module AdamasV2
  private class ProjectNominalCapturedPath
    getter absolute : Bool
    @names : Array(String)
    @segment_refs : Array(ProjectNominalNodeRef)

    def initialize(@absolute : Bool, names : Array(String), refs : Array(ProjectNominalNodeRef))
      @names = names.dup
      @segment_refs = refs.dup
    end

    def names : Array(String)
      @names.dup
    end

    def segment_refs : Array(ProjectNominalNodeRef)
      @segment_refs.dup
    end
  end

  private class ProjectNominalUnitOwner
    getter revision : SourceRevision
    getter arena_id : ArenaId
    getter node_count : Int64

    def initialize(@revision : SourceRevision, @arena_id : ArenaId, @node_count : Int64)
    end
  end

  class ProjectNominalIndexSnapshot
    getter identity : ProjectNominalSnapshotIdentity

    @units : Hash(SourceUnitKey, ProjectNominalUnitOwner)
    @slots_by_id : Hash(Int64, ProjectNominalSlotView)
    @slot_by_key : Hash(NominalSlotKey, Int64)
    @slot_by_declaration : Hash(ProjectNominalNodeRef, Int64)
    @paths : Hash(ProjectNominalNodeRef, ProjectNominalCapturedPath)
    @events : Array(ProjectNominalIndexEvent)
    @source_declaration_events : Array(ProjectNominalSourceDeclarationEvent)
    @source_declaration_unknowns : Array(ProjectNominalSourceDeclarationUnknown)
    @source_call_sites : Array(ProjectNominalSourceCallSite)
    @source_declaration_coverage_state : ProjectDeclarationCoverageState
    @footprints : Array(ProjectNominalUncertaintyFootprint)
    @footprints_by_slot : Hash(Int64, Array(ProjectNominalUncertaintyFootprint))

    private def initialize(
      @identity : ProjectNominalSnapshotIdentity,
      units : Hash(SourceUnitKey, ProjectNominalUnitOwner),
      slots_by_id : Hash(Int64, ProjectNominalSlotView),
      slot_by_key : Hash(NominalSlotKey, Int64),
      slot_by_declaration : Hash(ProjectNominalNodeRef, Int64),
      paths : Hash(ProjectNominalNodeRef, ProjectNominalCapturedPath),
      events : Array(ProjectNominalIndexEvent),
      source_declaration_events : Array(ProjectNominalSourceDeclarationEvent),
      source_declaration_unknowns : Array(ProjectNominalSourceDeclarationUnknown),
      source_call_sites : Array(ProjectNominalSourceCallSite),
      footprints : Array(ProjectNominalUncertaintyFootprint),
      footprints_by_slot : Hash(Int64, Array(ProjectNominalUncertaintyFootprint)),
    )
      @units = units.dup
      @slots_by_id = slots_by_id.dup
      @slot_by_key = slot_by_key.dup
      @slot_by_declaration = slot_by_declaration.dup
      @paths = paths.dup
      @events = events.dup
      @source_declaration_events = source_declaration_events.dup
      @source_declaration_unknowns = source_declaration_unknowns.dup
      @source_call_sites = source_call_sites.dup
      @source_declaration_coverage_state = @source_declaration_unknowns.empty? ? ProjectDeclarationCoverageState::Complete : ProjectDeclarationCoverageState::Partial
      @footprints = footprints.dup
      @footprints_by_slot = footprints_by_slot.transform_values(&.dup)
    end

    def self.seal(input : ProjectNominalValidatedInput, replay : ProjectNominalReplayReady) : ProjectNominalIndexSnapshot
      identity = ProjectNominalSnapshotIdentity.new
      units = {} of SourceUnitKey => ProjectNominalUnitOwner
      paths = {} of ProjectNominalNodeRef => ProjectNominalCapturedPath

      input.units_in_replay_order.each do |unit|
        key = unit.captured.key
        revision = unit.captured.revision
        arena_id = unit.inventory.arena_id
        node_count = unit.inventory.node_count
        units[key] = ProjectNominalUnitOwner.new(revision, arena_id, node_count)

        unit.inventory.paths.each do |local_ref, local_path|
          qualified_ref = qualify(unit, local_ref)
          segments = local_path.segment_refs.map { |ref| qualify(unit, ref) }
          paths[qualified_ref] = ProjectNominalCapturedPath.new(local_path.absolute, local_path.names, segments)
        end
      end

      slots_by_id = {} of Int64 => ProjectNominalSlotView
      replay.image.slots.each do |slot|
        generic_header = if header = slot.generic_header
                           header_owner_ref = slot.generic_header_owner_ref
                           raise ArgumentError.new("project generic header lost its declaration owner") unless header_owner_ref
                           owner = replay.owner_by_node[header_owner_ref]?
                           raise ArgumentError.new("project generic header lost its source owner") unless owner
                           unit = unit_for(input, owner.unit_key)
                           ProjectNominalGenericHeader.new(qualify(unit, header.source_ref), header.type_parameter_names)
                         end
        contributions = slot.contributions.map do |contribution|
          owner = replay.owner_by_node[contribution.node_ref]?
          raise ArgumentError.new("project contribution lost its source owner") unless owner
          unit = unit_for(input, owner.unit_key)
          project_ordinal = replay.declaration_ordinals[contribution.node_ref]?
          raise ArgumentError.new("project contribution lost its replay ordinal") unless project_ordinal
          ProjectNominalContribution.new(
            owner,
            qualify(unit, contribution.name_path_ref),
            contribution.span,
            contribution.event_ordinal,
            project_ordinal
          )
        end
        slots_by_id[slot.id] = ProjectNominalSlotView.new(
          slot.id,
          slot.parent_slot_id,
          slot.name,
          slot.kind,
          slot.is_abstract,
          generic_header,
          contributions,
          ProjectNominalNamespaceRef.new(identity, slot.id)
        )
      end

      slot_by_declaration = {} of ProjectNominalNodeRef => Int64
      replay.image.slot_by_declaration.each do |local_ref, slot_id|
        owner = replay.owner_by_node[local_ref]?
        raise ArgumentError.new("registered declaration lost its source owner") unless owner
        unit = unit_for(input, owner.unit_key)
        slot_by_declaration[owner] = slot_id
      end

      source_declaration_events = replay.source_declarations.map do |source_declaration|
        fact = source_declaration.fact
        owner = source_declaration.source_ref
        unit = unit_for(input, owner.unit_key)
        lexical_owner = if local_owner_ref = fact.lexical_owner_ref
                          replay.owner_by_node[local_owner_ref]?
                        end
        if fact.lexical_owner_ref && lexical_owner.nil?
          raise ArgumentError.new("source declaration lost its lexical owner")
        end
        namespace_slot_id = if lexical_owner_ref = lexical_owner
                              slot_by_declaration[lexical_owner_ref]?
                            else
                              NominalRegistrationReplay::ROOT_SLOT_ID
                            end
        raise ArgumentError.new(
          "source declaration owner has no canonical namespace"
        ) unless namespace_slot_id
        namespace_ref = ProjectNominalNamespaceRef.new(identity, namespace_slot_id)
        ProjectNominalSourceDeclarationEvent.new(
          owner,
          lexical_owner,
          namespace_ref,
          source_declaration.source_capture_event_ordinal,
          source_declaration.project_source_capture_event_ordinal,
          source_declaration.full_source_event_ordinal,
          source_declaration.project_full_source_event_ordinal,
          fact.syntax_kind,
          fact.declaration_kind,
          fact.callable_owner_category,
          fact.receiver_category,
          fact.name,
          fact.span,
          fact.name_span,
          fact.visibility,
          fact.name_path_ref.try { |ref| qualify(unit, ref) },
          fact.signature_ref.try { |ref| qualify(unit, ref) },
          fact.receiver_ref.try { |ref| qualify(unit, ref) },
          fact.generic_parameter_list_ref.try { |ref| qualify(unit, ref) },
          fact.callable_forall_list_ref.try { |ref| qualify(unit, ref) }
        )
      end

      source_declaration_unknowns = replay.source_unknowns.map do |unknown|
        namespace_slot_id = if lexical_owner = unknown.lexical_owner_ref
                              slot_by_declaration[lexical_owner]?
                            else
                              NominalRegistrationReplay::ROOT_SLOT_ID
                            end
        raise ArgumentError.new("source Unknown owner has no canonical namespace") unless namespace_slot_id
        namespace_ref = ProjectNominalNamespaceRef.new(identity, namespace_slot_id)
        ProjectNominalSourceDeclarationUnknown.new(
          unknown.source_ref,
          unknown.lexical_owner_ref,
          namespace_ref,
          unknown.source_capture_event_ordinal,
          unknown.project_source_capture_event_ordinal,
          unknown.reason
        )
      end

      source_call_sites = replay.source_call_sites.map do |source_call_site|
        fact = source_call_site.fact
        invocation = source_call_site.invocation_ref
        lexical_owner = source_call_site.lexical_owner_ref
        namespace_slot_id = if lexical_owner_ref = lexical_owner
                              slot_by_declaration[lexical_owner_ref]?
                            else
                              NominalRegistrationReplay::ROOT_SLOT_ID
                            end
        raise ArgumentError.new("call site owner has no canonical namespace") unless namespace_slot_id
        namespace_ref = ProjectNominalNamespaceRef.new(identity, namespace_slot_id)
        unit = unit_for(input, invocation.unit_key)
        hook_barrier_ref = fact.hook_barrier_ref.try do |ref|
          qualify(unit, ref)
        end
        ProjectNominalSourceCallSite.new(
          invocation,
          source_call_site.call_ref,
          source_call_site.block_ref,
          source_call_site.call_child_refs,
          lexical_owner,
          namespace_ref,
          source_call_site.enclosing_callable_ref,
          source_call_site.enclosing_callable_category,
          fact.invocation_kind,
          fact.call_form,
          fact.name,
          fact.scope,
          fact.span,
          fact.call_span,
          fact.name_span,
          source_call_site.source_capture_event_ordinal,
          source_call_site.project_source_capture_event_ordinal,
          hook_barrier_ref,
          fact.hook_barrier_reason
        )
      end

      events = replay.image.events.map do |event|
        fact = event.fact
        owner = replay.owner_by_node[fact.node_ref]?
        raise ArgumentError.new("registration event lost its source owner") unless owner
        unit = unit_for(input, owner.unit_key)
        project_ordinal = replay.declaration_ordinals[fact.node_ref]?
        raise ArgumentError.new("registration event lost its replay ordinal") unless project_ordinal
        source_ordinal = replay.source_event_ordinals[fact.node_ref]?
        raise ArgumentError.new("registration event lost its source ordinal") unless source_ordinal
        segment_refs = fact.path.segment_refs.map { |ref| qualify(unit, ref) }
        ProjectNominalIndexEvent.new(
          owner,
          source_ordinal,
          project_ordinal,
          event.state,
          event.slot_id,
          segment_refs
        )
      end

      footprints = replay.image.footprints.map { |footprint| project_footprint(input, replay, footprint) }
      footprints_by_slot = {} of Int64 => Array(ProjectNominalUncertaintyFootprint)
      replay.image.events.each do |event|
        next unless slot_id = event.slot_id
        owned_footprints = footprints_by_slot[slot_id]? || [] of ProjectNominalUncertaintyFootprint
        event.footprints.each do |footprint|
          owned_footprints << project_footprint(input, replay, footprint)
        end
        footprints_by_slot[slot_id] = owned_footprints
      end

      new(
        identity,
        units,
        slots_by_id,
        replay.image.slot_by_key,
        slot_by_declaration,
        paths,
        events,
        source_declaration_events,
        source_declaration_unknowns,
        source_call_sites,
        footprints,
        footprints_by_slot
      )
    end

    def root_namespace_ref : ProjectNominalNamespaceRef
      @slots_by_id[NominalRegistrationReplay::ROOT_SLOT_ID].namespace_ref
    end

    def events : Array(ProjectNominalIndexEvent)
      @events.dup
    end

    def source_declaration_events : Array(ProjectNominalSourceDeclarationEvent)
      @source_declaration_events.dup
    end

    def source_declaration_unknowns : Array(ProjectNominalSourceDeclarationUnknown)
      @source_declaration_unknowns.dup
    end

    def source_call_sites : Array(ProjectNominalSourceCallSite)
      @source_call_sites.dup
    end

    def source_declaration_coverage_state : ProjectDeclarationCoverageState
      @source_declaration_coverage_state
    end

    def event_count : Int32
      @events.size
    end

    def footprints : Array(ProjectNominalUncertaintyFootprint)
      @footprints.dup
    end

    def slot_for_declaration(ref : ProjectNominalNodeRef) : ProjectNominalSlotView?
      unit = validate_ref_owner(ref)
      return nil unless unit
      slot_id = @slot_by_declaration[ref]?
      slot_id.try { |id| @slots_by_id[id]? }
    end

    def slot_for_namespace(ref : ProjectNominalNamespaceRef) : ProjectNominalSlotView?
      return nil unless ref.owned_by?(@identity)
      @slots_by_id[ref.id]?
    end

    # Returns the canonical direct child of the root namespace with this name.
    # Unlike nominal path queries, this accessor does not interpret uncertainty
    # footprints; callers must account for them before using the slot as proof.
    def root_slot_named(name : String) : ProjectNominalSlotView?
      slot_id = @slot_by_key[NominalSlotKey.new(NominalRegistrationReplay::ROOT_SLOT_ID, name)]?
      slot_id.try { |id| @slots_by_id[id]? }
    end

    # Returns the exact canonical parent of a slot from this snapshot. The
    # supplied slot must itself be an unmodified view issued by this snapshot.
    def parent_slot(slot : ProjectNominalSlotView) : ProjectNominalSlotView?
      return nil unless slot.class == ProjectNominalSlotView
      canonical = slot_for_namespace(slot.namespace_ref)
      return nil unless canonical.try(&.same?(slot))
      parent_id = canonical.not_nil!.parent_slot_id
      parent_id.try { |id| @slots_by_id[id]? }
    end

    def root_namespace?(ref : ProjectNominalNamespaceRef) : Bool
      ref.owned_by?(@identity) && ref.id == NominalRegistrationReplay::ROOT_SLOT_ID
    end

    private def validate_ref_owner(ref : ProjectNominalNodeRef) : ProjectNominalUnitOwner?
      return nil unless ref.source_revision.class == SourceRevision
      return nil unless ref.arena_id.class == ArenaId && ref.node_ref.class == NodeRef
      return nil unless ref.unit_key == ref.source_revision.unit
      ref.arena_id.validate_for!(ref.source_revision)
      unit = @units[ref.unit_key]?
      return nil unless unit
      return nil unless unit.revision.id == ref.source_revision.id && unit.arena_id == ref.arena_id
      ref.node_ref.validate_for!(unit.arena_id, unit.node_count)
      unit
    rescue ArgumentError | IndexError
      nil
    end

    private def self.qualify(unit : ProjectNominalValidatedUnit, ref : NodeRef) : ProjectNominalNodeRef
      ref.validate_for!(unit.inventory.arena_id, unit.inventory.node_count)
      ProjectNominalNodeRef.new(unit.captured.key, unit.captured.revision, unit.inventory.arena_id, ref)
    end

    private def self.unit_for(input : ProjectNominalValidatedInput, key : SourceUnitKey) : ProjectNominalValidatedUnit
      input.units_in_replay_order.find { |unit| unit.captured.key == key } || raise ArgumentError.new("project owner unit disappeared")
    end

    private def self.project_footprint(
      input : ProjectNominalValidatedInput,
      replay : ProjectNominalReplayReady,
      footprint : NominalUncertaintyFootprint,
    ) : ProjectNominalUncertaintyFootprint
      source_ref = if local_ref = footprint.source_node_ref
                     owner = replay.owner_by_node[local_ref]?
                     raise ArgumentError.new("uncertainty footprint lost its source owner") unless owner
                     unit = unit_for(input, owner.unit_key)
                     qualify(unit, local_ref)
                   end
      ProjectNominalUncertaintyFootprint.new(
        footprint.parent_slot_id,
        footprint.candidate_names,
        footprint.reason,
        source_ref,
        footprint.all_names
      )
    end
  end
end
