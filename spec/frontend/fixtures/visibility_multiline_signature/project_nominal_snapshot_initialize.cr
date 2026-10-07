class Probe
private def initialize(
      @identity : ProjectNominalSnapshotIdentity,
      units : Hash(SourceUnitKey, ProjectNominalUnitOwner),
      slots_by_id : Hash(Int64, ProjectNominalSlotView),
      slot_by_key : Hash(NominalSlotKey, Int64),
      slot_by_declaration : Hash(ProjectNominalNodeRef, Int64),
      paths : Hash(ProjectNominalNodeRef, ProjectNominalCapturedPath),
      events : Array(ProjectNominalIndexEvent),
      footprints : Array(ProjectNominalUncertaintyFootprint),
      footprints_by_slot : Hash(Int64, Array(ProjectNominalUncertaintyFootprint)),
    )
  end
end
