module AdamasV2
  private class NominalMutableSlot
    getter id : Int64
    getter parent_slot_id : Int64?
    getter name : String
    getter kind : NominalKind
    getter is_abstract : Bool
    getter first_source_ref : NodeRef?
    getter generic_header_owner_ref : NodeRef?

    @generic_header : NominalGenericHeader?
    @contributions : Array(NominalContribution)

    def initialize(
      @id : Int64,
      @parent_slot_id : Int64?,
      @name : String,
      @kind : NominalKind,
      @is_abstract : Bool,
      @generic_header : NominalGenericHeader?,
      @generic_header_owner_ref : NodeRef?,
      @first_source_ref : NodeRef?,
    )
      @contributions = [] of NominalContribution
    end

    def generic_header : NominalGenericHeader?
      @generic_header
    end

    def contributions : Array(NominalContribution)
      @contributions.dup
    end

    def has_contributions? : Bool
      !@contributions.empty?
    end

    def record_contribution(contribution : NominalContribution, fact : NominalDeclarationFact) : Nil
      @first_source_ref ||= fact.node_ref
      if !@generic_header && (header = fact.generic_header)
        @generic_header = header
        @generic_header_owner_ref = fact.node_ref
      end
      @contributions << contribution
    end

    def view(identity : NominalSnapshotIdentity) : NominalSlotView
      NominalSlotView.new(
        @id,
        @parent_slot_id,
        @name,
        @kind,
        @generic_header,
        @contributions,
        NominalNamespaceRef.new(identity, @id),
      )
    end
  end

  private class NominalOwnerState
    getter slot_id : Int64?
    getter footprints : Array(NominalUncertaintyFootprint)

    def initialize(@slot_id : Int64?, footprints : Array(NominalUncertaintyFootprint))
      @footprints = footprints.dup
    end
  end

  private class NominalRegistrationEventImage
    getter fact : NominalDeclarationFact
    getter state : NominalEventState
    getter slot_id : Int64?
    getter footprints : Array(NominalUncertaintyFootprint)

    def initialize(@fact : NominalDeclarationFact, @state : NominalEventState, @slot_id : Int64?, footprints : Array(NominalUncertaintyFootprint))
      @footprints = footprints.dup
    end
  end

  private class NominalRegistrationImage
    getter slots : Array(NominalMutableSlot)
    getter events : Array(NominalRegistrationEventImage)
    getter slot_by_key : Hash(NominalSlotKey, Int64)
    getter slot_by_declaration : Hash(NodeRef, Int64)
    getter footprints : Array(NominalUncertaintyFootprint)

    def initialize(
      slots : Array(NominalMutableSlot),
      events : Array(NominalRegistrationEventImage),
      slot_by_key : Hash(NominalSlotKey, Int64),
      slot_by_declaration : Hash(NodeRef, Int64),
      footprints : Array(NominalUncertaintyFootprint),
    )
      @slots = slots.dup
      @events = events.dup
      @slot_by_key = slot_by_key.dup
      @slot_by_declaration = slot_by_declaration.dup
      @footprints = footprints.dup
    end
  end

  private class NominalReplayResult
    getter image : NominalRegistrationImage?
    getter diagnostics : Array(NominalRegistrationDiagnostic)

    def initialize(@image : NominalRegistrationImage?, diagnostics : Array(NominalRegistrationDiagnostic))
      @diagnostics = diagnostics.dup
    end
  end

  private class NominalRegistrationCompatibility
    def self.check(existing : NominalMutableSlot, incoming : NominalDeclarationFact) : NominalRegistrationError?
      return NominalRegistrationError::KindConflict unless existing.kind == incoming.kind
      if incoming_header = incoming.generic_header
        if existing_header = existing.generic_header
          return NominalRegistrationError::GenericHeaderConflict unless existing_header.type_parameter_names == incoming_header.type_parameter_names
        end
      end
      nil
    end

    def self.header_baseline_unknown?(existing : NominalMutableSlot, incoming : NominalDeclarationFact) : Bool
      incoming.generic_header != nil && existing.generic_header == nil && existing.has_contributions?
    end
  end

  private class NominalRegistrationReplay
    ROOT_SLOT_ID = 0_i64

    def self.replay(inventory : NominalCapturedInventory) : NominalReplayResult
      replay = new
      inventory.declarations.each do |fact|
        replay.feed(fact, inventory.revision, inventory.arena_id, !inventory.require_refs.empty?)
        return replay.finish unless replay.diagnostics.empty?
      end
      replay.finish
    end

    # A prefix lookup must see slots and uncertainty from the same scope.
    private class RegistrationScope
      getter slots = {} of NominalSlotKey => Int64
      getter footprints = [] of NominalUncertaintyFootprint
    end

    @module_scopes : Hash(SourceUnitKey, RegistrationScope)?

    def initialize(*, file_scoped : Bool = false)
      @scope = RegistrationScope.new
      @module_scopes = {} of SourceUnitKey => RegistrationScope if file_scoped
      @slots = [] of NominalMutableSlot
      @slot_by_id = {} of Int64 => NominalMutableSlot
      @kind_by_id = {} of Int64 => NominalKind
      @slot_by_declaration = {} of NodeRef => Int64
      @owner_states = {} of NodeRef => NominalOwnerState
      @events = [] of NominalRegistrationEventImage
      @diagnostics = [] of NominalRegistrationDiagnostic
      @next_slot_id = 1_i64

      root = NominalMutableSlot.new(ROOT_SLOT_ID, nil, "::", NominalKind::Root, false, nil, nil, nil)
      @slots << root
      @slot_by_id[ROOT_SLOT_ID] = root
      @kind_by_id[ROOT_SLOT_ID] = NominalKind::Root
    end

    def diagnostics : Array(NominalRegistrationDiagnostic)
      @diagnostics.dup
    end

    def feed(
      fact : NominalDeclarationFact,
      revision : SourceRevision,
      arena_id : ArenaId,
      has_required_unit : Bool,
    ) : Nil
      # Adamas imports expose names to the module resolver. They never
      # reopen a declaration in another file, even across interleaved imports.
      if scopes = @module_scopes
        @scope = scopes[revision.unit] ||= RegistrationScope.new
      end
      process(fact, revision, arena_id, has_required_unit)
    end

    def finish : NominalReplayResult
      return NominalReplayResult.new(nil, @diagnostics) unless @diagnostics.empty?
      keys, footprints = @module_scopes ? project_module_names : {@scope.slots, @scope.footprints}
      image = NominalRegistrationImage.new(@slots, @events, keys, @slot_by_declaration, footprints)
      NominalReplayResult.new(image, [] of NominalRegistrationDiagnostic)
    end

    # Owner-qualified queries retain every slot. A project-wide lookup
    # without an import scope cannot choose between same-spelled roots.
    private def project_module_names
      keys = {} of NominalSlotKey => Int64
      ambiguous = Set(NominalSlotKey).new
      # Recombine only after registration, in original project event order.
      footprints = @events.flat_map(&.footprints).uniq
      @slots.each do |slot|
        next unless parent = slot.parent_slot_id
        key = NominalSlotKey.new(parent, slot.name)
        next if ambiguous.includes?(key)
        if keys.delete(key)
          ambiguous << key
          footprints << NominalUncertaintyFootprint.new(parent, [slot.name],
            NominalUnknownReason::UnresolvedRegistration, slot.first_source_ref.not_nil!)
        else
          keys[key] = slot.id
        end
      end
      {keys, footprints}
    end

    def generic_header_owner_ref(first_source_ref : NodeRef) : NodeRef?
      slot_id = @slot_by_declaration[first_source_ref]?
      slot_id.try { |id| @slot_by_id[id].generic_header_owner_ref }
    end

    private def process(
      fact : NominalDeclarationFact,
      revision : SourceRevision,
      arena_id : ArenaId,
      has_required_unit : Bool,
    ) : Nil
      owner_state = if owner_ref = fact.lexical_owner_ref
                      @owner_states[owner_ref]?
                    else
                      NominalOwnerState.new(ROOT_SLOT_ID, [] of NominalUncertaintyFootprint)
                    end

      unless owner_state
        footprint = unresolved_footprint(fact, NominalUnknownReason::UnresolvedRegistration)
        add_unresolved(fact, footprint)
        return
      end

      owner_slot = owner_state.slot_id
      owner_kind = owner_slot.try { |slot_id| @slot_by_id[slot_id]?.try(&.kind) }
      view = NominalRegistrationReadView.new(
        @scope.slots,
        @kind_by_id,
        @scope.footprints,
        has_required_unit
      )
      resolution = NominalDeclarationPrefixResolver.resolve(fact, owner_slot, owner_kind, owner_state.footprints, view)
      case resolution
      when NominalPrefixUnresolved
        add_unresolved(fact, resolution.footprint)
      when NominalPrefixResolved
        register_resolved(fact, resolution, revision, arena_id)
      end
    end

    private def register_resolved(
      fact : NominalDeclarationFact,
      resolution : NominalPrefixResolved,
      revision : SourceRevision,
      arena_id : ArenaId,
    ) : Nil
      parent_slot_id = resolution.parent_slot_id
      terminal = fact.path.names.last
      key = NominalSlotKey.new(parent_slot_id, terminal)
      slot = if existing_id = @scope.slots[key]?
               @slot_by_id[existing_id]
             else
               header_owner_ref = fact.generic_header ? fact.node_ref : nil
               created = NominalMutableSlot.new(@next_slot_id, parent_slot_id, terminal, fact.kind, fact.is_abstract, fact.generic_header, header_owner_ref, fact.node_ref)
               @slots << created
               @slot_by_id[@next_slot_id] = created
               @kind_by_id[@next_slot_id] = created.kind
               @scope.slots[key] = @next_slot_id
               @next_slot_id += 1_i64
               created
             end

      if error = NominalRegistrationCompatibility.check(slot, fact)
        # Keep the legacy diagnostic owner stable. Project replay can consult
        # generic_header_owner_ref when it needs cross-unit source ownership.
        first_ref = slot.first_source_ref || fact.node_ref
        @diagnostics << NominalRegistrationDiagnostic.new(
          error,
          key,
          compatibility_message(error, slot, fact),
          first_ref,
          fact.node_ref
        )
        return
      end

      header_baseline_unknown = NominalRegistrationCompatibility.header_baseline_unknown?(slot, fact)
      contribution = NominalContribution.new(
        revision,
        arena_id,
        fact.node_ref,
        fact.name_path_ref,
        fact.declaration_span,
        fact.event_ordinal
      )
      slot.record_contribution(contribution, fact)
      @slot_by_declaration[fact.node_ref] = slot.id

      event_footprints = resolution.compatibility_footprints.dup
      if header_baseline_unknown
        event_footprints << NominalUncertaintyFootprint.new(
          slot.parent_slot_id,
          [terminal],
          NominalUnknownReason::GenericHeaderCompatibilityNotClosed,
          fact.node_ref
        )
      end
      event_footprints.concat(unmodeled_compatibility_footprints(fact, slot))
      event_footprints.each { |footprint| add_footprint(footprint) }
      state = event_footprints.empty? ? NominalEventState::Registered : NominalEventState::CompatibilityUnknown
      @events << NominalRegistrationEventImage.new(fact, state, slot.id, event_footprints)
      @owner_states[fact.node_ref] = NominalOwnerState.new(slot.id, event_footprints)
    end

    private def unmodeled_compatibility_footprints(fact : NominalDeclarationFact, slot : NominalMutableSlot) : Array(NominalUncertaintyFootprint)
      result = [] of NominalUncertaintyFootprint
      terminal = fact.path.names.last
      if fact.visibility
        result << NominalUncertaintyFootprint.new(slot.parent_slot_id, [terminal], NominalUnknownReason::VisibilitySemanticsNotModeled, fact.node_ref)
      end
      if fact.has_explicit_superclass
        result << NominalUncertaintyFootprint.new(slot.parent_slot_id, [terminal], NominalUnknownReason::ImplicitSemanticParentLookup, fact.node_ref)
      end
      if fact.has_explicit_enum_base
        result << NominalUncertaintyFootprint.new(slot.parent_slot_id, [terminal], NominalUnknownReason::EnumBaseCompatibilityNotModeled, fact.node_ref)
      end
      if slot.first_source_ref && slot.kind.class? && slot.is_abstract != fact.is_abstract
        result << NominalUncertaintyFootprint.new(slot.parent_slot_id, [terminal], NominalUnknownReason::ClassShapeCompatibilityNotModeled, fact.node_ref)
      end
      result
    end

    private def unresolved_footprint(fact : NominalDeclarationFact, reason : NominalUnknownReason) : NominalUncertaintyFootprint
      NominalUncertaintyFootprint.new(nil, fact.path.names, reason, fact.node_ref)
    end

    private def add_unresolved(fact : NominalDeclarationFact, footprint : NominalUncertaintyFootprint) : Nil
      add_footprint(footprint)
      @events << NominalRegistrationEventImage.new(fact, NominalEventState::UnresolvedParent, nil, [footprint])
      @owner_states[fact.node_ref] = NominalOwnerState.new(nil, [footprint])
    end

    private def add_footprint(footprint : NominalUncertaintyFootprint) : Nil
      @scope.footprints << footprint unless @scope.footprints.includes?(footprint)
    end

    private def compatibility_message(error : NominalRegistrationError, slot : NominalMutableSlot, fact : NominalDeclarationFact) : String
      case error
      when .kind_conflict?
        "#{fact.kind} declaration conflicts with existing #{slot.kind} slot #{fact.path.names.last}"
      when .generic_header_conflict?
        "generic header conflicts with existing slot #{fact.path.names.last}"
      else
        "nominal registration conflict"
      end
    end
  end
end
