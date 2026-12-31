module AdamasV2
  # When the expected type lacks a required array layer the leaf is still open.
  record ProjectHirResultConflict,
    actual : ProjectHirTypeKey?, expected : ProjectHirTypeKey, witness : ProjectHirFormalArgumentEvidence?,
    required_array_depth : Int32 = 0

  # An output of one candidate check, never an independent argument fact.
  record ProjectHirLiteralEvidence,
    literal : ProjectHirNodeHandle, type_key : ProjectHirTypeKey, contextual : Bool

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
      bound_name = diagnostic_type_name(bound_type)
      conflict_name = diagnostic_type_name(conflict.type_key)
      fixed = "#{diagnostic_type_name(binding.type_key)} fixes #{formal_name} = #{bound_name}"
      case reason
      when .subtype_constraint_mismatch?
        "#{fixed} because Array is invariant. #{conflict_name} must be a subtype of #{bound_name}."
      when .invariant_type_argument_mismatch?
        "#{fixed}. #{conflict_name} disagrees with that invariant binding."
      else
        "#{fixed}. #{conflict_name} must equal #{bound_name}."
      end
    end

    private def diagnostic_type_name(key : ProjectHirTypeKey) : String
      if key.is_a?(ProjectHirApplicationTypeKey) && key.constructor == ProjectHirBuiltinTypeConstructor::Array
        "Array of #{key.argument}"
      else
        key.to_s
      end
    end
  end
end
