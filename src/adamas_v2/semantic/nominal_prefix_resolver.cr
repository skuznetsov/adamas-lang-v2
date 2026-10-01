module AdamasV2
  private class NominalRegistrationReadView
    @slot_by_key : Hash(NominalSlotKey, Int64)
    @kind_by_id : Hash(Int64, NominalKind)
    @footprints : Array(NominalUncertaintyFootprint)
    @has_required_unit : Bool

    def initialize(
      @slot_by_key : Hash(NominalSlotKey, Int64),
      @kind_by_id : Hash(Int64, NominalKind),
      @footprints : Array(NominalUncertaintyFootprint),
      @has_required_unit : Bool,
    )
    end

    def slot_id(parent_slot_id : Int64, name : String) : Int64?
      @slot_by_key[NominalSlotKey.new(parent_slot_id, name)]?
    end

    def kind(slot_id : Int64) : NominalKind?
      @kind_by_id[slot_id]?
    end

    def affecting(parent_slot_id : Int64, name : String) : Array(NominalUncertaintyFootprint)
      @footprints.select(&.could_affect?(parent_slot_id, name))
    end

    def has_required_unit? : Bool
      @has_required_unit
    end
  end

  private abstract class NominalPrefixResolution
  end

  private class NominalPrefixResolved < NominalPrefixResolution
    getter parent_slot_id : Int64
    getter compatibility_footprints : Array(NominalUncertaintyFootprint)

    def initialize(@parent_slot_id : Int64, compatibility : Array(NominalUncertaintyFootprint))
      @compatibility_footprints = compatibility.dup
    end
  end

  private class NominalPrefixUnresolved < NominalPrefixResolution
    getter reason : NominalUnknownReason
    getter footprint : NominalUncertaintyFootprint

    def initialize(@reason : NominalUnknownReason, @footprint : NominalUncertaintyFootprint)
    end
  end

  private class NominalDeclarationPrefixResolver
    ROOT_SLOT_ID = 0_i64

    def self.resolve(
      fact : NominalDeclarationFact,
      owner_slot_id : Int64?,
      owner_kind : NominalKind?,
      owner_footprints : Array(NominalUncertaintyFootprint),
      view : NominalRegistrationReadView,
    ) : NominalPrefixResolution
      if !owner_footprints.empty? || (!fact.path.absolute && owner_slot_id.nil?)
        inherited_names = owner_footprints.flat_map(&.candidate_names)
        return unresolved(fact, NominalUnknownReason::UnresolvedRegistration, inherited_names)
      end

      if fact.visibility
        return unresolved(fact, NominalUnknownReason::VisibilitySemanticsNotModeled)
      end

      base_slot = fact.path.absolute ? ROOT_SLOT_ID : owner_slot_id || ROOT_SLOT_ID
      if !fact.path.absolute && fact.path.names.size > 1 && owner_kind
        if owner_kind.class? || owner_kind.struct?
          return unresolved(fact, NominalUnknownReason::ImplicitSemanticParentLookup)
        elsif owner_kind.enum?
          return unresolved(fact, NominalUnknownReason::EnumBaseCompatibilityNotModeled)
        end
      end

      return NominalPrefixResolved.new(base_slot, final_footprint(view, base_slot, fact)) if fact.path.names.size == 1

      current_parent_id = base_slot
      names = fact.path.names

      (0...names.size - 1).each do |index|
        name = names[index]
        affecting = view.affecting(current_parent_id, name)
        return unresolved(fact, NominalUnknownReason::UnresolvedRegistration) unless affecting.empty?

        if prefix_slot_id = view.slot_id(current_parent_id, name)
          prefix_kind = view.kind(prefix_slot_id)
          unless prefix_kind.try(&.module?)
            return unresolved(fact, NominalUnknownReason::ImplicitSemanticParentLookup)
          end
          current_parent_id = prefix_slot_id
          next
        end

        # A captured-unit miss does not prove that the compiler's namespace
        # lookup misses: builtins, prelude, or another source unit may supply
        # this prefix. Preserve the whole ordered declaration event and do not
        # synthesize a parent without an explicit closure proof.
        reason = view.has_required_unit? ? NominalUnknownReason::RequiredUnitNotCaptured : NominalUnknownReason::PrefixMayResolveOutsideCapturedUnit
        return unresolved(fact, reason)
      end

      NominalPrefixResolved.new(current_parent_id, final_footprint(view, current_parent_id, fact))
    end

    private def self.final_footprint(view : NominalRegistrationReadView, parent_id : Int64, fact : NominalDeclarationFact) : Array(NominalUncertaintyFootprint)
      terminal = fact.path.names.last
      view.affecting(parent_id, terminal)
    end

    private def self.unresolved(
      fact : NominalDeclarationFact,
      reason : NominalUnknownReason,
      inherited_names : Array(String) = [] of String,
    ) : NominalPrefixUnresolved
      names = inherited_names + fact.path.names
      footprint = NominalUncertaintyFootprint.new(nil, names, reason, fact.node_ref)
      NominalPrefixUnresolved.new(reason, footprint)
    end
  end
end
