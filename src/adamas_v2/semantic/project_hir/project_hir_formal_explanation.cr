module AdamasV2
  struct ProjectHirFormalArgumentEvidence
    getter argument : ProjectHirNodeHandle
    getter span : SourceSpan
    getter type_key : ProjectHirTypeKey

    def initialize(@argument : ProjectHirNodeHandle, @span : SourceSpan, @type_key : ProjectHirTypeKey)
    end
  end

  # Compiler-readable HIR explanation. The message uses the same facts as
  # other consumers, including the original type of the binding argument.
  struct ProjectHirFormalFailureExplanation
    getter reason : ProjectHirFormalNotApplicableReason
    getter formal : ProjectHirForallTypeVariableKey
    getter formal_name : String
    getter bound_type : ProjectHirTypeKey
    getter binding : ProjectHirFormalArgumentEvidence
    getter conflict : ProjectHirFormalArgumentEvidence

    def initialize(
      @reason : ProjectHirFormalNotApplicableReason,
      @formal : ProjectHirForallTypeVariableKey,
      @formal_name : String,
      @bound_type : ProjectHirTypeKey,
      @binding : ProjectHirFormalArgumentEvidence,
      @conflict : ProjectHirFormalArgumentEvidence,
    )
    end

    def message : String
      fixed = "#{binding.type_key} fixes #{formal_name} = #{bound_type}"
      case reason
      when .subtype_constraint_mismatch?
        "#{fixed} because Array is invariant. #{conflict.type_key} must be a subtype of #{bound_type}."
      when .invariant_type_argument_mismatch?
        "#{fixed}. #{conflict.type_key} disagrees with that invariant binding."
      else
        "#{fixed}. #{conflict.type_key} must equal #{bound_type}."
      end
    end
  end
end
