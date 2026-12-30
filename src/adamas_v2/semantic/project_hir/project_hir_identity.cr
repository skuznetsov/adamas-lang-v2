# Compiler-internal project HIR identity and source-owned node handles.
module AdamasV2
  # Returned structural identity values are based on exact captured-path lookup
  # and contribution provenance. Spelling alone never resolves a binding.
  class ProjectHirNominalTypeKey
    getter declaration_unit : SourceUnitKey
    getter kind : NominalKind
    @qualified_names : Array(String)

    def initialize(@declaration_unit : SourceUnitKey, names : Array(String), @kind : NominalKind)
      raise ArgumentError.new("HIR nominal identity requires a nonempty path") if names.empty?
      @qualified_names = names.map { |name| String.new(name.to_slice) }
    end

    def qualified_names : Array(String)
      @qualified_names.dup
    end

    def ==(other : self) : Bool
      @declaration_unit == other.@declaration_unit &&
        @kind == other.@kind &&
        @qualified_names == other.@qualified_names
    end

    def hash(hasher)
      @declaration_unit.hash(hasher)
      @kind.hash(hasher)
      @qualified_names.hash(hasher)
    end
  end

  # Preserve the nominal index's lookup boundary as typed data in HIR. A
  # shared error string is insufficient because Unknown and Absent carry
  # different information about the captured project.
  enum ProjectHirNominalLookupState
    Found
    Unknown
    Absent
    InvalidReference
  end

  abstract class ProjectHirNominalPathResult
    abstract def state : ProjectHirNominalLookupState
  end

  class ProjectHirNominalPathFound < ProjectHirNominalPathResult
    getter source_result : ProjectNominalPathFound

    def initialize(@source_result : ProjectNominalPathFound)
    end

    def state : ProjectHirNominalLookupState
      ProjectHirNominalLookupState::Found
    end
  end

  class ProjectHirNominalPathUnknown < ProjectHirNominalPathResult
    getter source_result : ProjectNominalPathUnknown

    def initialize(@source_result : ProjectNominalPathUnknown)
    end

    def state : ProjectHirNominalLookupState
      ProjectHirNominalLookupState::Unknown
    end
  end

  class ProjectHirNominalPathAbsent < ProjectHirNominalPathResult
    getter source_result : ProjectNominalPathAbsentWithinCapturedProjectInventory

    def initialize(@source_result : ProjectNominalPathAbsentWithinCapturedProjectInventory)
    end

    def state : ProjectHirNominalLookupState
      ProjectHirNominalLookupState::Absent
    end
  end

  class ProjectHirNominalPathInvalidReference < ProjectHirNominalPathResult
    getter source_result : ProjectNominalPathInvalidReference

    def initialize(@source_result : ProjectNominalPathInvalidReference)
    end

    def state : ProjectHirNominalLookupState
      ProjectHirNominalLookupState::InvalidReference
    end
  end

  # Used internally to carry a typed lookup refusal through the existing
  # build-result boundary without collapsing its cause into generic rejection.
  class ProjectHirNominalPathFailure < Exception
    getter result : ProjectHirNominalPathResult

    def initialize(@result : ProjectHirNominalPathResult)
      super("HIR nominal path lookup is #{code}")
    end

    def code : String
      case @result
      when ProjectHirNominalPathUnknown
        "NominalLookupUnknown"
      when ProjectHirNominalPathAbsent
        "NominalLookupAbsent"
      when ProjectHirNominalPathInvalidReference
        "NominalLookupInvalidReference"
      else
        "NominalLookupFailure"
      end
    end
  end

  class ProjectHirSnapshotToken
  end

  # A node handle is valid only in the HIR snapshot that issued it. Its source
  # coordinates remain explicit so the consumer can verify revision and arena
  # ownership before resolving an in-range node index.
  class ProjectHirNodeHandle
    getter source_ref : ProjectNominalNodeRef
    @token : ProjectHirSnapshotToken

    def initialize(@token : ProjectHirSnapshotToken, @source_ref : ProjectNominalNodeRef)
    end

    def owned_by?(token : ProjectHirSnapshotToken) : Bool
      @token.same?(token)
    end
  end

  class ProjectHirSourceSnapshot
    getter nominal_index : ProjectNominalIndexSnapshot
    @parsed : ParsedSourceSnapshot
    @token : ProjectHirSnapshotToken

    private def initialize(@parsed : ParsedSourceSnapshot, @nominal_index : ProjectNominalIndexSnapshot)
      raise ArgumentError.new("HIR input requires exact parsed snapshot") unless @parsed.class == ParsedSourceSnapshot
      raise ArgumentError.new("HIR input requires exact project nominal snapshot") unless @nominal_index.class == ProjectNominalIndexSnapshot
      @token = ProjectHirSnapshotToken.new
    end

    # ProjectNominalIndexBuilder invokes ProjectNominalInputValidator and seals
    # revision/arena/node ownership. Do not accept a caller-supplied Ready flag
    # or a separately supplied index as proof of correspondence.
    def self.capture(parsed : ParsedSourceSnapshot, budget : ProjectNominalIndexBudget) : ProjectHirSourceSnapshot | ProjectHirRejected
      case built = ProjectNominalIndexBuilder.build(parsed, budget)
      when ProjectNominalIndexed
        new(parsed, built.snapshot)
      when ProjectNominalUnavailable
        ProjectHirRejected.new("NominalIndexUnavailable", built.message)
      when ProjectNominalRejected
        first = built.diagnostics.first?
        message = first ? first.not_nil!.message : "project nominal input was rejected"
        ProjectHirRejected.new("NominalIndexRejected", message)
      else
        ProjectHirRejected.new("NominalIndexUnavailable", "project nominal builder returned an unsupported result")
      end
    end

    def tree_for(unit_key : SourceUnitKey) : SyntaxTree
      captured = @parsed.sources.units[unit_key]?
      raise ArgumentError.new("HIR unit is outside the captured source closure") unless captured && captured.not_nil!.class == CapturedUnit
      parse = @parsed.parses[unit_key]?
      raise ArgumentError.new("HIR unit has no exact complete parse") unless parse && parse.not_nil!.class == ParseResult && parse.not_nil!.status.complete?
      raise ArgumentError.new("HIR parse and captured revision differ") unless parse.not_nil!.revision.id == captured.not_nil!.revision.id
      tree = parse.not_nil!.tree
      raise ArgumentError.new("HIR parse has no syntax tree") unless tree && tree.not_nil!.class == SyntaxTree
      raise ArgumentError.new("HIR tree revision or arena differs from captured source") unless tree.not_nil!.revision.id == captured.not_nil!.revision.id
      tree.not_nil!.arena_id.validate_for!(captured.not_nil!.revision)
      tree.not_nil!
    end

    def handle(source_ref : ProjectNominalNodeRef) : ProjectHirNodeHandle
      raise ArgumentError.new("HIR source reference has an unsupported class") unless source_ref.class == ProjectNominalNodeRef
      raise ArgumentError.new("HIR source reference has an unsupported SourceRevision class") unless source_ref.source_revision.class == SourceRevision
      raise ArgumentError.new("HIR source reference has an unsupported ArenaId class") unless source_ref.arena_id.class == ArenaId
      raise ArgumentError.new("HIR source reference has an unsupported NodeRef class") unless source_ref.node_ref.class == NodeRef
      raise ArgumentError.new("HIR source reference unit/revision differs") unless source_ref.unit_key == source_ref.source_revision.unit
      captured = @parsed.sources.units[source_ref.unit_key]?
      raise ArgumentError.new("HIR source reference unit is not captured") unless captured && captured.not_nil!.class == CapturedUnit
      raise ArgumentError.new("HIR source reference revision is not captured") unless captured.not_nil!.revision.class == SourceRevision &&
                                                                                      captured.not_nil!.revision.id == source_ref.source_revision.id
      tree = tree_for(source_ref.unit_key)
      raise ArgumentError.new("HIR source reference arena differs") unless tree.arena_id == source_ref.arena_id
      source_ref.arena_id.validate_for!(captured.not_nil!.revision)
      source_ref.node_ref.validate_for!(tree.arena_id, tree.node_count)
      tree.resolve(source_ref.node_ref)
      ProjectHirNodeHandle.new(@token, source_ref)
    end

    def handle(unit_key : SourceUnitKey, tree : SyntaxTree, node_ref : NodeRef) : ProjectHirNodeHandle
      owned_tree = tree_for(unit_key)
      raise ArgumentError.new("HIR tree handle is not from the captured parse") unless owned_tree.same?(tree)
      source_ref = ProjectNominalNodeRef.new(unit_key, owned_tree.revision, owned_tree.arena_id, node_ref)
      handle(source_ref)
    end

    def resolve(handle : ProjectHirNodeHandle) : SyntaxNode
      raise ArgumentError.new("HIR node handle belongs to another snapshot") unless handle.class == ProjectHirNodeHandle && handle.owned_by?(@token)
      source_ref = handle.source_ref
      raise ArgumentError.new("HIR handle source reference has an unsupported class") unless source_ref.class == ProjectNominalNodeRef
      raise ArgumentError.new("HIR handle source reference has an unsupported SourceRevision class") unless source_ref.source_revision.class == SourceRevision
      raise ArgumentError.new("HIR handle source reference has an unsupported ArenaId class") unless source_ref.arena_id.class == ArenaId
      raise ArgumentError.new("HIR handle source reference has an unsupported NodeRef class") unless source_ref.node_ref.class == NodeRef
      raise ArgumentError.new("HIR handle source reference unit/revision differs") unless source_ref.unit_key == source_ref.source_revision.unit
      tree = tree_for(source_ref.unit_key)
      captured = @parsed.sources.units[source_ref.unit_key]
      raise ArgumentError.new("HIR handle revision is stale or foreign") unless captured.revision.id == source_ref.source_revision.id &&
                                                                                tree.revision.id == source_ref.source_revision.id &&
                                                                                tree.arena_id == source_ref.arena_id
      source_ref.arena_id.validate_for!(captured.revision)
      source_ref.node_ref.validate_for!(tree.arena_id, tree.node_count)
      tree.resolve(source_ref.node_ref)
    end

    def nominal_path(path_ref : ProjectNominalNodeRef) : ProjectHirNominalPathResult
      result = nominal_index.query_nominal_path(
        path_ref,
        nominal_index.root_namespace_ref,
        ProjectNominalLookupMode::NominalPath
      )
      case result
      when ProjectNominalPathFound
        ProjectHirNominalPathFound.new(result)
      when ProjectNominalPathUnknown
        ProjectHirNominalPathUnknown.new(result)
      when ProjectNominalPathAbsentWithinCapturedProjectInventory
        ProjectHirNominalPathAbsent.new(result)
      when ProjectNominalPathInvalidReference
        ProjectHirNominalPathInvalidReference.new(result)
      else
        raise ArgumentError.new("project nominal query returned an unsupported result")
      end
    end

    def parse_keys : Array(SourceUnitKey)
      @parsed.parses.keys
    end

    def adamas_modules? : Bool
      @parsed.adamas_modules?
    end
  end

  class ProjectHirRejected
    getter code : String
    getter message : String
    getter nominal_lookup : ProjectHirNominalPathResult?

    def initialize(
      @code : String,
      @message : String,
      @nominal_lookup : ProjectHirNominalPathResult? = nil,
    )
    end
  end
end
