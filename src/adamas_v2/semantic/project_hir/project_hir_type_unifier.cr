require "./project_hir_call_arguments"
require "./project_hir_formal_constraints"

module AdamasV2
  # Checks formal applicability for one source-owned root call and declaration.
  # An optional expected type checks the substituted declaration result.
  class ProjectHirTypeUnifier
    def self.match_formals(
      index : ProjectCallableIndex,
      site : ProjectDeclarationCallSite,
      template : ProjectCallableCandidateTemplate,
      actual_type_keys : Array(ProjectHirTypeKey),
      sources : ProjectHirSourceSnapshot,
    ) : ProjectHirFormalApplicability
      match(index, site, template, sources, actual_type_keys)
    end

    def self.match_local_formals(
      index : ProjectCallableIndex,
      site : ProjectDeclarationCallSite,
      template : ProjectCallableCandidateTemplate,
      facts : Array(ProjectHirArgumentTypeFact),
      sources : ProjectHirSourceSnapshot,
      expected_result_type : ProjectHirTypeKey? = nil,
    ) : ProjectHirFormalApplicability
      match(index, site, template, sources, facts, expected_result_type)
    end

    private def self.match(
      index : ProjectCallableIndex,
      site : ProjectDeclarationCallSite,
      template : ProjectCallableCandidateTemplate,
      sources : ProjectHirSourceSnapshot,
      type_input : Array(ProjectHirTypeKey) | Array(ProjectHirArgumentTypeFact),
      expected_result_type : ProjectHirTypeKey? = nil,
    ) : ProjectHirFormalApplicability
      event = template.event
      candidate_ref = event.source_ref

      unless index.class == ProjectCallableIndex && sources.class == ProjectHirSourceSnapshot &&
             index.sources.same?(sources) && index.owns_call_site?(site) &&
             index.declaration_event(candidate_ref).try(&.same?(event))
        return applicability_unknown(site, candidate_ref, ProjectHirFormalUnknownReason::CandidateVisibilityUnknown)
      end

      unless valid_root_call_context?(index, site, sources)
        return applicability_unknown(site, candidate_ref, ProjectHirFormalUnknownReason::UnsupportedBindingForm)
      end

      inferred = index.private_signature(event).as?(ProjectHirPrivateGenericSignature)
      if inferred && (site.call.source_ref.unit_key != candidate_ref.unit_key ||
         !template.body || sources.resolve(template.body.not_nil!).ref != inferred.body.source_ref.node_ref)
        return applicability_unknown(site, candidate_ref, ProjectHirFormalUnknownReason::CandidateVisibilityUnknown)
      end
      unless valid_root_candidate?(event, site, sources, !inferred.nil?) &&
             template.declaration.source_ref == event.declaration.source_ref &&
             same_optional_handle?(template.signature, event.signature)
        return applicability_unknown(site, candidate_ref, ProjectHirFormalUnknownReason::CandidateVisibilityUnknown)
      end

      arguments = ProjectHirCallArguments.checked_positionals(site, sources)
      return applicability_unknown(site, candidate_ref, ProjectHirFormalUnknownReason::UnsupportedBindingForm) unless arguments

      scalar_shape = inferred.try(&.shape) || ProjectHirFormalShape.from_callable_type_formals(event, sources)
      # Bare scalar facts use the same authority as before. Require the
      # closed type environment for applications, nominal keys, or context.
      if type_input.is_a?(Array(ProjectHirArgumentTypeFact)) && inferred
        local_types = ProjectHirLocalTypes.for_candidate(index, event)
        return applicability_unknown(site, candidate_ref, ProjectHirFormalUnknownReason::UnsupportedFormalType) unless local_types.ready_source?
      elsif type_input.is_a?(Array(ProjectHirArgumentTypeFact)) && event.generic_callable? && !event.callable_forall_list &&
            sources.tree_for(event.source_ref.unit_key).language_profile.experimental_adamas?
        types = ProjectHirLocalTypes.for_candidate(index, event)
        # G1 can still consume pretyped scalar facts in an incomplete
        # nominal environment. Never take that path to infer an empty
        # array or allow a supplied fact to preempt a numeric default.
        synthesize = type_input.empty? || types.ready_source?
        needs_local_types = !scalar_shape || expected_result_type ||
                            type_input.any? { |fact| !ProjectHirTypeKey.supported?(fact.type_key) } ||
                            arguments.any? do |argument|
                              node = sources.resolve(argument)
                              next false unless ProjectHirContextualLiteral.literal?(node)
                              synthesize || !ProjectHirContextualLiteral.fixed_scalar(node)
                            end
        if needs_local_types
          local_types = types
        else
          pretyped_scalars = true
        end
      end
      shape = local_types && !inferred ? ProjectHirFormalShape.from_adamas_local(event, sources, local_types) : scalar_shape
      return applicability_unknown(site, candidate_ref, ProjectHirFormalUnknownReason::UnsupportedFormalType) unless shape

      if expected_result_type && (!shape.result_position || !local_types.try(&.valid?(expected_result_type)))
        return applicability_unknown(site, candidate_ref, ProjectHirFormalUnknownReason::UnsupportedBindingForm)
      end

      actual_type_keys = if type_input.is_a?(Array(ProjectHirArgumentTypeFact))
                           ProjectHirCallArguments.ordered_types(arguments, type_input, sources, local_types)
                         elsif type_input.size == arguments.size && type_input.all? { |key| valid_type_key?(key, index, sources, site) }
                           type_input
                         end
      return applicability_unknown(site, candidate_ref, ProjectHirFormalUnknownReason::UnsupportedBindingForm) unless actual_type_keys

      restrictions = shape.restrictions
      if arguments.size != restrictions.size
        return ProjectHirFormalNotApplicable.new(
          site,
          candidate_ref,
          ProjectHirFormalNotApplicableReason::ArityMismatch
        )
      end

      # The scalar body checker has already checked the concrete payload.
      # Defer its unsuffixed Int32 defaults so a rigid caller formal is
      # never displaced by a literal in an earlier argument position.
      scalar_body = type_input.is_a?(Array(ProjectHirTypeKey)) && site.enclosing_callable &&
                    !event.callable_forall_list && sources.tree_for(event.source_ref.unit_key).language_profile.experimental_adamas?
      independent = Array(ProjectHirTypeKey?).new(arguments.size)
      literals = {} of Int32 => ProjectHirContextualLiteral
      missing = [] of ProjectHirNodeHandle
      arguments.each_with_index do |argument, i|
        key = actual_type_keys[i]
        # A pretyped scalar demand cannot override the authored literal of
        # an inferred forwarder, even through the batch selection API.
        if inferred && !local_types && ProjectHirContextualLiteral.literal?(node = sources.resolve(argument))
          primitive = if node.kind.bool_literal?
                        ProjectHirPrimitiveType::Bool
                      elsif node.kind.number_literal? && node.integer_literal.try(&.int32_value)
                        ProjectHirPrimitiveType::Int32
                      end
          unless primitive && key == ProjectHirPrimitiveTypeKey.new(primitive)
            return applicability_unknown(site, candidate_ref, ProjectHirFormalUnknownReason::UnsupportedBindingForm, [argument.source_ref])
          end
        end
        if restrictions[i].callback_result || sources.resolve(argument).kind.proc_literal?
          # Never accept a caller-supplied type in place of checking the
          # exact body, captures and invocation of a contextual callback.
          unless local_types && restrictions[i].callback_result && !key && sources.resolve(argument).kind.proc_literal?
            return applicability_unknown(site, candidate_ref, ProjectHirFormalUnknownReason::UnsupportedBindingForm, [argument.source_ref])
          end
        elsif local_types && ProjectHirContextualLiteral.literal?(sources.resolve(argument))
          literal = ProjectHirContextualLiteral.capture(argument, sources, local_types)
          # A supplied fact cannot invent an anchor for [] or fix a numeric
          # default before the candidate's independent witnesses arrive.
          unless literal && (!key || key == literal.known) && (!literal.known || local_types.valid?(literal.known.not_nil!))
            return applicability_unknown(site, candidate_ref, ProjectHirFormalUnknownReason::UnsupportedBindingForm, [argument.source_ref])
          end
          literals[i] = literal
          key = literal.known
        elsif pretyped_scalars && key
          if fixed = ProjectHirContextualLiteral.fixed_scalar(sources.resolve(argument))
            unless key == ProjectHirPrimitiveTypeKey.new(fixed)
              return applicability_unknown(site, candidate_ref, ProjectHirFormalUnknownReason::UnsupportedBindingForm, [argument.source_ref])
            end
          end
        elsif scalar_body && key.is_a?(ProjectHirPrimitiveTypeKey) && key.kind.int32?
          if deferred = ProjectHirContextualLiteral.deferred_integer(argument, sources.resolve(argument))
            literals[i] = deferred
            key = nil
          end
        elsif !key
          missing << argument
        end
        independent << key
      end
      return ProjectHirFormalPending.new(site, candidate_ref, missing) unless missing.empty?

      ProjectHirFormalConstraints.new(
        index, site, candidate_ref, shape, arguments, independent, local_types, literals
      ).solve(restrictions, expected_result_type)
    rescue ArgumentError | IndexError
      applicability_unknown(site, template.event.source_ref, ProjectHirFormalUnknownReason::UnsupportedBindingForm)
    end

    private def self.valid_root_candidate?(
      event : ProjectDeclarationEvent,
      site : ProjectDeclarationCallSite,
      sources : ProjectHirSourceSnapshot,
      private_forwarder : Bool,
    ) : Bool
      root = sources.nominal_index.root_namespace_ref
      return false unless root_function_or_method?(event) &&
                          event.callable_owner_category.root? && event.lexical_owner.nil? &&
                          event.lexical_owner_namespace.owned_by?(sources.nominal_index.identity) &&
                          event.lexical_owner_namespace.id == root.id && event.receiver_category.none? &&
                          event.receiver.nil? && (event.visibility.public? || private_forwarder) && event.generic_parameter_list.nil? &&
                          site.name && event.name == site.name.not_nil!

      declaration = sources.resolve(event.declaration)
      signature = event.signature
      return false unless signature &&
                          declaration.children.includes?(signature.not_nil!.source_ref.node_ref)
      signature_node = sources.resolve(signature.not_nil!)
      valid_signature = if event.declaration_kind.function?
                          declaration.kind.function_def? && signature_node.kind.function_signature? && !event.generic_callable?
                        else
                          declaration.kind.method_def? && signature_node.kind.method_signature?
                        end
      return false unless valid_signature
      if forall_handle = event.callable_forall_list
        return false unless signature_node.children.last? == forall_handle.source_ref.node_ref
        return false unless forall_handle.source_ref.unit_key == signature.not_nil!.source_ref.unit_key
        return false unless sources.resolve(forall_handle).kind.forall_type_parameter_list?
      elsif last_child = signature_node.children.last?
        return false if sources.tree_for(signature.not_nil!.source_ref.unit_key).resolve(last_child).kind.forall_type_parameter_list?
      end
      true
    rescue ArgumentError | IndexError
      false
    end

    private def self.valid_root_call_context?(
      index : ProjectCallableIndex,
      site : ProjectDeclarationCallSite,
      sources : ProjectHirSourceSnapshot,
    ) : Bool
      return false unless site.class == ProjectDeclarationCallSite && index.owns_call_site?(site)
      return false unless site.invocation_kind.call? && site.block.nil? &&
                          site.call_form == CallForm::ParenthesizedDirect && site.name &&
                          site.call.source_ref.unit_key == site.invocation.source_ref.unit_key

      root = sources.nominal_index.root_namespace_ref
      return false unless site.lexical_owner.nil? &&
                          site.lexical_owner_namespace.owned_by?(sources.nominal_index.identity) &&
                          site.lexical_owner_namespace.id == root.id

      call_node = sources.resolve(site.call)
      invocation = sources.resolve(site.invocation)
      return false unless invocation.ref == call_node.ref && call_node.kind.call? &&
                          call_node.call_form == CallForm::ParenthesizedDirect &&
                          call_node.name == site.name

      if enclosing = site.enclosing_callable
        return false unless site.enclosing_callable_category.root?
        owner_event = index.declaration_event(enclosing.source_ref)
        return false unless owner_event && owner_event.not_nil!.callable_owner_category.root? &&
                            root_function_or_method?(owner_event.not_nil!) &&
                            owner_event.not_nil!.lexical_owner.nil? && owner_event.not_nil!.receiver.nil? &&
                            owner_event.not_nil!.receiver_category.none? && owner_event.not_nil!.visibility.public? &&
                            owner_event.not_nil!.generic_parameter_list.nil?
        declaration = sources.resolve(owner_event.not_nil!.declaration)
        body_ref = declaration.children.last?
        return false unless body_ref
        tree = sources.tree_for(enclosing.source_ref.unit_key)
        body = tree.resolve(body_ref.not_nil!)
        body_kind_valid = owner_event.not_nil!.declaration_kind.function? ? body.kind.function_body? : body.kind.method_body?
        return false unless body_kind_valid
        call = sources.resolve(site.call)
        return false unless body.span.start_byte <= call.span.start_byte && call.span.end_byte <= body.span.end_byte
      else
        return false unless site.enclosing_callable_category.not_callable?
      end
      true
    rescue ArgumentError | IndexError
      false
    end

    private def self.root_function_or_method?(event : ProjectDeclarationEvent) : Bool
      (event.declaration_kind.function? && event.syntax_kind.function_def?) ||
        (event.declaration_kind.method? && event.syntax_kind.method_def?)
    end

    private def self.valid_type_key?(
      key : ProjectHirTypeKey,
      index : ProjectCallableIndex,
      sources : ProjectHirSourceSnapshot,
      site : ProjectDeclarationCallSite,
    ) : Bool
      return ProjectHirTypeKey.supported?(key) if key.class == ProjectHirPrimitiveTypeKey
      variable = key.as?(ProjectHirForallTypeVariableKey)
      return false unless variable
      variable = variable.not_nil!
      # A valid ordinal elsewhere in the same capture does not put that
      # formal in scope at an Adamas call. Preserve Crystal's supplied-key API.
      if sources.tree_for(site.call.source_ref.unit_key).language_profile.experimental_adamas?
        return false unless site.enclosing_callable.try(&.source_ref) == variable.declaration_ref
      end
      event = index.declaration_event(variable.declaration_ref)
      return false unless event && event.not_nil!.generic_callable?
      ProjectHirFormalShape.valid_formal_ordinal?(event.not_nil!, sources, variable.position)
    rescue ArgumentError | IndexError
      false
    end

    private def self.same_optional_handle?(
      left : ProjectHirNodeHandle?,
      right : ProjectHirNodeHandle?,
    ) : Bool
      return true if left.nil? && right.nil?
      return false unless left && right
      left.not_nil!.same?(right.not_nil!)
    end

    private def self.applicability_unknown(
      site : ProjectDeclarationCallSite,
      candidate_ref : ProjectNominalNodeRef,
      reason : ProjectHirFormalUnknownReason,
      additional_barriers : Array(ProjectNominalNodeRef) = [] of ProjectNominalNodeRef,
    ) : ProjectHirFormalApplicabilityUnknown
      barriers = ([site.call.source_ref, candidate_ref] + additional_barriers).uniq
      ProjectHirFormalApplicabilityUnknown.new(site, candidate_ref, reason, barriers)
    end
  end
end
