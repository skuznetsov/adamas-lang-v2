module AdamasV2
  enum NominalKind
    Root
    Module
    Class
    Struct
    Enum
  end

  enum NominalLookupMode
    DeclarationPrefixRegistration
    ExactDirectNamespace
    TypeContext
  end

  enum NominalRegistrationError
    KindConflict
    GenericHeaderConflict
  end

  enum NominalUnknownReason
    OrdinaryTypeLookupNotImplemented
    UnresolvedRegistration
    PrefixMayResolveOutsideCapturedUnit
    ImplicitSemanticParentLookup
    RequiredUnitNotCaptured
    VisibilitySemanticsNotModeled
    EnumBaseCompatibilityNotModeled
    ClassShapeCompatibilityNotModeled
    GenericHeaderCompatibilityNotClosed
    DeclarationPrefixRegistrationIsInternal
  end

  enum NominalEventState
    Registered
    UnresolvedParent
    CompatibilityUnknown
  end

  enum NominalPathErrorCode
    ForeignPathReference
    ForeignNamespaceHandle
    InvalidNamespaceHandle
    MissingPathReference
    UnsupportedLookupMode
  end

  # A slot key deliberately contains neither kind nor generic-header shape.
  struct NominalSlotKey
    getter parent_slot_id : Int64
    getter terminal_identifier : String

    def initialize(@parent_slot_id : Int64, @terminal_identifier : String)
    end

    def ==(other : self) : Bool
      @parent_slot_id == other.@parent_slot_id && @terminal_identifier == other.@terminal_identifier
    end

    def hash(hasher)
      @parent_slot_id.hash(hasher)
      @terminal_identifier.hash(hasher)
    end
  end

  class NominalSnapshotIdentity
  end

  # Carries a slot number together with the snapshot that owns it. Passing this
  # value to another snapshot's query is rejected even when the local numbers
  # happen to match.
  struct NominalNamespaceRef
    getter id : Int64

    @snapshot_identity : NominalSnapshotIdentity

    def initialize(@snapshot_identity : NominalSnapshotIdentity, @id : Int64)
    end

    def owned_by?(identity : NominalSnapshotIdentity) : Bool
      @snapshot_identity.same?(identity)
    end
  end

  class NominalGenericHeader
    getter source_ref : NodeRef
    @type_parameter_names : Array(String)

    def initialize(@source_ref : NodeRef, names : Array(String))
      @type_parameter_names = names.dup
    end

    def type_parameter_names : Array(String)
      @type_parameter_names.dup
    end
  end

  class NominalContribution
    getter source_revision : SourceRevision
    getter arena_id : ArenaId
    getter node_ref : NodeRef
    getter name_path_ref : NodeRef
    getter span : SourceSpan
    getter event_ordinal : Int32

    def initialize(
      @source_revision : SourceRevision,
      @arena_id : ArenaId,
      @node_ref : NodeRef,
      @name_path_ref : NodeRef,
      @span : SourceSpan,
      @event_ordinal : Int32,
    )
    end

    def source_revision_id
      @source_revision.id
    end
  end

  class NominalSlotView
    getter id : Int64
    getter parent_slot_id : Int64?
    getter name : String
    getter kind : NominalKind
    # Nil means this capture has no observed explicit header; it does not prove
    # that the compiler's ambient slot is non-generic.
    getter generic_header : NominalGenericHeader?
    getter namespace_ref : NominalNamespaceRef

    @contributions : Array(NominalContribution)

    def initialize(
      @id : Int64,
      @parent_slot_id : Int64?,
      @name : String,
      @kind : NominalKind,
      @generic_header : NominalGenericHeader?,
      contributions : Array(NominalContribution),
      @namespace_ref : NominalNamespaceRef,
    )
      @contributions = contributions.dup
    end

    def contributions : Array(NominalContribution)
      @contributions.dup
    end

    def contribution_count : Int32
      @contributions.size
    end
  end

  class NominalUncertaintyFootprint
    getter parent_slot_id : Int64?
    getter source_node_ref : NodeRef?
    getter reason : NominalUnknownReason
    getter all_names : Bool
    @candidate_names : Array(String)

    def initialize(@parent_slot_id : Int64?, names : Array(String), @reason : NominalUnknownReason, @source_node_ref : NodeRef?, @all_names : Bool = false)
      @candidate_names = names.uniq
    end

    def candidate_names : Array(String)
      @candidate_names.dup
    end

    def could_affect?(parent_slot_id : Int64, name : String) : Bool
      (!@parent_slot_id || @parent_slot_id == parent_slot_id) && (@all_names || @candidate_names.includes?(name))
    end
  end

  abstract class NominalScopeClosure
  end

  class NominalScopeClosed < NominalScopeClosure
    getter namespace_ref : NominalNamespaceRef

    def initialize(@namespace_ref : NominalNamespaceRef)
    end
  end

  class NominalScopeOpen < NominalScopeClosure
    getter namespace_ref : NominalNamespaceRef
    @footprints : Array(NominalUncertaintyFootprint)

    def initialize(@namespace_ref : NominalNamespaceRef, footprints : Array(NominalUncertaintyFootprint))
      @footprints = footprints.dup
    end

    def footprints : Array(NominalUncertaintyFootprint)
      @footprints.dup
    end
  end

  class NominalIndexEvent
    getter source_node_ref : NodeRef
    getter event_ordinal : Int32
    getter state : NominalEventState
    getter slot_id : Int64?
    @path_segment_refs : Array(NodeRef)
    @footprints : Array(NominalUncertaintyFootprint)

    def initialize(
      @source_node_ref : NodeRef,
      @event_ordinal : Int32,
      @state : NominalEventState,
      @slot_id : Int64?,
      path_segment_refs : Array(NodeRef),
      footprints : Array(NominalUncertaintyFootprint),
    )
      @path_segment_refs = path_segment_refs.dup
      @footprints = footprints.dup
    end

    def unresolved_parent? : Bool
      @state.unresolved_parent?
    end

    def path_segment_refs : Array(NodeRef)
      @path_segment_refs.dup
    end

    def footprints : Array(NominalUncertaintyFootprint)
      @footprints.dup
    end

    def footprint_count : Int32
      @footprints.size
    end
  end

  abstract class NominalPathQueryResult
  end

  class NominalPathFound < NominalPathQueryResult
    getter slot : NominalSlotView
    getter snapshot_id : NominalSnapshotIdentity

    def initialize(@slot : NominalSlotView, @snapshot_id : NominalSnapshotIdentity)
    end
  end

  class NominalPathAbsentWithinCapturedUnit < NominalPathQueryResult
    getter namespace_ref : NominalNamespaceRef
    getter snapshot_id : NominalSnapshotIdentity
    @queried_names : Array(String)

    def initialize(@namespace_ref : NominalNamespaceRef, names : Array(String), @snapshot_id : NominalSnapshotIdentity)
      @queried_names = names.dup
    end

    def queried_names : Array(String)
      @queried_names.dup
    end
  end

  class NominalPathUnknown < NominalPathQueryResult
    getter snapshot_id : NominalSnapshotIdentity
    @reasons : Array(NominalUnknownReason)
    @observed_candidates : Array(NominalSlotView)
    @event_node_refs : Array(NodeRef)

    def initialize(
      @snapshot_id : NominalSnapshotIdentity,
      reasons : Array(NominalUnknownReason),
      candidates : Array(NominalSlotView) = [] of NominalSlotView,
      event_refs : Array(NodeRef) = [] of NodeRef,
    )
      @reasons = reasons.uniq
      @observed_candidates = candidates.dup
      @event_node_refs = event_refs.uniq
    end

    def reasons : Array(NominalUnknownReason)
      @reasons.dup
    end

    def observed_candidates : Array(NominalSlotView)
      @observed_candidates.dup
    end

    def event_node_refs : Array(NodeRef)
      @event_node_refs.dup
    end
  end

  class NominalPathError < NominalPathQueryResult
    getter snapshot_id : NominalSnapshotIdentity
    getter code : NominalPathErrorCode
    getter message : String

    def initialize(@snapshot_id : NominalSnapshotIdentity, @code : NominalPathErrorCode, @message : String)
    end
  end

  abstract class NominalIndexBuildResult
  end

  class NominalIndexIndexed < NominalIndexBuildResult
    getter index : NominalIndexSnapshot

    def initialize(@index : NominalIndexSnapshot)
    end
  end

  class NominalIndexUnavailable < NominalIndexBuildResult
    getter parse_status : ParseStatus
    getter issue : ParseIssue?
    getter index : NominalIndexSnapshot?
    getter reason : String

    def initialize(@parse_status : ParseStatus, @issue : ParseIssue?, @reason : String)
      @index = nil
    end
  end

  class NominalRegistrationDiagnostic
    getter code : NominalRegistrationError
    getter reserved_slot_key : NominalSlotKey
    getter message : String
    getter first_source_ref : NodeRef
    getter rejected_source_ref : NodeRef

    def initialize(@code : NominalRegistrationError, @reserved_slot_key : NominalSlotKey, @message : String, @first_source_ref : NodeRef, @rejected_source_ref : NodeRef)
    end
  end

  class NominalIndexRejected < NominalIndexBuildResult
    @diagnostics : Array(NominalRegistrationDiagnostic)

    def initialize(diagnostics : Array(NominalRegistrationDiagnostic))
      @diagnostics = diagnostics.dup
    end

    def diagnostics : Array(NominalRegistrationDiagnostic)
      @diagnostics.dup
    end
  end
end
