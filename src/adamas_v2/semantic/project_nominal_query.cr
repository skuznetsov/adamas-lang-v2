module AdamasV2
  # This query adapter shares only private, sealed snapshot tables. It is never
  # returned to callers, and every public result owns its collection values.
  private class ProjectNominalQuery
    def initialize(
      @identity : ProjectNominalSnapshotIdentity,
      @units : Hash(SourceUnitKey, ProjectNominalUnitOwner),
      @slots_by_id : Hash(Int64, ProjectNominalSlotView),
      @slot_by_key : Hash(NominalSlotKey, Int64),
      @paths : Hash(ProjectNominalNodeRef, ProjectNominalCapturedPath),
      @footprints : Array(ProjectNominalUncertaintyFootprint),
      @footprints_by_slot : Hash(Int64, Array(ProjectNominalUncertaintyFootprint)),
    )
    end

    def query(
      qualified_ref : ProjectNominalNodeRef,
      namespace_ref : ProjectNominalNamespaceRef,
      mode : ProjectNominalLookupMode,
    ) : ProjectNominalPathResult
      owner = owner_for(qualified_ref)
      return invalid(ProjectNominalPathErrorCode::ForeignNodeReference, "node reference is not owned by this project snapshot") unless owner
      path = @paths[qualified_ref]?
      return invalid(ProjectNominalPathErrorCode::NotPath, "node reference does not identify a captured nominal path") unless path

      unless namespace_ref.owned_by?(@identity)
        return invalid(ProjectNominalPathErrorCode::ForeignNamespace, "namespace handle belongs to another project snapshot")
      end
      unless @slots_by_id.has_key?(namespace_ref.id)
        return invalid(ProjectNominalPathErrorCode::InvalidNamespace, "namespace handle does not identify a project slot")
      end

      case mode
      when .type_context?
        type_context_unknown(path, namespace_ref)
      when .nominal_path?
        nominal_path(path, namespace_ref)
      else
        invalid(ProjectNominalPathErrorCode::UnsupportedMode, "lookup mode is not supported")
      end
    end

    def query_lexical(
      qualified_ref : ProjectNominalNodeRef,
      lexical_namespace_ref : ProjectNominalNamespaceRef,
    ) : ProjectNominalPathResult
      owner = owner_for(qualified_ref)
      return invalid(ProjectNominalPathErrorCode::ForeignNodeReference, "node reference is not owned by this project snapshot") unless owner
      path = @paths[qualified_ref]?
      return invalid(ProjectNominalPathErrorCode::NotPath, "node reference does not identify a captured nominal path") unless path

      unless lexical_namespace_ref.owned_by?(@identity)
        return invalid(ProjectNominalPathErrorCode::ForeignNamespace, "namespace handle belongs to another project snapshot")
      end
      unless @slots_by_id.has_key?(lexical_namespace_ref.id)
        return invalid(ProjectNominalPathErrorCode::InvalidNamespace, "namespace handle does not identify a project slot")
      end

      return nominal_path(path, root_namespace_ref) if path.absolute
      lexical_nominal_path(path, lexical_namespace_ref)
    end

    private def owner_for(ref : ProjectNominalNodeRef) : ProjectNominalUnitOwner?
      # Check the concrete revision before any hash lookup: SourceRevision is a
      # field inside this public value and may otherwise override identity.
      return nil unless ref.source_revision.class == SourceRevision
      return nil unless ref.arena_id.class == ArenaId && ref.node_ref.class == NodeRef
      return nil unless ref.unit_key == ref.source_revision.unit
      ref.arena_id.validate_for!(ref.source_revision)
      owner = @units[ref.unit_key]?
      return nil unless owner
      return nil unless owner.revision.id == ref.source_revision.id && owner.arena_id == ref.arena_id
      ref.node_ref.validate_for!(owner.arena_id, owner.node_count)
      owner
    rescue ArgumentError | IndexError
      nil
    end

    private def nominal_path(path : ProjectNominalCapturedPath, namespace_ref : ProjectNominalNamespaceRef) : ProjectNominalPathResult
      names = path.names
      return invalid(ProjectNominalPathErrorCode::NotPath, "captured path has no name segments") if names.empty?

      current_id = path.absolute ? 0_i64 : namespace_ref.id
      absent_namespace = path.absolute ? root_namespace_ref : namespace_ref
      names.each_with_index do |name, index|
        affecting = @footprints.select(&.could_affect?(current_id, name))
        slot_id = @slot_by_key[NominalSlotKey.new(current_id, name)]?
        unless affecting.empty?
          return ProjectNominalPathUnknown.new(
            @identity,
            affecting.map(&.reason),
            affecting.compact_map(&.source_ref)
          )
        end

        unless slot_id
          return ProjectNominalPathAbsentWithinCapturedProjectInventory.new(
            absent_namespace,
            names,
            @identity
          )
        end

        return ProjectNominalPathFound.new(@slots_by_id[slot_id], @identity) if index == names.size - 1
        current_id = slot_id
      end

      ProjectNominalPathAbsentWithinCapturedProjectInventory.new(absent_namespace, names, @identity)
    end

    private def lexical_nominal_path(
      path : ProjectNominalCapturedPath,
      lexical_namespace_ref : ProjectNominalNamespaceRef,
    ) : ProjectNominalPathResult
      names = path.names
      return invalid(ProjectNominalPathErrorCode::NotPath, "captured path has no name segments") if names.empty?

      first_name = names.first
      search_slot_id = lexical_namespace_ref.id
      prefix_slot_id = nil.as(Int64?)
      loop do
        affecting = @footprints.select(&.could_affect?(search_slot_id, first_name))
        unless affecting.empty?
          return ProjectNominalPathUnknown.new(
            @identity,
            affecting.map(&.reason),
            affecting.compact_map(&.source_ref)
          )
        end

        if found_slot_id = @slot_by_key[NominalSlotKey.new(search_slot_id, first_name)]?
          prefix_slot_id = found_slot_id
          break
        end

        search_slot = @slots_by_id[search_slot_id]?
        return invalid(ProjectNominalPathErrorCode::InvalidNamespace, "namespace ancestry does not identify a project slot") unless search_slot
        parent_slot_id = search_slot.not_nil!.parent_slot_id
        unless parent_slot_id
          return ProjectNominalPathAbsentWithinCapturedProjectInventory.new(
            lexical_namespace_ref,
            names,
            @identity
          )
        end
        search_slot_id = parent_slot_id.not_nil!
      end

      current_id = prefix_slot_id.not_nil!
      return ProjectNominalPathFound.new(@slots_by_id[current_id], @identity) if names.size == 1

      names.each_with_index do |name, index|
        next if index == 0

        affecting = @footprints.select(&.could_affect?(current_id, name))
        unless affecting.empty?
          return ProjectNominalPathUnknown.new(
            @identity,
            affecting.map(&.reason),
            affecting.compact_map(&.source_ref)
          )
        end

        slot_id = @slot_by_key[NominalSlotKey.new(current_id, name)]?
        unless slot_id
          bound_namespace = @slots_by_id[current_id]?.try(&.namespace_ref)
          return invalid(ProjectNominalPathErrorCode::InvalidNamespace, "bound prefix does not identify a project slot") unless bound_namespace
          return ProjectNominalPathAbsentWithinCapturedProjectInventory.new(
            bound_namespace.not_nil!,
            names,
            @identity
          )
        end
        current_id = slot_id.not_nil!
      end

      ProjectNominalPathFound.new(@slots_by_id[current_id], @identity)
    end

    private def type_context_unknown(
      path : ProjectNominalCapturedPath,
      namespace_ref : ProjectNominalNamespaceRef,
    ) : ProjectNominalPathUnknown
      reasons = [NominalUnknownReason::OrdinaryTypeLookupNotImplemented]
      source_refs = [] of ProjectNominalNodeRef
      relevant = [] of ProjectNominalUncertaintyFootprint

      @footprints.each do |footprint|
        next unless footprint.all_names || footprint.candidate_names.any? { |name| path.names.includes?(name) }
        relevant << footprint
      end
      if namespace_footprints = @footprints_by_slot[namespace_ref.id]?
        relevant.concat(namespace_footprints)
      end

      relevant.uniq.each do |footprint|
        reasons << footprint.reason unless reasons.includes?(footprint.reason)
        if source_ref = footprint.source_ref
          source_refs << source_ref unless source_refs.includes?(source_ref)
        end
      end
      ProjectNominalPathUnknown.new(@identity, reasons, source_refs)
    end

    private def root_namespace_ref : ProjectNominalNamespaceRef
      @slots_by_id[NominalRegistrationReplay::ROOT_SLOT_ID].namespace_ref
    end

    private def invalid(code : ProjectNominalPathErrorCode, message : String) : ProjectNominalPathInvalidReference
      ProjectNominalPathInvalidReference.new(@identity, code, message)
    end
  end

  class ProjectNominalIndexSnapshot
    def query_nominal_path(
      qualified_ref : ProjectNominalNodeRef,
      project_namespace : ProjectNominalNamespaceRef,
      mode : ProjectNominalLookupMode,
    ) : ProjectNominalPathResult
      ProjectNominalQuery.new(
        @identity,
        @units,
        @slots_by_id,
        @slot_by_key,
        @paths,
        @footprints,
        @footprints_by_slot
      ).query(qualified_ref, project_namespace, mode)
    end

    # Relative names search from the supplied lexical namespace through its
    # canonical parent slots. Absolute names remain rooted at the project root.
    # Once a relative first segment binds, remaining segments stay below it.
    def query_lexical_nominal_path(
      qualified_ref : ProjectNominalNodeRef,
      lexical_namespace : ProjectNominalNamespaceRef,
    ) : ProjectNominalPathResult
      ProjectNominalQuery.new(
        @identity,
        @units,
        @slots_by_id,
        @slot_by_key,
        @paths,
        @footprints,
        @footprints_by_slot
      ).query_lexical(qualified_ref, lexical_namespace)
    end
  end
end
