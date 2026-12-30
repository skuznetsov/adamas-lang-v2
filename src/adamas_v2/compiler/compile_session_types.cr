require "digest/sha256"

module AdamasV2
  enum SourceCaptureFailureCode
    Missing
    Unreadable
    NonCanonical
    Symlink
    TooLarge
  end

  class SourceCaptureFailure
    getter code : SourceCaptureFailureCode
    getter canonical_absolute_path : String

    def initialize(@code : SourceCaptureFailureCode, @canonical_absolute_path : String)
    end
  end

  alias SourceCaptureResult = CapturedUnit | SourceCaptureFailure

  enum SourceRevalidationFailureCode
    Missing
    Unreadable
    TooLarge
    NonCanonical
    OutsideRoot
    Symlink
  end

  class SourceRevalidationUnchanged
  end

  class SourceRevalidationChanged
  end

  class SourceRevalidationFailure
    getter code : SourceRevalidationFailureCode
    getter canonical_absolute_path : String

    def initialize(@code : SourceRevalidationFailureCode, @canonical_absolute_path : String)
    end
  end

  alias SourceRevalidation = SourceRevalidationUnchanged | SourceRevalidationChanged | SourceRevalidationFailure

  class BoundedSourceReadComplete
    @bytes : Bytes

    def initialize(bytes : Bytes)
      @bytes = bytes.dup
    end

    def bytes : Bytes
      @bytes.dup
    end
  end

  class BoundedSourceReadTooLarge
  end

  alias BoundedSourceRead = BoundedSourceReadComplete | BoundedSourceReadTooLarge

  struct CompileSessionBudget
    getter max_units : Int32
    getter max_require_edges : Int32
    getter max_dependency_depth : Int32
    getter max_file_bytes : Int64
    getter max_aggregate_bytes : Int64
    getter parse_budget : ParseBudget

    def initialize(
      *,
      @max_units : Int32,
      @max_require_edges : Int32,
      @max_dependency_depth : Int32,
      @max_file_bytes : Int64,
      @max_aggregate_bytes : Int64,
      @parse_budget : ParseBudget,
    )
      if @max_units <= 0 || @max_require_edges <= 0 || @max_dependency_depth <= 0 ||
         @max_file_bytes <= 0 || @max_aggregate_bytes <= 0
        raise ArgumentError.new("compile session budgets must be positive")
      end
    end
  end

  enum SourceClosureStatus
    CapturedForLocalProfile
    CapturedWithPinnedSources
    UnknownExternalDependency
    Missing
    Unsupported
    Rejected
    BudgetExceeded
    Cycle
  end

  enum SourceCaptureStatus
    Stable
    ChangedDuringCapture
  end

  enum CompileReadiness
    ReadyForSemanticPhase
    NotReady
  end

  enum CompileDiagnosticPhase
    Capture
    Discovery
    Parse
    Revalidation
  end

  enum CompileDiagnosticCode
    MissingSource
    CaptureFailure
    BudgetExceeded
    CaptureOwnershipMismatch
    MissingRequire
    RequireCycle
    UnsupportedRequire
    UnknownExternalDependency
    ParserOwnershipMismatch
    ParseFailure
    StaleSnapshot
    DuplicateModuleImport
    PinnedProfileRefusal
    PinnedTargetMismatch
    PinnedRequireRefusal
  end

  class CompileDiagnostic
    getter phase : CompileDiagnosticPhase
    getter code : CompileDiagnosticCode
    getter message : String
    getter unit : SourceUnitKey?
    getter revision : SourceRevision?
    getter range : SourceSpan | RawByteRange | Nil
    getter detail_code : String?

    def initialize(
      @phase : CompileDiagnosticPhase,
      @code : CompileDiagnosticCode,
      @message : String,
      @unit : SourceUnitKey?,
      @revision : SourceRevision?,
      @range : SourceSpan | RawByteRange | Nil = nil,
      detail_code : String? = nil,
    )
      @detail_code = detail_code.try { |value| String.new(value.to_slice) }
      if source_revision = @revision
        source_unit = @unit || raise ArgumentError.new("a revision-owned diagnostic requires a unit")
        raise ArgumentError.new("diagnostic unit and revision unit must match") unless source_revision.unit == source_unit
      elsif @range
        raise ArgumentError.new("a source range requires an owning revision")
      end
      if source_range = @range
        source_revision = @revision.not_nil!
        source_range.validate_for!(source_revision)
      end
    end
  end

  enum LocalRequireResolution
    Pending
    Resolved
    Missing
    Cycle
    UnsupportedPath
    UnknownExternalDependency
    BudgetExceeded
    CaptureFailure
  end

  class LocalRequireEdge
    getter consumer : SourceUnitKey
    getter consumer_revision : SourceRevision
    getter literal : String
    getter source_range : SourceSpan
    getter ordinal : UInt64
    getter target : SourceUnitKey?
    getter resolution : LocalRequireResolution

    def initialize(
      @consumer : SourceUnitKey,
      @consumer_revision : SourceRevision,
      literal : String,
      @source_range : SourceSpan,
      @ordinal : UInt64,
      @target : SourceUnitKey? = nil,
      @resolution : LocalRequireResolution = LocalRequireResolution::Pending,
    )
      @literal = String.new(literal.to_slice)
      raise ArgumentError.new("require edge revision has a different unit") unless @consumer_revision.unit == @consumer
      @source_range.validate_for!(@consumer_revision)
    end

    def with_resolution(target : SourceUnitKey?, resolution : LocalRequireResolution) : LocalRequireEdge
      LocalRequireEdge.new(
        @consumer,
        @consumer_revision,
        @literal,
        @source_range,
        @ordinal,
        target,
        resolution
      )
    end
  end

  enum PinnedRequireEdgeResolution
    Pending
    Resolved
    NotFound
    Refused
    BudgetExceeded
    CaptureFailure
    ExpandedEmpty
  end

  # A separately owned edge inventory for the configured pinned-source route.
  # It is evidence of attempted resolution, not proof that every source was
  # captured or parsed successfully.
  class PinnedRequireEdge
    getter consumer : SourceUnitKey
    getter consumer_revision : SourceRevision
    getter literal : String
    getter source_range : SourceSpan
    getter ordinal : UInt64
    getter origin_root_id : String?
    getter target : SourceUnitKey?
    getter resolution : PinnedRequireEdgeResolution
    getter detail_code : String?

    def initialize(
      @consumer : SourceUnitKey,
      @consumer_revision : SourceRevision,
      literal : String,
      @source_range : SourceSpan,
      @ordinal : UInt64,
      origin_root_id : String? = nil,
      @target : SourceUnitKey? = nil,
      @resolution : PinnedRequireEdgeResolution = PinnedRequireEdgeResolution::Pending,
      detail_code : String? = nil,
    )
      @literal = String.new(literal.to_slice)
      @origin_root_id = origin_root_id.try { |value| String.new(value.to_slice) }
      @detail_code = detail_code.try { |value| String.new(value.to_slice) }
      raise ArgumentError.new("pinned require edge revision has a different unit") unless @consumer_revision.unit == @consumer
      @source_range.validate_for!(@consumer_revision)
    end
  end

  class CapturedUnit
    getter canonical_absolute_path : String
    getter revision : SourceRevision
    getter discovery_ordinal : UInt64
    getter key : SourceUnitKey
    getter byte_count : Int64
    getter content_sha256 : String
    getter language_profile : SourceLanguageProfile

    def initialize(
      canonical_absolute_path : String,
      @revision : SourceRevision,
      @discovery_ordinal : UInt64,
      *,
      @language_profile : SourceLanguageProfile = SourceLanguageProfile::Crystal,
    )
      @canonical_absolute_path = String.new(canonical_absolute_path.to_slice)
      @key = @revision.unit
      bytes = @revision.bytes
      @byte_count = bytes.size.to_i64
      @content_sha256 = Digest::SHA256.hexdigest(bytes)
    end
  end

  class ProjectSourceSnapshot
    getter root : SourceUnitKey
    getter closure_status : SourceClosureStatus
    getter capture_status : SourceCaptureStatus
    getter canonical_project_root : String?

    @units : Hash(SourceUnitKey, CapturedUnit)
    @local_requires : Array(LocalRequireEdge)
    @pinned_requires : Array(PinnedRequireEdge)
    @contains_pinned_sources : Bool

    def initialize(
      @root : SourceUnitKey,
      units : Hash(SourceUnitKey, CapturedUnit),
      local_requires : Array(LocalRequireEdge),
      @closure_status : SourceClosureStatus,
      @capture_status : SourceCaptureStatus,
      pinned_requires : Array(PinnedRequireEdge) = [] of PinnedRequireEdge,
      contains_pinned_sources : Bool = false,
      canonical_project_root : String? = nil,
    )
      @units = units.dup
      @local_requires = local_requires.dup
      @pinned_requires = pinned_requires.dup
      @contains_pinned_sources = contains_pinned_sources || !@pinned_requires.empty? || @closure_status.captured_with_pinned_sources?
      @canonical_project_root = canonical_project_root.try { |path| String.new(path.to_slice) }
    end

    def units : Hash(SourceUnitKey, CapturedUnit)
      @units.dup
    end

    def unit_count : Int32
      @units.size
    end

    def local_requires : Array(LocalRequireEdge)
      @local_requires.dup
    end

    def require_edge_count : Int32
      @local_requires.size + @pinned_requires.size
    end

    def pinned_requires : Array(PinnedRequireEdge)
      @pinned_requires.dup
    end

    def pinned_require_edge_count : Int32
      @pinned_requires.size
    end

    def contains_pinned_sources? : Bool
      @contains_pinned_sources
    end
  end

  class ParsedSourceSnapshot
    getter sources : ProjectSourceSnapshot
    getter readiness : CompileReadiness

    @parses : Hash(SourceUnitKey, ParseResult)
    @diagnostics : Array(CompileDiagnostic)

    def initialize(
      @sources : ProjectSourceSnapshot,
      parses : Hash(SourceUnitKey, ParseResult),
      diagnostics : Array(CompileDiagnostic),
      @readiness : CompileReadiness,
    )
      @parses = parses.dup
      @diagnostics = diagnostics.dup
    end

    def parses : Hash(SourceUnitKey, ParseResult)
      @parses.dup
    end

    def parse_count : Int32
      @parses.size
    end

    # Consumers use this after validating the exact root and source closure.
    # A single library with an export also needs file-scoped resolution.
    def adamas_modules? : Bool
      tree = @parses[@sources.root]?.try(&.tree)
      !!tree && tree.language_profile.experimental_adamas? && (@sources.unit_count > 1 || tree.has_module_exports?)
    end

    def diagnostics : Array(CompileDiagnostic)
      @diagnostics.dup
    end

    def diagnostic_count : Int32
      @diagnostics.size
    end
  end

  abstract class SingleUnitParserPort
    abstract def parse(revision : SourceRevision, budget : ParseBudget) : ParseResult

    # Revision-only ports produce Crystal results. Capture checks the profile
    # before publishing the parse or discovering requires from its tree.
    def parse_unit(unit : CapturedUnit, budget : ParseBudget) : ParseResult
      parse(unit.revision, budget)
    end
  end
end
