module AdamasV2
  private class ProjectNominalValidatedUnit
    getter captured : CapturedUnit
    getter parsed : ParseResult
    getter tree : SyntaxTree
    getter inventory : NominalCapturedInventory

    def initialize(@captured : CapturedUnit, @parsed : ParseResult, @tree : SyntaxTree, @inventory : NominalCapturedInventory)
    end
  end

  private class ProjectNominalValidatedInput
    getter parsed : ParsedSourceSnapshot
    getter units_in_replay_order : Array(ProjectNominalValidatedUnit)
    getter edges_by_consumer : Hash(SourceUnitKey, Array(LocalRequireEdge))

    def initialize(
      @parsed : ParsedSourceSnapshot,
      units : Array(ProjectNominalValidatedUnit),
      edges : Hash(SourceUnitKey, Array(LocalRequireEdge)),
    )
      @units_in_replay_order = units.dup
      @edges_by_consumer = edges.transform_values(&.dup)
    end
  end

  private abstract class ProjectNominalInputValidation
  end

  private class ProjectNominalInputValid < ProjectNominalInputValidation
    getter input : ProjectNominalValidatedInput

    def initialize(@input : ProjectNominalValidatedInput)
    end
  end

  private class ProjectNominalInputUnavailable < ProjectNominalInputValidation
    getter reason : ProjectNominalUnavailableReason
    getter message : String

    def initialize(@reason : ProjectNominalUnavailableReason, @message : String)
    end
  end

  private class ProjectNominalInputRejected < ProjectNominalInputValidation
    getter diagnostic : ProjectNominalInputDiagnostic

    def initialize(@diagnostic : ProjectNominalInputDiagnostic)
    end
  end

  private class ProjectNominalInputValidator
    def self.validate(parsed : ParsedSourceSnapshot, budget : ProjectNominalIndexBudget) : ProjectNominalInputValidation
      return rejected("UnsupportedSnapshotClass", "parsed snapshot must have the exact supported concrete class") unless parsed.class == ParsedSourceSnapshot
      sources = parsed.sources
      return rejected("UnsupportedSourceSnapshotClass", "source snapshot must have the exact supported concrete class") unless sources.class == ProjectSourceSnapshot

      unless parsed.readiness.ready_for_semantic_phase? && sources.closure_status.captured_for_local_profile? &&
             sources.capture_status.stable? && !sources.contains_pinned_sources?
        return unavailable(ProjectNominalUnavailableReason::NotReady, "compile session is not ready with a stable captured local-profile graph")
      end
      return rejected("CompileDiagnosticsPresent", "ready parsed snapshot contains compile diagnostics") unless parsed.diagnostic_count == 0

      unit_count = sources.unit_count
      return unavailable(ProjectNominalUnavailableReason::BudgetExceeded, "project unit budget exceeded") if unit_count > budget.max_units
      return rejected("EmptyProject", "captured project has no root unit") if unit_count <= 0
      edge_count = sources.require_edge_count
      return unavailable(ProjectNominalUnavailableReason::BudgetExceeded, "require-edge budget exceeded") if edge_count > budget.max_require_edges
      return rejected("ParseUnitCountMismatch", "parsed unit count differs from captured unit count") unless parsed.parse_count == unit_count

      units = sources.units
      parses = parsed.parses
      edges = sources.local_requires
      return rejected("UnitCountMismatch", "source unit count accessor disagrees with captured units") unless units.size == unit_count
      return rejected("EdgeCountMismatch", "require-edge count accessor disagrees with captured edges") unless edges.size == edge_count
      return rejected("ParseCountMismatch", "parse count accessor disagrees with captured parses") unless parses.size == unit_count
      root = sources.root
      return rejected("RootUnitMissing", "captured root key is absent from the unit map") unless units.has_key?(root)
      return rejected("ParseKeyMismatch", "captured source and parse key sets differ") unless units.keys.to_set == parses.keys.to_set

      project_root = sources.canonical_project_root
      if project_root
        root_path = Path.new(project_root)
        return rejected("InvalidProjectRoot", "captured project root is not a canonical absolute path") unless root_path.absolute? && root_path.normalize.to_s == project_root
      end

      root_workspace = root.workspace_id
      root_resolution = root.resolution_root_id
      root_profile = units[root].language_profile
      if root_profile.experimental_adamas? && edge_count > 0 && !project_root
        return rejected("MissingProjectRoot", "an Adamas module graph requires its captured project-root boundary")
      end
      total_bytes = 0_i64
      total_nodes = 0_i64
      units.each do |key, captured|
        return rejected("UnsupportedCapturedUnitClass", "captured unit must have the exact supported concrete class") unless captured.class == CapturedUnit
        return rejected("UnitKeyMismatch", "captured unit key differs from its map key") unless captured.key == key
        return rejected("RevisionClassMismatch", "source revision must have the exact supported concrete class") unless captured.revision.class == SourceRevision
        revision = captured.revision
        return rejected("RevisionUnitMismatch", "source revision unit differs from its map key") unless revision.unit == key
        return rejected("ProjectIdentityMismatch", "unit keys do not share root workspace and resolution identities") unless key.workspace_id == root_workspace && key.resolution_root_id == root_resolution
        profile = captured.language_profile
        return rejected("MixedLanguageProfiles", "all local units must use the root source language profile") unless profile == root_profile
        valid_key = valid_local_key?(key, profile)
        if key == root && !valid_key
          return rejected("InvalidRootKey", "root unit key does not use the admitted absolute-path URI shape")
        end
        return rejected("UnitPathMismatch", "captured path does not equal the admitted source key URI") unless captured.canonical_absolute_path == key.uri && valid_key
        if project_root && !within_project_root?(key.uri, project_root)
          return rejected("UnitOutsideProjectRoot", "captured unit path is outside the source provider project root")
        end

        byte_size = revision.byte_size
        return rejected("CapturedByteCountMismatch", "captured byte count differs from source revision") unless captured.byte_count == byte_size
        return unavailable(ProjectNominalUnavailableReason::BudgetExceeded, "aggregate source-byte budget exceeded") if byte_size > budget.max_total_source_bytes - total_bytes
        total_bytes += byte_size
        bytes = revision.bytes
        return rejected("CapturedDigestMismatch", "captured digest differs from source revision bytes") unless captured.content_sha256 == Digest::SHA256.hexdigest(bytes)

        result = parses[key]
        return rejected("UnsupportedParseResultClass", "parse result must have the exact supported concrete class") unless result.class == ParseResult
        return rejected("ParseRevisionMismatch", "parse result revision differs from captured unit revision") unless result.revision.class == SourceRevision && result.revision.id == revision.id
        return rejected("ParseProfileMismatch", "parse result language profile differs from the captured unit") unless result.language_profile == profile
        return unavailable(ProjectNominalUnavailableReason::NotReady, "a captured unit parse is not complete") unless result.status.complete?
        tree = result.tree
        return rejected("MissingParseTree", "complete parse result has no syntax tree") unless tree
        return rejected("UnsupportedSyntaxTreeClass", "syntax tree must have the exact supported concrete class") unless tree.class == SyntaxTree
        return rejected("TreeRevisionMismatch", "syntax tree revision differs from parse revision") unless tree.revision.class == SourceRevision && tree.revision.id == revision.id
        node_count = tree.node_count
        return unavailable(ProjectNominalUnavailableReason::BudgetExceeded, "project node budget exceeded") if node_count > budget.max_nodes - total_nodes
        total_nodes += node_count
      end

      # Collect each concrete tree under the remaining aggregate event/edge
      # limits before LocalRequireDiscovery allocates its per-consumer arrays.
      # The source/parse/node counts above were checked before their defensive
      # copies, and each collector checks before appending an event.
      inventories_by_key = {} of SourceUnitKey => NominalCapturedInventory
      collected_events = 0_i64
      collected_edges = 0_i64
      units.each do |key, _captured|
        remaining_events = budget.max_events - collected_events
        remaining_edges = budget.max_require_edges - collected_edges
        collection = NominalCapturedUnitInventoryCollector.collect_bounded(
          parses[key],
          budget.max_nodes,
          remaining_edges,
          remaining_events,
          budget.max_ast_depth
        )
        case collection
        when NominalInventoryCollected
          inventory = collection.inventory
          collected_events += inventory.events.size.to_i64
          collected_edges += inventory.require_refs.size.to_i64
          inventories_by_key[key] = inventory
        when NominalInventoryLimitExceeded
          return unavailable(ProjectNominalUnavailableReason::BudgetExceeded, "project nominal traversal budget exceeded")
        else
          return rejected("MalformedNominalInventory", "validated syntax tree could not produce a nominal inventory")
        end
      end

      discovered_by_consumer = {} of SourceUnitKey => Array(DiscoveredLocalRequire)
      units.each do |key, _captured|
        begin
          discovered_by_consumer[key] = LocalRequireDiscovery.discover(parses[key])
        rescue ArgumentError | IndexError
          return rejected("MalformedRequireDiscovery", "captured parse has invalid source-owned require geometry")
        end
      end

      edges_by_consumer = {} of SourceUnitKey => Array(LocalRequireEdge)
      units.each_key { |key| edges_by_consumer[key] = [] of LocalRequireEdge }
      module_import_targets_by_consumer = Hash(SourceUnitKey, Set(String)).new do |hash, key|
        hash[key] = Set(String).new
      end
      edges.each do |edge|
        return rejected("UnsupportedRequireEdgeClass", "local require edge must have the exact supported concrete class") unless edge.class == LocalRequireEdge
        return rejected("RequireConsumerMissing", "require edge consumer is not captured") unless units.has_key?(edge.consumer)
        return rejected("RequireTargetMissing", "ready local require edge has no target") unless target = edge.target
        return rejected("RequireTargetUncaptured", "ready local require target is not captured") unless units.has_key?(target)
        return rejected("RequireNotResolved", "ready local require edge is not resolved") unless edge.resolution.resolved?
        consumer_unit = units[edge.consumer]
        target_unit = units[target]
        discovered = discovered_by_consumer[edge.consumer]
        marker_index = edges_by_consumer[edge.consumer].size
        return rejected("RequireEdgeCountMismatch", "captured require edge has no corresponding authored marker") unless marker_index < discovered.size
        marker = discovered[marker_index]
        if marker.module_import?
          return rejected("UnsupportedModuleImportProfile", "explicit module imports require the experimental Adamas profile") unless consumer_unit.language_profile.experimental_adamas?
          return rejected("ModuleImportProfileMismatch", "module import target must use the experimental Adamas profile") unless target_unit.language_profile.experimental_adamas?
          return rejected("MissingProjectRoot", "module import validation requires the captured project-root boundary") unless project_root
          return rejected("InvalidModuleImportPath", "module import target differs from its admitted relative .adm spelling") unless expected_target = expected_local_target(edge.consumer.uri, edge.literal, ".adm")
          return rejected("InvalidModuleImportPath", "module import target differs from its admitted relative .adm spelling") unless target.uri == expected_target
          imported_targets = module_import_targets_by_consumer[edge.consumer]
          return rejected("DuplicateModuleImport", "one source unit imports the same .adm target more than once") unless imported_targets.add?(target.uri)
        else
          return rejected("UnsupportedAdamasRequireEdge", "experimental Adamas local edges must originate from explicit import syntax") if consumer_unit.language_profile.experimental_adamas?
          return rejected("InvalidRequireTargetPath", "resolved require target differs from its admitted literal geometry") unless expected_target = expected_local_target(edge.consumer.uri, edge.literal, ".cr")
          return rejected("InvalidRequireTargetPath", "resolved require target differs from its admitted literal geometry") unless target.uri == expected_target
        end
        return rejected("RequireRevisionMismatch", "require edge revision differs from its consumer unit") unless edge.consumer_revision.class == SourceRevision && edge.consumer_revision.id == consumer_unit.revision.id
        edge.source_range.validate_for!(consumer_unit.revision)
        edges_by_consumer[edge.consumer] << edge
      end

      edges_by_consumer.each do |key, consumer_edges|
        discovered = discovered_by_consumer[key]
        return rejected("RequireEdgeCountMismatch", "discovered require markers differ from captured edges") unless discovered.size == consumer_edges.size
        discovered.each_with_index do |item, index|
          edge = consumer_edges[index]
          return rejected("RequireEdgeSourceMismatch", "captured edge does not match authored require source") unless edge.literal == item.literal && edge.source_range == item.source_range && edge.consumer == key
        end
      end

      graph = validate_replay_graph(root, root_profile, units, edges, edges_by_consumer, budget)
      case graph
      when ProjectNominalGraphBudget
        return unavailable(ProjectNominalUnavailableReason::BudgetExceeded, graph.message)
      when ProjectNominalGraphInvalid
        return rejected(graph.code, graph.message)
      when ProjectNominalGraphValid
        ordered_units = [] of ProjectNominalValidatedUnit
        graph.keys.each do |key|
          captured = units[key]
          result = parses[key]
          tree = result.tree.not_nil!
          ordered_units << ProjectNominalValidatedUnit.new(captured, result, tree, inventories_by_key[key])
        end
        return ProjectNominalInputValid.new(ProjectNominalValidatedInput.new(parsed, ordered_units, edges_by_consumer))
      else
        return rejected("InvalidReplayGraphResult", "project replay graph validation returned an unsupported result")
      end
    rescue ArgumentError | IndexError | OverflowError
      rejected("MalformedProjectSnapshot", "project snapshot failed source, arena, span, or graph validation")
    end

    private def self.validate_replay_graph(
      root : SourceUnitKey,
      root_profile : SourceLanguageProfile,
      units : Hash(SourceUnitKey, CapturedUnit),
      all_edges : Array(LocalRequireEdge),
      edges_by_consumer : Hash(SourceUnitKey, Array(LocalRequireEdge)),
      budget : ProjectNominalIndexBudget,
    ) : ProjectNominalGraphValidation
      visited = Set(SourceUnitKey).new
      order = [] of SourceUnitKey
      observed_edge_order = [] of LocalRequireEdge
      stack = [{root, 0, 0}] of Tuple(SourceUnitKey, Int32, Int32)
      visited.add(root)
      active = Set(SourceUnitKey).new
      active.add(root)
      order << root
      while frame = stack.last?
        key, depth, edge_index = frame
        unit_edges = edges_by_consumer[key]
        if edge_index >= unit_edges.size
          stack.pop
          active.delete(key)
          next
        end
        stack[-1] = {key, depth, edge_index + 1}
        edge = unit_edges[edge_index]
        observed_edge_order << edge
        target = edge.target.not_nil!
        if root_profile.experimental_adamas? && active.includes?(target)
          return ProjectNominalGraphInvalid.new("ModuleImportCycle", "explicit .adm imports may not form a cycle")
        end
        next if visited.includes?(target)
        return ProjectNominalGraphBudget.new("require replay depth budget exceeded") if depth >= budget.max_unit_depth
        child_depth = depth + 1
        return ProjectNominalGraphBudget.new("captured unit count exceeds replay budget") if visited.size >= budget.max_units
        visited.add(target)
        active.add(target)
        order << target
        stack << {target, child_depth, 0}
      end
      return ProjectNominalGraphInvalid.new("UnreachableUnit", "captured graph contains a unit unreachable from root") unless visited.size == units.size
      discovery_order = order.sort_by { |key| units[key].discovery_ordinal }
      return ProjectNominalGraphInvalid.new("DiscoveryOrderMismatch", "captured unit ordinals differ from first-seen DFS order") unless discovery_order == order
      return ProjectNominalGraphInvalid.new("GlobalEdgeOrderMismatch", "captured require edges are not in depth-first replay order") unless same_edge_order?(observed_edge_order, all_edges)
      all_edges.each_with_index do |edge, index|
        return ProjectNominalGraphInvalid.new("RequireOrdinalMismatch", "captured require edge ordinals are not contiguous in replay order") unless edge.ordinal == index.to_u64
      end
      order.each_with_index do |key, index|
        return ProjectNominalGraphInvalid.new("DiscoveryOrderMismatch", "captured unit ordinals must equal first-seen DFS positions") unless units[key].discovery_ordinal == index.to_u64
      end
      ProjectNominalGraphValid.new(order, observed_edge_order.size.to_i64)
    end

    private def self.valid_local_key?(key : SourceUnitKey, profile : SourceLanguageProfile) : Bool
      return false if key.uri.includes?('\0') || key.workspace_id.empty? || key.resolution_root_id.empty?
      path = Path.new(key.uri)
      path.absolute? && path.normalize.to_s == key.uri && profile.accepts_path?(key.uri)
    end

    private def self.expected_local_target(consumer_path : String, literal : String, extension : String) : String?
      return nil unless literal.ascii_only? && !literal.includes?('\0')
      prefix = if literal.starts_with?("./")
                 "./"
               elsif literal.starts_with?("../")
                 "../"
               else
                 return nil
               end
      rest = literal.byte_slice(prefix.bytesize, literal.bytesize - prefix.bytesize)
      segments = rest.split('/')
      return nil if segments.empty? || segments.any? { |segment| !valid_literal_segment?(segment) }
      relative = literal + extension
      Path.new(File.join(File.dirname(consumer_path), relative)).normalize.to_s
    end

    private def self.within_project_root?(path : String, project_root : String) : Bool
      path_parts = Path.new(path).parts
      root_parts = Path.new(project_root).parts
      return false if path_parts.size < root_parts.size
      root_parts.each_with_index.all? { |part, index| path_parts[index] == part }
    end

    private def self.valid_literal_segment?(segment : String) : Bool
      return false if segment.empty?
      segment.each_byte.all? do |byte|
        (byte >= 0x41_u8 && byte <= 0x5a_u8) ||
          (byte >= 0x61_u8 && byte <= 0x7a_u8) ||
          (byte >= 0x30_u8 && byte <= 0x39_u8) ||
          byte.in?(0x5f_u8, 0x2d_u8)
      end
    end

    private def self.same_edge_order?(observed : Array(LocalRequireEdge), captured : Array(LocalRequireEdge)) : Bool
      return false unless observed.size == captured.size
      observed.each_with_index.all? do |edge, index|
        other = captured[index]
        edge.consumer == other.consumer && edge.consumer_revision.class == SourceRevision &&
          other.consumer_revision.class == SourceRevision && edge.consumer_revision.id == other.consumer_revision.id &&
          edge.literal == other.literal && edge.source_range == other.source_range &&
          edge.ordinal == other.ordinal && edge.target == other.target && edge.resolution == other.resolution
      end
    end

    private def self.unavailable(reason : ProjectNominalUnavailableReason, message : String) : ProjectNominalInputUnavailable
      ProjectNominalInputUnavailable.new(reason, message)
    end

    private def self.rejected(code : String, message : String) : ProjectNominalInputRejected
      ProjectNominalInputRejected.new(ProjectNominalInputDiagnostic.new(code, message))
    end
  end

  private abstract class ProjectNominalGraphValidation
  end

  private class ProjectNominalGraphValid < ProjectNominalGraphValidation
    getter keys : Array(SourceUnitKey)
    getter total_require_events : Int64

    def initialize(keys : Array(SourceUnitKey), @total_require_events : Int64)
      @keys = keys.dup
    end
  end

  private class ProjectNominalGraphInvalid < ProjectNominalGraphValidation
    getter code : String
    getter message : String

    def initialize(@code : String, @message : String)
    end
  end

  private class ProjectNominalGraphBudget < ProjectNominalGraphValidation
    getter message : String

    def initialize(@message : String)
    end
  end
end
