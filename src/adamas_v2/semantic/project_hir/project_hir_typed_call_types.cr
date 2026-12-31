module AdamasV2
  enum ProjectHirPrimitiveType
    Int32
    Bool
    UInt8
  end

  # A type key describes identity. The local matcher validates its source
  # ownership separately from the narrower scalar body-checking profile.
  abstract class ProjectHirTypeKey
    abstract def ==(other : ProjectHirTypeKey) : Bool
    abstract def hash(hasher)

    def self.supported?(key : ProjectHirTypeKey) : Bool
      # Only the original two primitive kinds have cold body/instance authority.
      return true if key.class == ProjectHirForallTypeVariableKey
      return false unless key.is_a?(ProjectHirPrimitiveTypeKey) && key.class == ProjectHirPrimitiveTypeKey
      key.kind.in?(ProjectHirPrimitiveType::Int32, ProjectHirPrimitiveType::Bool)
    end
  end

  class ProjectHirPrimitiveTypeKey < ProjectHirTypeKey
    getter kind : ProjectHirPrimitiveType

    def initialize(@kind : ProjectHirPrimitiveType)
    end

    def to_s(io : IO) : Nil
      @kind.to_s(io)
    end

    def ==(other : ProjectHirTypeKey) : Bool
      other.class == ProjectHirPrimitiveTypeKey && @kind == other.as?(ProjectHirPrimitiveTypeKey).not_nil!.@kind
    end

    def hash(hasher)
      self.class.hash(hasher)
      @kind.hash(hasher)
    end
  end

  # A forall variable is owned by the exact source declaration and its
  # zero-based position. Spelling is deliberately absent from equality.
  class ProjectHirForallTypeVariableKey < ProjectHirTypeKey
    getter declaration_ref : ProjectNominalNodeRef
    getter position : Int32

    def initialize(@declaration_ref : ProjectNominalNodeRef, @position : Int32)
      raise ArgumentError.new("forall type-variable position must be nonnegative") if @position < 0
    end

    def ==(other : ProjectHirTypeKey) : Bool
      other.class == ProjectHirForallTypeVariableKey &&
        @declaration_ref == other.as?(ProjectHirForallTypeVariableKey).not_nil!.@declaration_ref &&
        @position == other.as?(ProjectHirForallTypeVariableKey).not_nil!.@position
    end

    def hash(hasher)
      self.class.hash(hasher)
      @declaration_ref.hash(hasher)
      @position.hash(hasher)
    end
  end

  class ProjectHirTypeBinding
    getter parameter : ProjectHirForallTypeVariableKey
    getter argument : ProjectHirTypeKey

    def initialize(@parameter : ProjectHirForallTypeVariableKey, @argument : ProjectHirTypeKey)
      raise ArgumentError.new("type binding parameter has an unsupported class") unless @parameter.class == ProjectHirForallTypeVariableKey
      unless ProjectHirTypeKey.supported?(@argument) ||
             (@argument.class == ProjectHirPrimitiveTypeKey && @argument.as?(ProjectHirPrimitiveTypeKey).try(&.kind.u_int8?)) ||
             @argument.class == ProjectHirSourceRootTypeKey || @argument.class == ProjectHirApplicationTypeKey ||
             @argument.class == ProjectHirStaticArrayTypeKey
        raise ArgumentError.new("type binding argument has an unsupported class")
      end
    end

    def ==(other : self) : Bool
      @parameter == other.@parameter && @argument == other.@argument
    end

    def hash(hasher)
      @parameter.hash(hasher)
      @argument.hash(hasher)
    end
  end

  abstract class ProjectHirNormalizedValueKey
    abstract def value_type : ProjectHirPrimitiveType
    abstract def ==(other : ProjectHirNormalizedValueKey) : Bool
    abstract def hash(hasher)
  end

  class ProjectHirInt32ValueKey < ProjectHirNormalizedValueKey
    getter value : Int32

    def initialize(@value : Int32)
    end

    def value_type : ProjectHirPrimitiveType
      ProjectHirPrimitiveType::Int32
    end

    def ==(other : ProjectHirNormalizedValueKey) : Bool
      other.class == ProjectHirInt32ValueKey && @value == other.as?(ProjectHirInt32ValueKey).not_nil!.@value
    end

    def hash(hasher)
      self.class.hash(hasher)
      @value.hash(hasher)
    end
  end

  class ProjectHirBoolValueKey < ProjectHirNormalizedValueKey
    getter value : Bool

    def initialize(@value : Bool)
    end

    def value_type : ProjectHirPrimitiveType
      ProjectHirPrimitiveType::Bool
    end

    def ==(other : ProjectHirNormalizedValueKey) : Bool
      other.class == ProjectHirBoolValueKey && @value == other.as?(ProjectHirBoolValueKey).not_nil!.@value
    end

    def hash(hasher)
      self.class.hash(hasher)
      @value.hash(hasher)
    end
  end

  class ProjectHirValueBinding
    getter position : Int32
    getter value : ProjectHirNormalizedValueKey

    def initialize(@position : Int32, @value : ProjectHirNormalizedValueKey)
      raise ArgumentError.new("value binding position must be nonnegative") if @position < 0
      unless @value.class == ProjectHirInt32ValueKey || @value.class == ProjectHirBoolValueKey
        raise ArgumentError.new("value binding has an unsupported normalized value")
      end
    end

    def ==(other : self) : Bool
      @position == other.@position && @value == other.@value
    end

    def hash(hasher)
      @position.hash(hasher)
      @value.hash(hasher)
    end
  end

  # The first cold-call profile admits positional arguments only. Other
  # Crystal binding forms must remain Unknown before a method key is built.
  class ProjectHirFormalArgumentMapping
    getter formal_position : Int32
    getter actual_argument_index : Int32

    def initialize(@formal_position : Int32, @actual_argument_index : Int32)
      raise ArgumentError.new("formal argument position must be nonnegative") if @formal_position < 0
      raise ArgumentError.new("actual argument index must be nonnegative") if @actual_argument_index < 0
    end

    def ==(other : self) : Bool
      @formal_position == other.@formal_position && @actual_argument_index == other.@actual_argument_index
    end

    def hash(hasher)
      @formal_position.hash(hasher)
      @actual_argument_index.hash(hasher)
    end
  end

  enum ProjectHirBlockContractKind
    NoBlock
  end

  # Block-bearing calls are not admitted yet; the explicit field prevents a
  # later key from silently omitting block semantics.
  class ProjectHirBlockContractKey
    getter kind : ProjectHirBlockContractKind

    def initialize(@kind : ProjectHirBlockContractKind)
    end

    def ==(other : self) : Bool
      @kind == other.@kind
    end

    def hash(hasher)
      @kind.hash(hasher)
    end
  end

  # The initial profile is fixed by its version and language-version identity.
  # Any semantic option not represented by this key blocks key construction.
  class ProjectHirSemanticOptionsKey
    @profile_id : String
    @language_version : String

    def initialize(profile_id : String, language_version : String)
      raise ArgumentError.new("semantic profile id must be nonempty") if profile_id.empty?
      raise ArgumentError.new("semantic language version must be nonempty") if language_version.empty?
      @profile_id = String.new(profile_id.to_slice)
      @language_version = String.new(language_version.to_slice)
    end

    def profile_id : String
      String.new(@profile_id.to_slice)
    end

    def language_version : String
      String.new(@language_version.to_slice)
    end

    def ==(other : self) : Bool
      @profile_id == other.@profile_id && @language_version == other.@language_version
    end

    def hash(hasher)
      @profile_id.hash(hasher)
      @language_version.hash(hasher)
    end
  end

  # A snapshot-local key for one provisional body context. `method_declaration_ref`
  # includes revision and arena identity, so this is intentionally not the
  # cross-run DeclKey/MethodInstanceKey described by SEMANTIC_SDD.md. It is
  # safe only inside its exact HIR snapshot and must never back a cross-run cache.
  class ProjectHirProvisionalMethodInstanceKey
    getter method_declaration_ref : ProjectNominalNodeRef
    getter substituted_receiver_type : ProjectHirTypeKey?
    getter block_contract : ProjectHirBlockContractKey
    getter semantic_options : ProjectHirSemanticOptionsKey

    @type_bindings : Array(ProjectHirTypeBinding)
    @value_bindings : Array(ProjectHirValueBinding)
    @formal_argument_mapping : Array(ProjectHirFormalArgumentMapping)
    @argument_type_keys : Array(ProjectHirTypeKey)

    def initialize(
      @method_declaration_ref : ProjectNominalNodeRef,
      @substituted_receiver_type : ProjectHirTypeKey?,
      type_bindings : Array(ProjectHirTypeBinding),
      value_bindings : Array(ProjectHirValueBinding),
      formal_argument_mapping : Array(ProjectHirFormalArgumentMapping),
      argument_type_keys : Array(ProjectHirTypeKey),
      @block_contract : ProjectHirBlockContractKey,
      @semantic_options : ProjectHirSemanticOptionsKey,
    )
      raise ArgumentError.new("receiver type key has an unsupported class") if @substituted_receiver_type && !ProjectHirTypeKey.supported?(@substituted_receiver_type.not_nil!)
      raise ArgumentError.new("block contract has an unsupported class") unless @block_contract.class == ProjectHirBlockContractKey
      raise ArgumentError.new("semantic options key has an unsupported class") unless @semantic_options.class == ProjectHirSemanticOptionsKey
      unless argument_type_keys.all? { |key| ProjectHirTypeKey.supported?(key) }
        raise ArgumentError.new("method argument type key has an unsupported class")
      end

      @type_bindings = type_bindings.dup
      @value_bindings = value_bindings.dup
      @formal_argument_mapping = formal_argument_mapping.dup
      @argument_type_keys = argument_type_keys.map { |key| key.as(ProjectHirTypeKey) }
      @type_bindings.each do |binding|
        unless ProjectHirTypeKey.supported?(binding.argument)
          raise ArgumentError.new("method type binding has an unsupported argument class")
        end
        unless binding.parameter.declaration_ref == @method_declaration_ref
          raise ArgumentError.new("type binding parameter belongs to another declaration")
        end
      end
      validate_positions!(@type_bindings.map { |binding| binding.parameter.position }, "type binding")
      validate_positions!(@value_bindings.map(&.position), "value binding")
      validate_positions!(@formal_argument_mapping.map(&.formal_position), "formal argument mapping")
      @formal_argument_mapping.each do |binding|
        raise ArgumentError.new("formal mapping references a missing actual argument") if binding.actual_argument_index >= @argument_type_keys.size
      end
    end

    def type_bindings : Array(ProjectHirTypeBinding)
      @type_bindings.dup
    end

    def value_bindings : Array(ProjectHirValueBinding)
      @value_bindings.dup
    end

    def formal_argument_mapping : Array(ProjectHirFormalArgumentMapping)
      @formal_argument_mapping.dup
    end

    def argument_type_keys : Array(ProjectHirTypeKey)
      @argument_type_keys.dup
    end

    def ==(other : self) : Bool
      @method_declaration_ref == other.@method_declaration_ref &&
        @substituted_receiver_type == other.@substituted_receiver_type &&
        @type_bindings == other.@type_bindings &&
        @value_bindings == other.@value_bindings &&
        @formal_argument_mapping == other.@formal_argument_mapping &&
        @argument_type_keys == other.@argument_type_keys &&
        @block_contract == other.@block_contract &&
        @semantic_options == other.@semantic_options
    end

    def hash(hasher)
      @method_declaration_ref.hash(hasher)
      @substituted_receiver_type.hash(hasher)
      @type_bindings.hash(hasher)
      @value_bindings.hash(hasher)
      @formal_argument_mapping.hash(hasher)
      @argument_type_keys.hash(hasher)
      @block_contract.hash(hasher)
      @semantic_options.hash(hasher)
    end

    private def validate_positions!(positions : Array(Int32), label : String) : Nil
      previous = -1
      positions.each do |position|
        raise ArgumentError.new("#{label} positions must be unique and ordered") if position <= previous
        previous = position
      end
    end
  end

  # Candidate coverage is dependency evidence, never part of semantic instance
  # identity. These source refs are revalidated by the future demand owner.
  class ProjectHirCandidateSetDependency
    getter call_site_ref : ProjectNominalNodeRef
    getter coverage_state : ProjectDeclarationCoverageState
    @candidate_declaration_refs : Array(ProjectNominalNodeRef)
    @unknown_barrier_refs : Array(ProjectNominalNodeRef)

    def initialize(
      @call_site_ref : ProjectNominalNodeRef,
      @coverage_state : ProjectDeclarationCoverageState,
      candidate_declaration_refs : Array(ProjectNominalNodeRef),
      unknown_barrier_refs : Array(ProjectNominalNodeRef),
    )
      raise ArgumentError.new("complete candidate coverage cannot retain Unknown barriers") if @coverage_state.complete? && !unknown_barrier_refs.empty?
      raise ArgumentError.new("partial candidate coverage requires an Unknown barrier") if @coverage_state.partial? && unknown_barrier_refs.empty?
      @candidate_declaration_refs = candidate_declaration_refs.dup
      @unknown_barrier_refs = unknown_barrier_refs.dup
    end

    def candidate_declaration_refs : Array(ProjectNominalNodeRef)
      @candidate_declaration_refs.dup
    end

    def unknown_barrier_refs : Array(ProjectNominalNodeRef)
      @unknown_barrier_refs.dup
    end
  end

  class ProjectHirNestedCallDependency
    getter call_ref : ProjectNominalNodeRef
    getter target : ProjectHirProvisionalMethodInstanceKey

    def initialize(@call_ref : ProjectNominalNodeRef, @target : ProjectHirProvisionalMethodInstanceKey)
      raise ArgumentError.new("nested-call dependency key has an unsupported class") unless @target.class == ProjectHirProvisionalMethodInstanceKey
    end
  end

  # A body can discover a source-owned nested call before formal matching has
  # selected its target instance. Keep that request distinct from the resolved
  # dependency above; the demand owner must authenticate the site in its index.
  class ProjectHirPendingNestedCallRequest
    getter call_site : ProjectDeclarationCallSite
    getter call_ref : ProjectNominalNodeRef

    getter symbolic_application : ProjectHirFormalApplicable?
    getter enclosing_instance : ProjectHirProvisionalMethodInstanceKey?

    def initialize(
      @call_site : ProjectDeclarationCallSite,
      @symbolic_application : ProjectHirFormalApplicable? = nil,
      @enclosing_instance : ProjectHirProvisionalMethodInstanceKey? = nil,
    )
      raise ArgumentError.new("pending nested-call request requires an exact source call site") unless @call_site.class == ProjectDeclarationCallSite
      application = @symbolic_application
      instance = @enclosing_instance
      if application || instance
        unless application && instance && application.call_site.same?(@call_site) &&
               instance.method_declaration_ref == @call_site.enclosing_callable.try(&.source_ref)
          raise ArgumentError.new("symbolic nested call requires its exact site and enclosing instance")
        end
      end
      @call_ref = @call_site.call.source_ref
    end
  end

  class ProjectHirTypedCallDependencySet
    @candidate_sets : Array(ProjectHirCandidateSetDependency)
    @nested_calls : Array(ProjectHirNestedCallDependency)

    def initialize(candidate_sets : Array(ProjectHirCandidateSetDependency), nested_calls : Array(ProjectHirNestedCallDependency))
      @candidate_sets = candidate_sets.dup
      @nested_calls = nested_calls.dup
    end

    def candidate_sets : Array(ProjectHirCandidateSetDependency)
      @candidate_sets.dup
    end

    def nested_calls : Array(ProjectHirNestedCallDependency)
      @nested_calls.dup
    end
  end

  enum ProjectHirFormalNotApplicableReason
    ArityMismatch
    TypeConstraintMismatch
    RepeatedTypeVariableMismatch
    InvariantConstructorMismatch
    InvariantTypeArgumentMismatch
    SubtypeConstraintMismatch
    ResultTypeMismatch
    LiteralAnnotationRequired
    LiteralTypeMismatch
    LiteralOutOfRange
    CallbackAnnotationRequired
    CallbackParameterMismatch
    CallbackCaptureUnsafe
    CallbackUseMismatch
    CallbackAllocates
    CallbackOperandMismatch
    MissingConformance
    InvalidContract
    InvalidImplementation
    UndeclaredOperation
    InvalidConstraintBody
  end

  record ProjectHirConstraintIssue,
    reason : ProjectHirFormalNotApplicableReason, clause : ProjectHirNodeHandle,
    source : ProjectHirNodeHandle, message : String, unsupported : Bool = false

  # The selected declaration is frozen before binding. Only a contract
  # member has a distinct implementation supplied by a concrete owner.
  record ProjectHirConstraintCall,
    source : ProjectHirNodeHandle, selected : ProjectHirNodeHandle, implementation : ProjectHirNodeHandle?

  class ProjectHirConstraintEvidence
    getter clause, contract, owner, position

    def initialize(@clause : ProjectHirNodeHandle, @contract : ProjectHirNodeHandle,
                   @owner : ProjectHirNodeHandle, @position : Int32,
                   @calls : Array(ProjectHirConstraintCall))
    end

    def calls : Array(ProjectHirConstraintCall)
      @calls.dup
    end
  end

  enum ProjectHirFormalUnknownReason
    UnsupportedBindingForm
    UnsupportedFormalType
    CandidateVisibilityUnknown
    UnsupportedCallbackBody
    UnsupportedConstraint
  end

  # A candidate/formal decision is tied back to the exact source call and
  # declaration. The owner must still validate both against its index.
  abstract class ProjectHirFormalApplicability
    abstract def call_site : ProjectDeclarationCallSite
    abstract def candidate_declaration_ref : ProjectNominalNodeRef
  end

  class ProjectHirFormalNotApplicable < ProjectHirFormalApplicability
    getter call_site : ProjectDeclarationCallSite
    getter candidate_declaration_ref : ProjectNominalNodeRef
    getter reason : ProjectHirFormalNotApplicableReason
    getter conflicting_argument : ProjectHirNodeHandle?
    getter explanation : ProjectHirFormalFailureExplanation?
    getter result_conflict : ProjectHirResultConflict?
    getter literal_target : ProjectHirTypeKey?
    getter no_alloc_contract : ProjectHirNodeHandle?
    getter constraint_issue : ProjectHirConstraintIssue?

    def initialize(
      @call_site : ProjectDeclarationCallSite,
      @candidate_declaration_ref : ProjectNominalNodeRef,
      @reason : ProjectHirFormalNotApplicableReason,
      @conflicting_argument : ProjectHirNodeHandle? = nil,
      @explanation : ProjectHirFormalFailureExplanation? = nil,
      @result_conflict : ProjectHirResultConflict? = nil,
      @literal_target : ProjectHirTypeKey? = nil,
      @no_alloc_contract : ProjectHirNodeHandle? = nil,
      @constraint_issue : ProjectHirConstraintIssue? = nil,
    )
    end
  end

  class ProjectHirFormalApplicable < ProjectHirFormalApplicability
    getter call_site : ProjectDeclarationCallSite
    getter candidate_declaration_ref : ProjectNominalNodeRef
    @type_bindings : Array(ProjectHirTypeBinding)
    @value_bindings : Array(ProjectHirValueBinding)
    @formal_argument_mapping : Array(ProjectHirFormalArgumentMapping)
    getter result_type : ProjectHirTypeKey?
    getter constraint_evidence : ProjectHirConstraintEvidence?

    def initialize(
      @call_site : ProjectDeclarationCallSite,
      @candidate_declaration_ref : ProjectNominalNodeRef,
      type_bindings : Array(ProjectHirTypeBinding),
      value_bindings : Array(ProjectHirValueBinding),
      formal_argument_mapping : Array(ProjectHirFormalArgumentMapping),
      @result_type : ProjectHirTypeKey? = nil,
      literal_evidence : Array(ProjectHirLiteralEvidence) = [] of ProjectHirLiteralEvidence,
      callback_evidence : Array(ProjectHirCallbackEvidence) = [] of ProjectHirCallbackEvidence,
      @constraint_evidence : ProjectHirConstraintEvidence? = nil,
    )
      @callback_evidence = callback_evidence.dup
      @literal_evidence = literal_evidence.dup
      @type_bindings = type_bindings.dup
      @value_bindings = value_bindings.dup
      @formal_argument_mapping = formal_argument_mapping.dup
    end

    def type_bindings : Array(ProjectHirTypeBinding)
      @type_bindings.dup
    end

    def value_bindings : Array(ProjectHirValueBinding)
      @value_bindings.dup
    end

    def formal_argument_mapping : Array(ProjectHirFormalArgumentMapping)
      @formal_argument_mapping.dup
    end

    def callback_evidence : Array(ProjectHirCallbackEvidence)
      @callback_evidence.dup
    end

    def literal_evidence : Array(ProjectHirLiteralEvidence)
      @literal_evidence.dup
    end
  end

  class ProjectHirFormalApplicabilityUnknown < ProjectHirFormalApplicability
    getter call_site : ProjectDeclarationCallSite
    getter candidate_declaration_ref : ProjectNominalNodeRef
    getter reason : ProjectHirFormalUnknownReason
    @barrier_refs : Array(ProjectNominalNodeRef)

    def initialize(
      @call_site : ProjectDeclarationCallSite,
      @candidate_declaration_ref : ProjectNominalNodeRef,
      @reason : ProjectHirFormalUnknownReason,
      barrier_refs : Array(ProjectNominalNodeRef),
    )
      @barrier_refs = barrier_refs.dup
    end

    def barrier_refs : Array(ProjectNominalNodeRef)
      @barrier_refs.dup
    end
  end

  enum ProjectHirBodyCheckUnknownReason
    UnsupportedBodyNode
    UnresolvedNestedCall
    UnsupportedPrimitiveBinding
  end

  class ProjectHirTypedCallDiagnostic
    @code : String
    getter source_ref : ProjectNominalNodeRef
    @message : String

    def initialize(code : String, @source_ref : ProjectNominalNodeRef, message : String)
      raise ArgumentError.new("typed-call diagnostic code must be nonempty") if code.empty?
      @code = String.new(code.to_slice)
      @message = String.new(message.to_slice)
    end

    def code : String
      String.new(@code.to_slice)
    end

    def message : String
      String.new(@message.to_slice)
    end
  end

  abstract class ProjectHirBodyCheck
  end

  class ProjectHirBodyChecked < ProjectHirBodyCheck
    getter result_type : ProjectHirTypeKey
    getter dependencies : ProjectHirTypedCallDependencySet

    def initialize(@result_type : ProjectHirTypeKey, @dependencies : ProjectHirTypedCallDependencySet)
      raise ArgumentError.new("body result type key has an unsupported class") unless ProjectHirTypeKey.supported?(@result_type)
    end
  end

  class ProjectHirBodyPending < ProjectHirBodyCheck
    getter dependencies : ProjectHirTypedCallDependencySet
    @pending_call_requests : Array(ProjectHirPendingNestedCallRequest)

    def initialize(@dependencies : ProjectHirTypedCallDependencySet, pending_call_requests : Array(ProjectHirPendingNestedCallRequest))
      @pending_call_requests = pending_call_requests.dup
    end

    def pending_call_requests : Array(ProjectHirPendingNestedCallRequest)
      @pending_call_requests.dup
    end
  end

  class ProjectHirBodyUnknown < ProjectHirBodyCheck
    getter reason : ProjectHirBodyCheckUnknownReason
    @blocker_refs : Array(ProjectNominalNodeRef)

    def initialize(@reason : ProjectHirBodyCheckUnknownReason, blocker_refs : Array(ProjectNominalNodeRef))
      @blocker_refs = blocker_refs.dup
    end

    def blocker_refs : Array(ProjectNominalNodeRef)
      @blocker_refs.dup
    end
  end

  class ProjectHirBodyDiagnostic < ProjectHirBodyCheck
    getter diagnostic : ProjectHirTypedCallDiagnostic

    def initialize(@diagnostic : ProjectHirTypedCallDiagnostic)
    end
  end

  struct ProjectHirTypedCallBudget
    getter max_work_items : Int32
    getter max_active_depth : Int32
    getter max_distinct_instances : Int32

    def initialize(*, @max_work_items : Int32, @max_active_depth : Int32, @max_distinct_instances : Int32)
      if @max_work_items <= 0 || @max_active_depth <= 0 || @max_distinct_instances <= 0
        raise ArgumentError.new("typed-call budgets must be positive")
      end
    end
  end

  abstract class ProjectHirTypedCallAnalysis
  end

  class ProjectHirTypedCallRootResult
    getter call_site_ref : ProjectNominalNodeRef
    getter instance_key : ProjectHirProvisionalMethodInstanceKey
    getter result_type : ProjectHirTypeKey

    def initialize(@call_site_ref : ProjectNominalNodeRef, @instance_key : ProjectHirProvisionalMethodInstanceKey, @result_type : ProjectHirTypeKey)
      raise ArgumentError.new("root result key has an unsupported class") unless @instance_key.class == ProjectHirProvisionalMethodInstanceKey
      raise ArgumentError.new("root result type key has an unsupported class") unless ProjectHirTypeKey.supported?(@result_type)
    end
  end

  class ProjectHirTypedCallReady < ProjectHirTypedCallAnalysis
    @roots : Array(ProjectHirTypedCallRootResult)
    getter dependencies : ProjectHirTypedCallDependencySet

    def initialize(roots : Array(ProjectHirTypedCallRootResult), @dependencies : ProjectHirTypedCallDependencySet)
      @roots = roots.dup
    end

    def roots : Array(ProjectHirTypedCallRootResult)
      @roots.dup
    end
  end

  enum ProjectHirTypedCallUnknownReason
    IncompleteCandidateSet
    UnsupportedInput
    UnclosedBodyDependency
  end

  class ProjectHirTypedCallUnknown < ProjectHirTypedCallAnalysis
    getter reason : ProjectHirTypedCallUnknownReason
    getter dependencies : ProjectHirTypedCallDependencySet
    @blocker_refs : Array(ProjectNominalNodeRef)

    def initialize(@reason : ProjectHirTypedCallUnknownReason, @dependencies : ProjectHirTypedCallDependencySet, blocker_refs : Array(ProjectNominalNodeRef))
      @blocker_refs = blocker_refs.dup
    end

    def blocker_refs : Array(ProjectNominalNodeRef)
      @blocker_refs.dup
    end
  end

  class ProjectHirTypedCallDiagnosticResult < ProjectHirTypedCallAnalysis
    getter diagnostic : ProjectHirTypedCallDiagnostic
    getter dependencies : ProjectHirTypedCallDependencySet

    def initialize(@diagnostic : ProjectHirTypedCallDiagnostic, @dependencies : ProjectHirTypedCallDependencySet)
    end
  end

  class ProjectHirTypedCallAmbiguous < ProjectHirTypedCallAnalysis
    @candidate_declaration_refs : Array(ProjectNominalNodeRef)
    getter dependencies : ProjectHirTypedCallDependencySet

    def initialize(candidate_declaration_refs : Array(ProjectNominalNodeRef), @dependencies : ProjectHirTypedCallDependencySet)
      raise ArgumentError.new("ambiguous result requires at least two candidates") if candidate_declaration_refs.size < 2
      if candidate_declaration_refs.uniq.size != candidate_declaration_refs.size
        raise ArgumentError.new("ambiguous result candidates must be unique")
      end
      @candidate_declaration_refs = candidate_declaration_refs.dup
    end

    def candidate_declaration_refs : Array(ProjectNominalNodeRef)
      @candidate_declaration_refs.dup
    end
  end

  class ProjectHirTypedCallBudgetExceeded < ProjectHirTypedCallAnalysis
    getter budget : ProjectHirTypedCallBudget
    getter observed_work_items : Int32
    getter observed_active_depth : Int32
    getter observed_distinct_instances : Int32
    getter dependencies : ProjectHirTypedCallDependencySet

    def initialize(
      @budget : ProjectHirTypedCallBudget,
      @observed_work_items : Int32,
      @observed_active_depth : Int32,
      @observed_distinct_instances : Int32,
      @dependencies : ProjectHirTypedCallDependencySet,
    )
      if @observed_work_items < 0 || @observed_active_depth < 0 || @observed_distinct_instances < 0
        raise ArgumentError.new("observed typed-call budget counters must be nonnegative")
      end
      unless @observed_work_items > @budget.max_work_items ||
             @observed_active_depth > @budget.max_active_depth ||
             @observed_distinct_instances > @budget.max_distinct_instances
        raise ArgumentError.new("budget-exceeded result must identify an exceeded budget")
      end
    end
  end
end
