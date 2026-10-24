require "../semantic/project_nominal_index"
require "../semantic/project_hir/project_hir_identity"
require "./project_source_origin"

module AdamasV2
  # Binds the native source-origin seal and one HIR snapshot over the exact
  # same parsed project objects. Conversion always resolves through both
  # owners; paths, spans, and source text are never used as identity keys.
  class ProjectHirNativeSourceBridge
    getter source_origins : ProjectSourceOrigins
    getter hir_snapshot : ProjectHirSourceSnapshot

    private def initialize(@source_origins : ProjectSourceOrigins, @hir_snapshot : ProjectHirSourceSnapshot)
    end

    # Capture HIR exactly once from the parsed snapshot already retained by the
    # native seal. The returned snapshot is the one consumers should pass to
    # ProjectDeclarationInventory.from_snapshot and related HIR projections.
    def self.capture(
      source_origins : ProjectSourceOrigins,
      budget : ProjectNominalIndexBudget,
    ) : ProjectHirNativeSourceBridge | ProjectHirRejected
      unless source_origins.class == ProjectSourceOrigins
        return ProjectHirRejected.new("SourceBridgeInputClass", "native source bridge requires an exact ProjectSourceOrigins seal")
      end

      parsed = source_origins.parsed_snapshot
      unless parsed.class == ParsedSourceSnapshot
        return ProjectHirRejected.new("SourceBridgeParsedClass", "native source bridge requires an exact parsed snapshot")
      end

      case captured = ProjectHirSourceSnapshot.capture(parsed, budget)
      when ProjectHirRejected
        captured
      when ProjectHirSourceSnapshot
        if source_graph_matches?(source_origins, captured)
          new(source_origins, captured)
        else
          ProjectHirRejected.new("SourceBridgeIdentityMismatch", "HIR snapshot does not retain the exact native source trees")
        end
      else
        ProjectHirRejected.new("SourceBridgeCaptureResult", "HIR capture returned an unsupported result")
      end
    rescue ArgumentError | IndexError | OverflowError
      ProjectHirRejected.new("SourceBridgeCaptureFailure", "source and HIR snapshots could not be bound safely")
    end

    # Convert only after resolving the native ref through the bridge's seal.
    # The HIR handle is minted against the exact retained tree and resolved
    # immediately to ensure the source slot still names the same node.
    def to_hir(ref : ProjectSourceRef) : ProjectHirNodeHandle
      native = @source_origins.resolve(ref)
      origin = @source_origins.origin_for(ref.unit_key)
      raise ArgumentError.new("native source ref has no bridge origin") unless origin && origin.same?(native.origin)

      tree = @hir_snapshot.tree_for(ref.unit_key)
      raise ArgumentError.new("HIR tree differs from the sealed native source tree") unless tree.same?(origin.tree)

      handle = @hir_snapshot.handle(ref.unit_key, tree, native.node.ref)
      projected = @hir_snapshot.resolve(handle)
      raise ArgumentError.new("HIR handle resolved to a different source node") unless projected.ref == native.node.ref
      handle
    end

    # Convert only after resolving the handle through this bridge's HIR token.
    # ProjectSourceOrigin then mints the native ref from the exact shared tree,
    # and the source seal resolves it once more before it is returned.
    def to_native(handle : ProjectHirNodeHandle) : ProjectSourceRef
      hir_node = @hir_snapshot.resolve(handle)
      source_ref = handle.source_ref
      origin = @source_origins.origin_for(source_ref.unit_key)
      raise ArgumentError.new("HIR unit has no bridge source origin") unless origin

      tree = @hir_snapshot.tree_for(source_ref.unit_key)
      raise ArgumentError.new("HIR tree differs from the sealed native source tree") unless tree.same?(origin.tree)
      raise ArgumentError.new("HIR handle source slot differs from its resolved node") unless hir_node.ref == source_ref.node_ref

      native_ref = origin.ref(hir_node.ref)
      resolved = @source_origins.resolve(native_ref)
      unless resolved.origin.same?(origin) && resolved.node.ref == hir_node.ref
        raise ArgumentError.new("native ref resolved to a different bridge source node")
      end
      native_ref
    end

    private def self.source_graph_matches?(
      source_origins : ProjectSourceOrigins,
      hir_snapshot : ProjectHirSourceSnapshot,
    ) : Bool
      origins = source_origins.origins
      keys = hir_snapshot.parse_keys
      return false unless origins.size == keys.size

      origins.each do |origin|
        return false unless keys.includes?(origin.unit_key)
        return false unless hir_snapshot.tree_for(origin.unit_key).same?(origin.tree)
      end

      keys.each do |key|
        return false unless source_origins.origin_for(key)
      end
      true
    rescue ArgumentError | IndexError
      false
    end
  end
end
