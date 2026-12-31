require "./project_hir_formal_shape"
require "./project_hir_contextual_literal"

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
      @actual_types : Array(ProjectHirTypeKey?),
      @local_types : ProjectHirLocalTypes?,
      @literals : Hash(Int32, ProjectHirContextualLiteral),
    )
      @bindings = {} of Int32 => Binding
    end

    def solve(
      restrictions : Array(ProjectHirFormalRestriction),
      expected_result_type : ProjectHirTypeKey?,
    ) : ProjectHirFormalApplicability
      # Invariant equalities anchor a formal before bare inputs can bind it.
      shape_mismatches = {} of Int32 => ProjectHirNodeHandle
      restrictions.each_with_index do |restriction, index|
        next if restriction.array_depth.zero?
        next unless actual = @actual_types[index]
        type = invariant_leaf(actual, restriction.array_depth)
        unless type
          if @literals.has_key?(index)
            shape_mismatches[restriction.formal_position] ||= @arguments[index]
            next
          end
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
        next unless actual = @actual_types[index]
        if conflict = bind(restriction.formal_position, index, actual, invariant: false)
          return conflict
        end
      end

      # Keep independent witnesses separate. An expected result and a
      # numeric default have no authored argument to cite as an anchor.
      solved = @bindings.transform_values(&.type_key)
      result_position = @shape.result_position
      depth = @shape.result_array_depth
      if expected_result_type && result_position && depth > 0 && !solved.has_key?(result_position)
        leaf = invariant_leaf(expected_result_type, depth)
        unless leaf
          return ProjectHirFormalNotApplicable.new(
            @site, @candidate_ref, ProjectHirFormalNotApplicableReason::ResultTypeMismatch,
            result_conflict: ProjectHirResultConflict.new(nil, expected_result_type, nil, depth)
          )
        end
        solved[result_position] = leaf
      end

      @literals.each do |index, literal|
        restriction = restrictions[index]
        next if solved.has_key?(restriction.formal_position)
        next unless fallback = literal.fallback
        leaf = invariant_leaf(fallback, restriction.array_depth)
        unless leaf
          shape_mismatches[restriction.formal_position] ||= literal.source
          next
        end
        solved[restriction.formal_position] = leaf
      end

      # A contradictory sibling is decisive even if an earlier [] is open.
      @literals.each do |index, literal|
        next unless failure = literal.conflict
        restriction = restrictions[index]
        next if solved.has_key?(restriction.formal_position)
        return ProjectHirFormalNotApplicable.new(
          @site, @candidate_ref, failure.reason, failure.literal, literal_target: failure.target
        )
      end

      evidence = [] of ProjectHirLiteralEvidence
      @literals.each do |index, literal|
        restriction = restrictions[index]
        unless solution = solved[restriction.formal_position]?
          if source = shape_mismatches[restriction.formal_position]?
            return ProjectHirFormalNotApplicable.new(
              @site, @candidate_ref, ProjectHirFormalNotApplicableReason::InvariantConstructorMismatch, source
            )
          end
          return ProjectHirFormalNotApplicable.new(
            @site, @candidate_ref, ProjectHirFormalNotApplicableReason::LiteralAnnotationRequired, literal.annotation_site
          )
        end
        target = wrap_arrays(solution, restriction.array_depth)
        return unsupported if @local_types && !@local_types.not_nil!.valid?(target)
        if failure = literal.check(target, evidence)
          return ProjectHirFormalNotApplicable.new(
            @site, @candidate_ref, failure.reason, failure.literal, literal_target: failure.target
          )
        end
      end

      ordered_bindings = @shape.forall_variables.map do |variable|
        type = solved[variable.position]?
        return unsupported unless type
        ProjectHirTypeBinding.new(variable, type)
      end

      if result_position
        result = wrap_arrays(solved[result_position], depth)
        return unsupported if @local_types && !@local_types.not_nil!.valid?(result)
        if expected_result_type && !@local_types.not_nil!.assignable?(result, expected_result_type)
          witness = @bindings[result_position]?.try { |binding| argument_evidence(binding.argument_index) }
          return ProjectHirFormalNotApplicable.new(
            @site, @candidate_ref, ProjectHirFormalNotApplicableReason::ResultTypeMismatch,
            result_conflict: ProjectHirResultConflict.new(result, expected_result_type, witness, depth)
          )
        end
      end

      mapping = @arguments.each_index.map do |position|
        ProjectHirFormalArgumentMapping.new(position, position)
      end.to_a
      ProjectHirFormalApplicable.new(@site, @candidate_ref, ordered_bindings, [] of ProjectHirValueBinding, mapping, result, evidence)
    end

    private def unsupported : ProjectHirFormalApplicabilityUnknown
      ProjectHirFormalApplicabilityUnknown.new(
        @site, @candidate_ref, ProjectHirFormalUnknownReason::UnsupportedFormalType, [@site.call.source_ref, @candidate_ref]
      )
    end

    private def wrap_arrays(type : ProjectHirTypeKey, depth : Int32) : ProjectHirTypeKey
      depth.times { type = ProjectHirApplicationTypeKey.new(ProjectHirBuiltinTypeConstructor::Array, type) }
      type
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
      ProjectHirFormalArgumentEvidence.new(argument, @sources.resolve(argument).span, @actual_types[index].not_nil!)
    end
  end
end
