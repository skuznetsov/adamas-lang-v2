module AdamasV2
  # The bounded scalar identities reused by the first exact-call profile.
  # These are not inferred from call arguments; they are explicit demand inputs.
  enum ProjectCallableScalarType
    Int32
    Bool
  end

  enum ProjectCallableUnknownReason
    TargetHookNotProven
    OtherDeclarationBarrier
    UnsupportedCallShape
    UnsupportedOwnerProfile
    MissingMethodNameWitness
    UnsupportedCandidate
    UnsupportedTypeIdentity
  end

  enum ProjectCallableInvalidReferenceReason
    ForeignOrStaleCallHandle
  end

  abstract class ProjectCallableLookupResult
  end

  class ProjectCallableLookupFound < ProjectCallableLookupResult
    getter declaration : ProjectHirNodeHandle
    getter signature : ProjectHirNodeHandle
    getter owner_namespace : ProjectNominalNamespaceRef
    # A declaration may omit its result annotation. This remains nil until the
    # native consumer checks the exact body; the semantic index never guesses.
    getter result_type : ProjectCallableScalarType?
    getter source_capture_event_ordinal : Int32
    getter project_source_capture_event_ordinal : Int64
    @argument_types : Array(ProjectCallableScalarType)

    def initialize(
      @declaration : ProjectHirNodeHandle,
      @signature : ProjectHirNodeHandle,
      @owner_namespace : ProjectNominalNamespaceRef,
      argument_types : Array(ProjectCallableScalarType),
      @result_type : ProjectCallableScalarType?,
      @source_capture_event_ordinal : Int32,
      @project_source_capture_event_ordinal : Int64,
    )
      @argument_types = argument_types.dup
    end

    def argument_types : Array(ProjectCallableScalarType)
      @argument_types.dup
    end
  end

  class ProjectCallableLookupAbsent < ProjectCallableLookupResult
    getter owner_namespace : ProjectNominalNamespaceRef
    getter known_candidate_count : Int32
    @method_name : String

    def initialize(@owner_namespace : ProjectNominalNamespaceRef, method_name : String, @known_candidate_count : Int32)
      @method_name = String.new(method_name.to_slice)
    end

    def method_name : String
      String.new(@method_name.to_slice)
    end
  end

  class ProjectCallableLookupUnknown < ProjectCallableLookupResult
    getter reason : ProjectCallableUnknownReason
    @barriers : Array(ProjectHirNodeHandle)

    def initialize(@reason : ProjectCallableUnknownReason, barriers : Array(ProjectHirNodeHandle) = [] of ProjectHirNodeHandle)
      @barriers = barriers.dup
    end

    def barriers : Array(ProjectHirNodeHandle)
      @barriers.dup
    end
  end

  class ProjectCallableLookupInvalidReference < ProjectCallableLookupResult
    getter reason : ProjectCallableInvalidReferenceReason

    def initialize(@reason : ProjectCallableInvalidReferenceReason)
    end
  end
end
