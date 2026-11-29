require "./project_hir_formal_shape"
require "./project_hir_formal_explanation"

module AdamasV2
  private class ProjectHirFormalConstraints
    private struct Binding
      getter type_key : ProjectHirTypeKey
      getter argument_index : Int32
      getter invariant : Bool

      def initialize(@type_key : ProjectHirTypeKey, @argument_index : Int32, @invariant : Bool)
      end
    end

    def initialize(
      @sources : ProjectHirSourceSnapshot,
      @site : ProjectDeclarationCallSite,
      @candidate_ref : ProjectNominalNodeRef,
      @shape : ProjectHirFormalShape,
      @arguments : Array(ProjectHirNodeHandle),
      @actual_types : Array(ProjectHirTypeKey),
      @local_types : ProjectHirLocalTypes?,
    )
      @bindings = {} of Int32 => Binding
    end

    def solve(
      restrictions : Array(ProjectHirFormalRestriction),
      expected_result_type : ProjectHirTypeKey?,
    ) : ProjectHirFormalApplicability
      # Invariant equalities anchor a formal before bare inputs can bind it.
      restrictions.each_with_index do |restriction, index|
        next if restriction.array_depth.zero?
        type = invariant_leaf(@actual_types[index], restriction.array_depth)
        unless type
          return ProjectHirFormalNotApplicable.new(
            @site, @candidate_ref, ProjectHirFormalNotApplicableReason::InvariantConstructorMismatch, @arguments[index]
          )
        end
        if conflict = bind(restriction.formal_position, index, type, invariant: true)
          return conflict
        end
      end

      restrictions.each_with_index do |restriction, index|
        next unless restriction.array_depth.zero?
        if conflict = bind(restriction.formal_position, index, @actual_types[index], invariant: false)
          return conflict
        end
      end

      ordered_bindings = @shape.forall_variables.map do |variable|
        binding = @bindings[variable.position]?
        unless binding
          return ProjectHirFormalApplicabilityUnknown.new(
            @site, @candidate_ref, ProjectHirFormalUnknownReason::UnsupportedFormalType, [@site.call.source_ref, @candidate_ref]
          )
        end
        ProjectHirTypeBinding.new(variable, binding.type_key)
      end

      if expected_result_type
        result = @bindings[@shape.result_position.not_nil!].type_key
        unless @local_types.not_nil!.assignable?(result, expected_result_type)
          return ProjectHirFormalNotApplicable.new(@site, @candidate_ref, ProjectHirFormalNotApplicableReason::ResultTypeMismatch)
        end
      end

      mapping = @arguments.each_index.map do |position|
        ProjectHirFormalArgumentMapping.new(position, position)
      end.to_a
      ProjectHirFormalApplicable.new(@site, @candidate_ref, ordered_bindings, [] of ProjectHirValueBinding, mapping)
    end

    private def invariant_leaf(type : ProjectHirTypeKey, array_depth : Int32) : ProjectHirTypeKey?
      array_depth.times do
        application = type.as?(ProjectHirApplicationTypeKey)
        return nil unless application && application.constructor == ProjectHirBuiltinTypeConstructor::Array
        type = application.argument
      end
      type
    end

    private def bind(
      position : Int32,
      index : Int32,
      type : ProjectHirTypeKey,
      invariant : Bool,
    ) : ProjectHirFormalNotApplicable?
      binding = @bindings[position]?
      unless binding
        @bindings[position] = Binding.new(type, index, invariant)
        return nil
      end
      return nil if binding.type_key == type

      reason = if invariant
                 ProjectHirFormalNotApplicableReason::InvariantTypeArgumentMismatch
               elsif binding.invariant
                 return nil if @local_types.not_nil!.assignable?(type, binding.type_key)
                 ProjectHirFormalNotApplicableReason::SubtypeConstraintMismatch
               else
                 ProjectHirFormalNotApplicableReason::RepeatedTypeVariableMismatch
               end

      explanation = if @local_types
                      ProjectHirFormalFailureExplanation.new(
                        reason,
                        ProjectHirForallTypeVariableKey.new(@candidate_ref, position),
                        @shape.formal_name(position),
                        binding.type_key,
                        argument_evidence(binding.argument_index),
                        argument_evidence(index)
                      )
                    end
      ProjectHirFormalNotApplicable.new(@site, @candidate_ref, reason, @arguments[index], explanation)
    end

    private def argument_evidence(index : Int32) : ProjectHirFormalArgumentEvidence
      argument = @arguments[index]
      ProjectHirFormalArgumentEvidence.new(argument, @sources.resolve(argument).span, @actual_types[index])
    end
  end
end
