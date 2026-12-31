module AdamasV2
  enum ProjectCallablePrimitiveOperator
    Add
    Multiply
    GreaterThan
  end

  enum ProjectCallableBatchUnknownReason
    ForeignOrStaleCallSite
    ConflictingDemand
    UnsupportedPrimitiveSite
  end

  abstract class ProjectCallableBatchSelection
    getter call_site : ProjectDeclarationCallSite
    getter result : ProjectCallableLookupResult
    @argument_types : Array(ProjectCallableScalarType)

    def initialize(
      @call_site : ProjectDeclarationCallSite,
      @result : ProjectCallableLookupResult,
      argument_types : Array(ProjectCallableScalarType),
    )
      @argument_types = argument_types.dup
    end

    def argument_types : Array(ProjectCallableScalarType)
      @argument_types.dup
    end
  end

  class ProjectCallableBatchSiteSelection < ProjectCallableBatchSelection
    @enclosing_bindings : Array(ProjectCallableScalarType)?

    def initialize(
      call_site : ProjectDeclarationCallSite,
      result : ProjectCallableLookupResult,
      argument_types : Array(ProjectCallableScalarType),
      enclosing_bindings : Array(ProjectCallableScalarType)? = nil,
    )
      super(call_site, result, argument_types)
      @enclosing_bindings = enclosing_bindings.try(&.dup)
    end

    def enclosing_bindings : Array(ProjectCallableScalarType)?
      @enclosing_bindings.try(&.dup)
    end
  end

  class ProjectCallableBatchPrimitiveDisposition
    getter call_site : ProjectDeclarationCallSite
    getter operator : ProjectCallablePrimitiveOperator
    @operand_refs : Array(ProjectHirNodeHandle)
    @operand_types : Array(ProjectCallableScalarType)
    getter result_type : ProjectCallableScalarType

    private def initialize(
      @call_site : ProjectDeclarationCallSite,
      @operator : ProjectCallablePrimitiveOperator,
      operand_refs : Array(ProjectHirNodeHandle),
      operand_types : Array(ProjectCallableScalarType),
      @result_type : ProjectCallableScalarType,
    )
      @operand_refs = operand_refs.dup
      @operand_types = operand_types.dup
    end

    def operand_refs : Array(ProjectHirNodeHandle)
      @operand_refs.dup
    end

    def operand_types : Array(ProjectCallableScalarType)
      @operand_types.dup
    end

    def self.issue(
      call_site : ProjectDeclarationCallSite,
      operator : ProjectCallablePrimitiveOperator,
      operand_refs : Array(ProjectHirNodeHandle),
      operand_types : Array(ProjectCallableScalarType),
      result_type : ProjectCallableScalarType,
    ) : ProjectCallableBatchPrimitiveDisposition
      new(call_site, operator, operand_refs, operand_types, result_type)
    end
  end

  abstract class ProjectCallableBatchPrimitiveRecordResult
  end

  class ProjectCallableBatchPrimitiveRecorded < ProjectCallableBatchPrimitiveRecordResult
    getter disposition : ProjectCallableBatchPrimitiveDisposition

    def initialize(@disposition : ProjectCallableBatchPrimitiveDisposition)
    end
  end

  class ProjectCallableBatchPrimitiveRejected < ProjectCallableBatchPrimitiveRecordResult
    getter reason : ProjectCallableBatchUnknownReason

    def initialize(@reason : ProjectCallableBatchUnknownReason)
    end
  end

  abstract class ProjectCallableBatchReconciliation
  end

  class ProjectCallableBatchReconciled < ProjectCallableBatchReconciliation
    getter raw_coverage_state : ProjectDeclarationCoverageState
    @selections : Array(ProjectCallableBatchSiteSelection)
    @primitive_dispositions : Array(ProjectCallableBatchPrimitiveDisposition)

    def initialize(
      @raw_coverage_state : ProjectDeclarationCoverageState,
      selections : Array(ProjectCallableBatchSiteSelection),
      primitive_dispositions : Array(ProjectCallableBatchPrimitiveDisposition),
    )
      @selections = selections.dup
      @primitive_dispositions = primitive_dispositions.dup
    end

    def selections : Array(ProjectCallableBatchSiteSelection)
      @selections.dup
    end

    def primitive_dispositions : Array(ProjectCallableBatchPrimitiveDisposition)
      @primitive_dispositions.dup
    end
  end

  class ProjectCallableBatchBlocked < ProjectCallableBatchReconciliation
    getter raw_coverage_state : ProjectDeclarationCoverageState
    @blockers : Array(ProjectHirNodeHandle)

    def initialize(@raw_coverage_state : ProjectDeclarationCoverageState, blockers : Array(ProjectHirNodeHandle))
      @blockers = blockers.dup
    end

    def blockers : Array(ProjectHirNodeHandle)
      @blockers.dup
    end
  end
end
