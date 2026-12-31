require "./project_hir_formal_shape"
require "./project_hir_contextual_callback"
require "./project_hir_named_constraint"

module AdamasV2
  private class ProjectHirFormalConstraints
    MAX_CALLBACKS = 32

    private struct Binding
      getter type_key : ProjectHirTypeKey
      getter witness : ProjectHirFormalArgumentEvidence
      getter invariant : Bool

      def initialize(@type_key : ProjectHirTypeKey, @witness : ProjectHirFormalArgumentEvidence, @invariant : Bool)
      end
    end

    def initialize(
      @index : ProjectCallableIndex,
      @site : ProjectDeclarationCallSite,
      @candidate_ref : ProjectNominalNodeRef,
      @shape : ProjectHirFormalShape,
      @arguments : Array(ProjectHirNodeHandle),
      @actual_types : Array(ProjectHirTypeKey?),
      @local_types : ProjectHirLocalTypes?,
      @literals : Hash(Int32, ProjectHirContextualLiteral),
    )
      @sources = @index.sources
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
      evidence = [] of ProjectHirLiteralEvidence
      callbacks = [] of ProjectHirContextualCallback
      if restrictions.any?(&.callback_result)
        if failure = solve_callbacks(callbacks, restrictions, solved, expected_result_type, evidence, shape_mismatches)
          return failure
        end
      end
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
        restriction = literal_restriction(restrictions[index])
        next if solved.has_key?(restriction.formal_position)
        next unless fallback = literal.fallback
        leaf = invariant_leaf(fallback, restriction.array_depth)
        unless leaf
          shape_mismatches[restriction.formal_position] ||= literal.source
          next
        end
        solved[restriction.formal_position] = leaf
      end

      if conflict = unresolved_literal_conflict(restrictions, solved)
        return conflict
      end

      @literals.each do |index, literal|
        restriction = literal_restriction(restrictions[index])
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
          witness = @bindings[result_position]?.try { |binding| binding.witness }
          return ProjectHirFormalNotApplicable.new(
            @site, @candidate_ref, ProjectHirFormalNotApplicableReason::ResultTypeMismatch,
            result_conflict: ProjectHirResultConflict.new(result, expected_result_type, witness, depth)
          )
        end
      end

      if bound = @shape.named_bound
        checked = check_bound(bound, solved[bound.position])
        return checked if checked.is_a?(ProjectHirFormalApplicability)
        constraint_evidence = checked
      end

      mapping = @arguments.each_index.map do |position|
        ProjectHirFormalArgumentMapping.new(position, position)
      end.to_a
      ProjectHirFormalApplicable.new(@site, @candidate_ref, ordered_bindings, [] of ProjectHirValueBinding, mapping, result, evidence,
        callbacks.map(&.evidence(solved)), constraint_evidence)
    end

    private def check_bound(
      bound : ProjectHirNamedBound, type : ProjectHirTypeKey,
    ) : ProjectHirConstraintEvidence | ProjectHirFormalApplicability
      # Type compatibility does not prove effects of copying, dispatch or
      # destruction. Preserve the enclosing effect marker in the refusal.
      if effect = enclosing_effect
        return ProjectHirFormalApplicabilityUnknown.new(@site, @candidate_ref, ProjectHirFormalUnknownReason::UnsupportedConstraint,
          [bound.clause.source_ref, effect.source_ref])
      end
      event = @index.declaration_event(@candidate_ref).not_nil!
      proof = ProjectHirNamedConstraint.check(@index, event)
      if proof.is_a?(ProjectHirConstraintIssue)
        if proof.unsupported
          return ProjectHirFormalApplicabilityUnknown.new(@site, @candidate_ref, ProjectHirFormalUnknownReason::UnsupportedConstraint,
            [proof.clause.source_ref, proof.source.source_ref])
        end
        return ProjectHirFormalNotApplicable.new(@site, @candidate_ref, proof.reason, proof.source, constraint_issue: proof)
      end
      return unsupported unless proof
      if subclass = proof.subclass_of(type)
        return ProjectHirFormalApplicabilityUnknown.new(@site, @candidate_ref, ProjectHirFormalUnknownReason::UnsupportedConstraint,
          [bound.clause.source_ref, subclass.source_ref])
      end
      unless constraint_evidence = proof.evidence_for(type)
        witness = @bindings[bound.position]?.try(&.witness.argument) || @arguments[@shape.parameter_positions.index(bound.position).not_nil!]
        issue = ProjectHirConstraintIssue.new(ProjectHirFormalNotApplicableReason::MissingConformance,
          bound.clause, witness, "'#{type}' has no owner-declared conformance to '#{proof.contract}'")
        return ProjectHirFormalNotApplicable.new(@site, @candidate_ref, issue.reason, witness, constraint_issue: issue)
      end
      constraint_evidence
    end

    private def enclosing_effect : ProjectHirNodeHandle?
      return nil unless enclosing = @site.enclosing_callable
      return nil unless signature = @index.declaration_event(enclosing.source_ref).try(&.signature)
      tree = @sources.tree_for(signature.source_ref.unit_key)
      marker = @sources.resolve(signature).children.find do |ref|
        kind = tree.resolve(ref).kind
        kind.no_alloc_restriction? || kind.no_raise_restriction?
      end
      @sources.handle(signature.source_ref.unit_key, tree, marker) if marker
    end

    private def unresolved_literal_conflict(
      restrictions : Array(ProjectHirFormalRestriction), solved : Hash(Int32, ProjectHirTypeKey),
    ) : ProjectHirFormalNotApplicable?
      # A contradictory sibling is decisive even if an earlier [] is open.
      @literals.each do |index, literal|
        next unless failure = literal.conflict
        restriction = literal_restriction(restrictions[index])
        next if solved.has_key?(restriction.formal_position)
        return ProjectHirFormalNotApplicable.new(
          @site, @candidate_ref, failure.reason, failure.literal, literal_target: failure.target
        )
      end
      nil
    end

    # Each pass removes one checked callback or fixes one missing input.
    # Drain all ready outputs before defaulting an upstream literal. A
    # default for an output would otherwise preempt independent evidence.
    private def solve_callbacks(
      callbacks : Array(ProjectHirContextualCallback),
      restrictions : Array(ProjectHirFormalRestriction),
      solved : Hash(Int32, ProjectHirTypeKey),
      expected : ProjectHirTypeKey?,
      evidence : Array(ProjectHirLiteralEvidence),
      shape_mismatches : Hash(Int32, ProjectHirNodeHandle),
    ) : ProjectHirFormalApplicability?
      types = @local_types.not_nil!
      restrictions.each_with_index do |restriction, i|
        next unless restriction.callback_result
        return unsupported if callbacks.size >= MAX_CALLBACKS
        item = ProjectHirContextualCallback.prepare(@sources, @site, @candidate_ref, types, i, restriction, @arguments[i])
        return item unless item.is_a?(ProjectHirContextualCallback)
        callbacks << item
        next unless declared_type = item.declared_type
        if conflict = bind_source(item.input, declared_type, item.parameter, declared_type, callback_parameter: true)
          return conflict
        end
        solved[item.input] = declared_type
      end

      if issue = callbacks.first.check_argument_effects(@arguments, restrictions, @actual_types)
        return issue
      end
      pending = callbacks.dup
      until pending.empty?
        if ready = pending.find { |item| solved.has_key?(item.input) }
          pending.delete(ready)
          inferred = ready.synthesize(solved[ready.input], evidence)
          return inferred if inferred.is_a?(ProjectHirFormalApplicability)
          if literal = ready.literal
            @literals[ready.index] = literal
          end
          if inferred
            return unsupported unless types.valid?(inferred)
            if conflict = bind_source(ready.output, inferred, ready.result, inferred)
              return conflict
            end
            # Only a result wrapper can have fixed a type without a
            # binding witness. Do not replace the checked parameter type.
            if expected && (fixed = solved[ready.output]?) && inferred != fixed
              depth = @shape.result_array_depth
              return ProjectHirFormalNotApplicable.new(@site, @candidate_ref,
                ProjectHirFormalNotApplicableReason::ResultTypeMismatch,
                result_conflict: ProjectHirResultConflict.new(wrap_arrays(inferred, depth), expected,
                  source_evidence(ready.result, inferred), depth))
            end
            solved[ready.output] = inferred
          end
          next
        end

        if failure = advance_input(pending, restrictions, solved, expected, shape_mismatches)
          return failure
        end
      end
      ProjectHirContextualCallback.verify_uses(callbacks, @sources, @site, @candidate_ref, @shape)
    end

    # Prefer inputs with no unfinished predecessor. A feedback chain
    # can still start from a real external anchor such as x in g(f(x)).
    # Never take an unchecked callback's result as its own input fact.
    private def advance_input(
      pending : Array(ProjectHirContextualCallback), restrictions : Array(ProjectHirFormalRestriction),
      solved : Hash(Int32, ProjectHirTypeKey), expected : ProjectHirTypeKey?,
      shape_mismatches : Hash(Int32, ProjectHirNodeHandle),
    ) : ProjectHirFormalNotApplicable?
      frontier = pending.reject { |item| pending.any? { |other| other.output == item.input && other.input != item.input } }
      frontier = pending if frontier.empty?
      inputs = frontier.map(&.input)
      depth = @shape.result_array_depth
      if expected && (position = @shape.result_position) && depth > 0 && inputs.includes?(position)
        leaf = invariant_leaf(expected, depth)
        unless leaf
          return ProjectHirFormalNotApplicable.new(@site, @candidate_ref,
            ProjectHirFormalNotApplicableReason::ResultTypeMismatch,
            result_conflict: ProjectHirResultConflict.new(nil, expected, nil, depth))
        end
        solved[position] = leaf
        return nil
      end
      annotation_site = nil
      @literals.each do |index, literal|
        restriction = literal_restriction(restrictions[index])
        position = restriction.formal_position
        next unless inputs.includes?(position)
        if fallback = literal.fallback
          unless leaf = invariant_leaf(fallback, restriction.array_depth)
            shape_mismatches[position] ||= literal.source
            next
          end
          # A later independent return cannot silently change the type
          # already used to check the callback parameter.
          @bindings[position] = Binding.new(leaf, source_evidence(literal.source, fallback), false)
          solved[position] = leaf
          return nil
        elsif !literal.known && !literal.conflict
          annotation_site ||= literal.annotation_site
        end
      end
      if conflict = unresolved_literal_conflict(restrictions, solved)
        return conflict
      end
      inputs.each do |position|
        if source = shape_mismatches[position]?
          return ProjectHirFormalNotApplicable.new(@site, @candidate_ref,
            ProjectHirFormalNotApplicableReason::InvariantConstructorMismatch, source)
        end
      end
      if annotation_site
        return ProjectHirFormalNotApplicable.new(@site, @candidate_ref,
          ProjectHirFormalNotApplicableReason::LiteralAnnotationRequired, annotation_site)
      end
      ProjectHirFormalNotApplicable.new(@site, @candidate_ref,
        ProjectHirFormalNotApplicableReason::CallbackAnnotationRequired, frontier.first.parameter)
    end

    private def literal_restriction(restriction : ProjectHirFormalRestriction) : ProjectHirFormalRestriction
      if output = restriction.callback_result
        return ProjectHirFormalRestriction.new(output, 0)
      end
      restriction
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
      bind_source(position, type, @arguments[index], @actual_types[index].not_nil!, invariant: invariant, ordinary: true)
    end

    private def bind_source(
      position : Int32, type : ProjectHirTypeKey, source : ProjectHirNodeHandle,
      original : ProjectHirTypeKey, *, invariant : Bool = false, ordinary : Bool = false, callback_parameter : Bool = false,
    ) : ProjectHirFormalNotApplicable?
      binding = @bindings[position]?
      unless binding
        @bindings[position] = Binding.new(type, source_evidence(source, original), invariant)
        return nil
      end
      return nil if binding.type_key == type

      reason = if callback_parameter
                 ProjectHirFormalNotApplicableReason::CallbackParameterMismatch
               elsif invariant
                 ProjectHirFormalNotApplicableReason::InvariantTypeArgumentMismatch
               elsif ordinary && binding.invariant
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
                        binding.witness,
                        source_evidence(source, original)
                      )
                    end
      ProjectHirFormalNotApplicable.new(@site, @candidate_ref, reason, source, explanation)
    end

    private def source_evidence(argument : ProjectHirNodeHandle, type : ProjectHirTypeKey) : ProjectHirFormalArgumentEvidence
      ProjectHirFormalArgumentEvidence.new(argument, @sources.resolve(argument).span, type)
    end
  end
end
