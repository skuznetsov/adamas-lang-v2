module AdamasV2
  private class NominalExactDirectQuery
    def initialize(
      @snapshot_id : NominalSnapshotIdentity,
      @arena_id : ArenaId,
      @node_count : Int64,
      @slots_by_id : Hash(Int64, NominalSlotView),
      @slot_by_key : Hash(NominalSlotKey, Int64),
      @paths : Hash(NodeRef, NominalCapturedPath),
      @footprints : Array(NominalUncertaintyFootprint),
      @events : Array(NominalIndexEvent),
      @require_refs : Array(NodeRef),
    )
    end

    def query(path_ref : NodeRef, namespace_ref : NominalNamespaceRef, mode : NominalLookupMode) : NominalPathQueryResult
      unless path_ref.owner == @arena_id
        return path_error(NominalPathErrorCode::ForeignPathReference, "path reference belongs to another syntax arena")
      end
      if path_ref.index < 0 || path_ref.index >= @node_count
        return path_error(NominalPathErrorCode::MissingPathReference, "path reference index is not present in this captured tree")
      end
      path = @paths[path_ref]?
      return path_error(NominalPathErrorCode::MissingPathReference, "reference does not identify a captured path node") unless path

      unless namespace_ref.owned_by?(@snapshot_id)
        return path_error(NominalPathErrorCode::ForeignNamespaceHandle, "namespace handle belongs to another snapshot")
      end
      unless @slots_by_id.has_key?(namespace_ref.id)
        return path_error(NominalPathErrorCode::InvalidNamespaceHandle, "namespace handle does not identify a slot in this snapshot")
      end

      case mode
      when .type_context?
        return type_context_unknown(path, namespace_ref)
      when .declaration_prefix_registration?
        return NominalPathUnknown.new(@snapshot_id, [NominalUnknownReason::DeclarationPrefixRegistrationIsInternal])
      when .exact_direct_namespace?
        exact(path, namespace_ref)
      else
        path_error(NominalPathErrorCode::UnsupportedLookupMode, "lookup mode is not supported")
      end
    end

    def namespace_closure(namespace_ref : NominalNamespaceRef) : NominalScopeClosure
      unless namespace_ref.owned_by?(@snapshot_id) && @slots_by_id.has_key?(namespace_ref.id)
        raise ArgumentError.new("namespace handle does not belong to this snapshot")
      end
      relevant = @footprints.select do |footprint|
        footprint.parent_slot_id.nil? || footprint.parent_slot_id == namespace_ref.id
      end
      if relevant.empty?
        NominalScopeClosed.new(namespace_ref)
      else
        NominalScopeOpen.new(namespace_ref, relevant)
      end
    end

    private def exact(path : NominalCapturedPath, namespace_ref : NominalNamespaceRef) : NominalPathQueryResult
      names = path.names
      return path_error(NominalPathErrorCode::MissingPathReference, "captured path has no name segments") if names.empty?

      start_id = path.absolute ? 0_i64 : namespace_ref.id
      result_namespace = path.absolute ? NominalNamespaceRef.new(@snapshot_id, 0_i64) : namespace_ref
      current_id = start_id
      names.each_with_index do |name, ordinal|
        affecting = @footprints.select(&.could_affect?(current_id, name))
        slot_id = @slot_by_key[NominalSlotKey.new(current_id, name)]?
        if !affecting.empty?
          observed = [] of NominalSlotView
          if id = slot_id
            observed << @slots_by_id[id]
          end
          return unknown_for(affecting, observed)
        end

        unless slot_id
          return NominalPathAbsentWithinCapturedUnit.new(result_namespace, names, @snapshot_id)
        end

        if ordinal == names.size - 1
          return NominalPathFound.new(@slots_by_id[slot_id], @snapshot_id)
        end
        current_id = slot_id
      end

      NominalPathAbsentWithinCapturedUnit.new(result_namespace, names, @snapshot_id)
    end

    private def type_context_unknown(path : NominalCapturedPath, namespace_ref : NominalNamespaceRef) : NominalPathUnknown
      reasons = [NominalUnknownReason::OrdinaryTypeLookupNotImplemented]
      refs = [] of NodeRef

      # A type-context query can search beyond the current direct namespace.
      # Preserve captured closure facts that share a queried path component,
      # plus facts attached to the queried class/module namespace itself.
      relevant_footprints = [] of NominalUncertaintyFootprint
      @footprints.each do |footprint|
        name_overlap = footprint.all_names || footprint.candidate_names.any? { |name| path.names.includes?(name) }
        next unless name_overlap
        relevant_footprints << footprint
      end
      @events.each do |event|
        next unless event.slot_id == namespace_ref.id
        relevant_footprints.concat(event.footprints)
      end

      relevant_footprints.uniq.each do |footprint|
        reasons << footprint.reason unless reasons.includes?(footprint.reason)
        if ref = footprint.source_node_ref
          refs << ref unless refs.includes?(ref)
        end
      end

      unless @require_refs.empty?
        reasons << NominalUnknownReason::RequiredUnitNotCaptured
        @require_refs.each { |ref| refs << ref unless refs.includes?(ref) }
      end

      NominalPathUnknown.new(@snapshot_id, reasons, [] of NominalSlotView, refs)
    end

    private def unknown_for(footprints : Array(NominalUncertaintyFootprint), observed : Array(NominalSlotView)) : NominalPathUnknown
      reasons = footprints.map(&.reason).uniq
      refs = footprints.compact_map(&.source_node_ref).uniq
      NominalPathUnknown.new(@snapshot_id, reasons, observed, refs)
    end

    private def path_error(code : NominalPathErrorCode, message : String) : NominalPathError
      NominalPathError.new(@snapshot_id, code, message)
    end
  end

  # This adapter contains no snapshot state changes; all lookup rules live in
  # NominalExactDirectQuery above.
  class NominalIndexSnapshot
    def query_nominal_path(path_ref : NodeRef, namespace_ref : NominalNamespaceRef, mode : NominalLookupMode) : NominalPathQueryResult
      NominalExactDirectQuery.new(
        @snapshot_id,
        @arena_id,
        @node_count,
        @slots_by_id,
        @slot_by_key,
        @paths,
        @footprints,
        @events,
        @require_refs
      ).query(path_ref, namespace_ref, mode)
    end

    def namespace_closure(namespace_ref : NominalNamespaceRef) : NominalScopeClosure
      NominalExactDirectQuery.new(
        @snapshot_id,
        @arena_id,
        @node_count,
        @slots_by_id,
        @slot_by_key,
        @paths,
        @footprints,
        @events,
        @require_refs
      ).namespace_closure(namespace_ref)
    end
  end
end
