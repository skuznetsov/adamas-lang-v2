module AdamasV2
  enum ProjectNominalLookupMode
    NominalPath
    TypeContext
  end

  enum ProjectNominalUnavailableReason
    NotReady
    UnsupportedProfile
    BudgetExceeded
  end

  enum ProjectNominalPathErrorCode
    ForeignNodeReference
    MismatchedRevision
    MissingNode
    NotPath
    ForeignNamespace
    InvalidNamespace
    UnsupportedMode
  end

  struct ProjectNominalIndexBudget
    getter max_units : Int32
    getter max_nodes : Int64
    getter max_require_edges : Int64
    getter max_events : Int64
    getter max_unit_depth : Int32
    getter max_ast_depth : Int32
    getter max_total_source_bytes : Int64

    def initialize(
      *,
      @max_units : Int32,
      @max_nodes : Int64,
      @max_require_edges : Int64,
      @max_events : Int64,
      @max_unit_depth : Int32,
      @max_ast_depth : Int32,
      @max_total_source_bytes : Int64,
    )
      if @max_units <= 0 || @max_nodes <= 0 || @max_require_edges <= 0 ||
         @max_events <= 0 || @max_unit_depth <= 0 || @max_ast_depth <= 0 ||
         @max_total_source_bytes <= 0
        raise ArgumentError.new("project nominal-index budgets must be positive")
      end
    end
  end

  # A source-local node reference qualified by its immutable unit owner.
  # NodeRef already carries ArenaId; the additional fields prevent a caller
  # from presenting that arena through a different project unit/revision.
  struct ProjectNominalNodeRef
    getter unit_key : SourceUnitKey
    getter source_revision : SourceRevision
    getter arena_id : ArenaId
    getter node_ref : NodeRef

    def initialize(@unit_key : SourceUnitKey, @source_revision : SourceRevision, @arena_id : ArenaId, @node_ref : NodeRef)
    end

    def ==(other : self) : Bool
      return false unless exact_source_revision?(@source_revision) && exact_source_revision?(other.@source_revision)
      @unit_key == other.@unit_key && @source_revision.id == other.@source_revision.id &&
        @arena_id == other.@arena_id && @node_ref == other.@node_ref
    end

    def hash(hasher)
      raise ArgumentError.new("project node reference requires an exact SourceRevision") unless exact_source_revision?(@source_revision)
      @unit_key.hash(hasher)
      @source_revision.id.hash(hasher)
      @arena_id.hash(hasher)
      @node_ref.hash(hasher)
    end

    def exact_source_revision? : Bool
      @source_revision.class == SourceRevision
    end

    private def exact_source_revision?(revision : SourceRevision) : Bool
      revision.class == SourceRevision
    end
  end

  class ProjectNominalSnapshotIdentity
  end

  struct ProjectNominalNamespaceRef
    getter id : Int64
    @snapshot_identity : ProjectNominalSnapshotIdentity

    def initialize(@snapshot_identity : ProjectNominalSnapshotIdentity, @id : Int64)
    end

    def owned_by?(identity : ProjectNominalSnapshotIdentity) : Bool
      @snapshot_identity.same?(identity)
    end
  end

  class ProjectNominalGenericHeader
    getter source_ref : ProjectNominalNodeRef
    @type_parameter_names : Array(String)

    def initialize(@source_ref : ProjectNominalNodeRef, names : Array(String))
      @type_parameter_names = names.dup
    end

    def type_parameter_names : Array(String)
      @type_parameter_names.dup
    end
  end

  class ProjectNominalContribution
    getter declaration_ref : ProjectNominalNodeRef
    getter name_path_ref : ProjectNominalNodeRef
    getter span : SourceSpan
    getter event_ordinal : Int32
    getter project_event_ordinal : Int64

    def initialize(
      @declaration_ref : ProjectNominalNodeRef,
      @name_path_ref : ProjectNominalNodeRef,
      @span : SourceSpan,
      @event_ordinal : Int32,
      @project_event_ordinal : Int64,
    )
    end

    def node_ref : NodeRef
      @declaration_ref.node_ref
    end

    def source_revision : SourceRevision
      @declaration_ref.source_revision
    end
  end

  class ProjectNominalIndexEvent
    getter source_ref : ProjectNominalNodeRef
    getter source_event_ordinal : Int32
    getter project_event_ordinal : Int64
    getter state : NominalEventState
    getter slot_id : Int64?
    @path_segment_refs : Array(ProjectNominalNodeRef)

    def initialize(
      @source_ref : ProjectNominalNodeRef,
      @source_event_ordinal : Int32,
      @project_event_ordinal : Int64,
      @state : NominalEventState,
      @slot_id : Int64?,
      path_segment_refs : Array(ProjectNominalNodeRef),
    )
      @path_segment_refs = path_segment_refs.dup
    end

    def path_segment_refs : Array(ProjectNominalNodeRef)
      @path_segment_refs.dup
    end
  end

  class ProjectNominalUncertaintyFootprint
    getter parent_slot_id : Int64?
    getter reason : NominalUnknownReason
    getter source_ref : ProjectNominalNodeRef?
    getter all_names : Bool
    @candidate_names : Array(String)

    def initialize(
      @parent_slot_id : Int64?,
      names : Array(String),
      @reason : NominalUnknownReason,
      @source_ref : ProjectNominalNodeRef?,
      @all_names : Bool = false,
    )
      @candidate_names = names.dup
    end

    def candidate_names : Array(String)
      @candidate_names.dup
    end

    def could_affect?(parent_slot_id : Int64, name : String) : Bool
      (!@parent_slot_id || @parent_slot_id == parent_slot_id) && (@all_names || @candidate_names.includes?(name))
    end
  end

  class ProjectNominalSlotView
    getter id : Int64
    getter parent_slot_id : Int64?
    getter name : String
    getter kind : NominalKind
    getter is_abstract : Bool
    getter generic_header : ProjectNominalGenericHeader?
    getter namespace_ref : ProjectNominalNamespaceRef
    @contributions : Array(ProjectNominalContribution)

    def initialize(
      @id : Int64,
      @parent_slot_id : Int64?,
      @name : String,
      @kind : NominalKind,
      @is_abstract : Bool,
      @generic_header : ProjectNominalGenericHeader?,
      contributions : Array(ProjectNominalContribution),
      @namespace_ref : ProjectNominalNamespaceRef,
    )
      @contributions = contributions.dup
    end

    def contributions : Array(ProjectNominalContribution)
      @contributions.dup
    end

    def contribution_count : Int32
      @contributions.size
    end
  end

  class ProjectNominalRegistrationDiagnostic
    getter code : NominalRegistrationError
    getter message : String
    getter first_source_ref : ProjectNominalNodeRef
    getter rejected_source_ref : ProjectNominalNodeRef
    getter first_span : SourceSpan
    getter rejected_span : SourceSpan

    def initialize(
      @code : NominalRegistrationError,
      @message : String,
      @first_source_ref : ProjectNominalNodeRef,
      @rejected_source_ref : ProjectNominalNodeRef,
      @first_span : SourceSpan,
      @rejected_span : SourceSpan,
    )
    end
  end

  class ProjectNominalInputDiagnostic
    getter code : String
    getter message : String
    getter unit_key : SourceUnitKey?
    getter source_revision : SourceRevision?
    getter span : SourceSpan?

    def initialize(@code : String, @message : String, @unit_key : SourceUnitKey? = nil, @source_revision : SourceRevision? = nil, @span : SourceSpan? = nil)
      if revision = @source_revision
        raise ArgumentError.new("project diagnostic unit/revision mismatch") unless @unit_key == revision.unit
        @span.try(&.validate_for!(revision))
      elsif @span
        raise ArgumentError.new("project diagnostic span requires a source revision")
      end
    end
  end

  abstract class ProjectNominalPathResult
  end

  class ProjectNominalPathFound < ProjectNominalPathResult
    getter slot : ProjectNominalSlotView
    getter snapshot_id : ProjectNominalSnapshotIdentity

    def initialize(@slot : ProjectNominalSlotView, @snapshot_id : ProjectNominalSnapshotIdentity)
    end
  end

  class ProjectNominalPathAbsentWithinCapturedProjectInventory < ProjectNominalPathResult
    getter namespace_ref : ProjectNominalNamespaceRef
    getter snapshot_id : ProjectNominalSnapshotIdentity
    @queried_names : Array(String)

    def initialize(@namespace_ref : ProjectNominalNamespaceRef, names : Array(String), @snapshot_id : ProjectNominalSnapshotIdentity)
      @queried_names = names.dup
    end

    def queried_names : Array(String)
      @queried_names.dup
    end
  end

  class ProjectNominalPathUnknown < ProjectNominalPathResult
    getter snapshot_id : ProjectNominalSnapshotIdentity
    @reasons : Array(NominalUnknownReason)
    @source_refs : Array(ProjectNominalNodeRef)

    def initialize(@snapshot_id : ProjectNominalSnapshotIdentity, reasons : Array(NominalUnknownReason), source_refs : Array(ProjectNominalNodeRef) = [] of ProjectNominalNodeRef)
      @reasons = reasons.uniq
      @source_refs = source_refs.uniq
    end

    def reasons : Array(NominalUnknownReason)
      @reasons.dup
    end

    def source_refs : Array(ProjectNominalNodeRef)
      @source_refs.dup
    end
  end

  class ProjectNominalPathInvalidReference < ProjectNominalPathResult
    getter snapshot_id : ProjectNominalSnapshotIdentity
    getter code : ProjectNominalPathErrorCode
    getter message : String

    def initialize(@snapshot_id : ProjectNominalSnapshotIdentity, @code : ProjectNominalPathErrorCode, @message : String)
    end
  end

  abstract class ProjectNominalIndexBuildResult
  end

  class ProjectNominalIndexed < ProjectNominalIndexBuildResult
    getter snapshot : ProjectNominalIndexSnapshot

    def initialize(@snapshot : ProjectNominalIndexSnapshot)
    end
  end

  class ProjectNominalUnavailable < ProjectNominalIndexBuildResult
    getter reason : ProjectNominalUnavailableReason
    getter message : String

    def initialize(@reason : ProjectNominalUnavailableReason, @message : String)
    end
  end

  class ProjectNominalRejected < ProjectNominalIndexBuildResult
    @diagnostics : Array(ProjectNominalInputDiagnostic | ProjectNominalRegistrationDiagnostic)

    def initialize(diagnostics : Array(ProjectNominalInputDiagnostic | ProjectNominalRegistrationDiagnostic))
      @diagnostics = diagnostics.dup
    end

    def diagnostics : Array(ProjectNominalInputDiagnostic | ProjectNominalRegistrationDiagnostic)
      @diagnostics.dup
    end
  end
end
