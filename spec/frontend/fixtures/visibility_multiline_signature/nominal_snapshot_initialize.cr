class Probe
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
  end
end
