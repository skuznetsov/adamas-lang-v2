module AdamasV2
  class NominalIndexSnapshot
    getter snapshot_id : NominalSnapshotIdentity
    getter source_revision : SourceRevision
    getter arena_id : ArenaId

    @node_count : Int64
    @slots_by_id : Hash(Int64, NominalSlotView)
    @slot_by_key : Hash(NominalSlotKey, Int64)
    @slot_by_declaration : Hash(NodeRef, Int64)
    @paths : Hash(NodeRef, NominalCapturedPath)
    @events : Array(NominalIndexEvent)
    @footprints : Array(NominalUncertaintyFootprint)
    @require_refs : Array(NodeRef)

    private def initialize(
      @snapshot_id : NominalSnapshotIdentity,
      @source_revision : SourceRevision,
      @arena_id : ArenaId,
      @node_count : Int64,
      slots_by_id : Hash(Int64, NominalSlotView),
      slot_by_key : Hash(NominalSlotKey, Int64),
      slot_by_declaration : Hash(NodeRef, Int64),
      paths : Hash(NodeRef, NominalCapturedPath),
      events : Array(NominalIndexEvent),
      footprints : Array(NominalUncertaintyFootprint),
      require_refs : Array(NodeRef),
    )
      @slots_by_id = slots_by_id.dup
      @slot_by_key = slot_by_key.dup
      @slot_by_declaration = slot_by_declaration.dup
      @paths = paths.dup
      @events = events.dup
      @footprints = footprints.dup
      @require_refs = require_refs.dup
    end

    def self.seal(inventory : NominalCapturedInventory, image : NominalRegistrationImage) : NominalIndexSnapshot
      identity = NominalSnapshotIdentity.new
      slots = {} of Int64 => NominalSlotView
      image.slots.each { |slot| slots[slot.id] = slot.view(identity) }
      events = image.events.map do |event|
        NominalIndexEvent.new(
          event.fact.node_ref,
          event.fact.event_ordinal,
          event.state,
          event.slot_id,
          event.fact.path.segment_refs,
          event.footprints
        )
      end
      new(
        identity,
        inventory.revision,
        inventory.arena_id,
        inventory.node_count,
        slots,
        image.slot_by_key,
        image.slot_by_declaration,
        inventory.paths,
        events,
        image.footprints,
        inventory.require_refs
      )
    end

    def captured_nominal_inventory_complete? : Bool
      true
    end

    def root_namespace_ref : NominalNamespaceRef
      @slots_by_id[0_i64].namespace_ref
    end

    def events : Array(NominalIndexEvent)
      @events.dup
    end

    def event_count : Int32
      @events.size
    end

    def require_refs : Array(NodeRef)
      @require_refs.dup
    end

    def footprints : Array(NominalUncertaintyFootprint)
      @footprints.dup
    end

    def slot_for_declaration(ref : NodeRef) : NominalSlotView?
      ref.validate_for!(@arena_id, @node_count)
      slot_id = @slot_by_declaration[ref]?
      slot_id.try { |id| @slots_by_id[id] }
    end

    def slot_for_namespace(ref : NominalNamespaceRef) : NominalSlotView?
      return nil unless ref.owned_by?(@snapshot_id)
      @slots_by_id[ref.id]?
    end
  end
end
