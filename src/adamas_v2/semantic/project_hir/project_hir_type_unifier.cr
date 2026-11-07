require "./project_hir_typed_call_types"

module AdamasV2
  # Formal applicability for one exact source-owned root call and callable
  # declaration. This is not overload resolution or body/result checking.
  class ProjectHirTypeUnifier
    def self.match_formals(
      index : ProjectCallableIndex,
      site : ProjectDeclarationCallSite,
      template : ProjectCallableCandidateTemplate,
      actual_type_keys : Array(ProjectHirTypeKey),
      sources : ProjectHirSourceSnapshot,
    ) : ProjectHirFormalApplicability
      event = template.event
      candidate_ref = event.source_ref

      unless index.class == ProjectCallableIndex && sources.class == ProjectHirSourceSnapshot &&
             index.sources.same?(sources) && index.owns_call_site?(site) &&
             index.inventory.events.any? { |candidate| candidate.same?(event) }
        return applicability_unknown(site, candidate_ref, ProjectHirFormalUnknownReason::CandidateVisibilityUnknown)
      end

      unless valid_root_call_context?(index, site, sources)
        return applicability_unknown(site, candidate_ref, ProjectHirFormalUnknownReason::UnsupportedBindingForm)
      end

      unless valid_root_candidate?(event, site, sources) &&
             template.declaration.source_ref == event.declaration.source_ref &&
             same_optional_handle?(template.signature, event.signature)
        return applicability_unknown(site, candidate_ref, ProjectHirFormalUnknownReason::CandidateVisibilityUnknown)
      end

      shape = formal_shape(event, sources)
      return applicability_unknown(site, candidate_ref, ProjectHirFormalUnknownReason::UnsupportedFormalType) unless shape

      call_node = sources.resolve(site.call)
      argument_refs = call_node.children
      return applicability_unknown(site, candidate_ref, ProjectHirFormalUnknownReason::UnsupportedBindingForm) unless argument_refs.size == site.call_children.size &&
                                                                                                                      argument_refs.each_with_index.all? do |ref, position|
                                                                                                                        handle = site.call_children[position]?
                                                                                                                        handle && handle.not_nil!.source_ref == ProjectNominalNodeRef.new(
                                                                                                                          site.call.source_ref.unit_key,
                                                                                                                          site.call.source_ref.source_revision,
                                                                                                                          site.call.source_ref.arena_id,
                                                                                                                          ref
                                                                                                                        ) && !sources.resolve(handle.not_nil!).kind.named_argument? &&
                                                                                                                        !sources.resolve(handle.not_nil!).kind.block_argument? &&
                                                                                                                        !sources.resolve(handle.not_nil!).kind.call_argument_splat?
                                                                                                                      end

      unless actual_type_keys.size == argument_refs.size && actual_type_keys.all? { |key| valid_type_key?(key, index, sources) }
        return applicability_unknown(site, candidate_ref, ProjectHirFormalUnknownReason::UnsupportedBindingForm)
      end

      if argument_refs.size != shape.parameter_positions.size
        return ProjectHirFormalNotApplicable.new(
          site,
          candidate_ref,
          ProjectHirFormalNotApplicableReason::ArityMismatch
        )
      end

      bindings_by_position = {} of Int32 => ProjectHirTypeKey
      shape.parameter_positions.each_with_index do |forall_position, argument_index|
        actual_type = actual_type_keys[argument_index]
        if existing = bindings_by_position[forall_position]?
          unless existing == actual_type
            return ProjectHirFormalNotApplicable.new(
              site,
              candidate_ref,
              ProjectHirFormalNotApplicableReason::RepeatedTypeVariableMismatch
            )
          end
        else
          bindings_by_position[forall_position] = actual_type
        end
      end

      unless bindings_by_position.size == shape.forall_variables.size
        return applicability_unknown(site, candidate_ref, ProjectHirFormalUnknownReason::UnsupportedFormalType)
      end

      ordered_bindings = shape.forall_variables.map do |variable|
        argument = bindings_by_position[variable.position]?
        return applicability_unknown(site, candidate_ref, ProjectHirFormalUnknownReason::UnsupportedFormalType) unless argument
        ProjectHirTypeBinding.new(variable, argument.not_nil!)
      end
      mapping = argument_refs.each_index.map do |position|
        ProjectHirFormalArgumentMapping.new(position.to_i32, position.to_i32)
      end.to_a
      ProjectHirFormalApplicable.new(site, candidate_ref, ordered_bindings, [] of ProjectHirValueBinding, mapping)
    rescue ArgumentError | IndexError
      applicability_unknown(site, template.event.source_ref, ProjectHirFormalUnknownReason::UnsupportedBindingForm)
    end

    private class FormalShape
      getter forall_variables : Array(ProjectHirForallTypeVariableKey)
      getter parameter_positions : Array(Int32)

      def initialize(@forall_variables : Array(ProjectHirForallTypeVariableKey), @parameter_positions : Array(Int32))
      end
    end

    private def self.formal_shape(
      event : ProjectDeclarationEvent,
      sources : ProjectHirSourceSnapshot,
    ) : FormalShape?
      signature_handle = event.signature
      forall_handle = event.callable_forall_list
      return nil unless signature_handle && forall_handle

      signature = sources.resolve(signature_handle.not_nil!)
      forall_node = sources.resolve(forall_handle.not_nil!)
      return nil unless signature.kind.method_signature? && forall_node.kind.forall_type_parameter_list?
      return nil unless signature.children.last? == forall_handle.not_nil!.source_ref.node_ref
      return nil unless signature_handle.not_nil!.source_ref.unit_key == forall_handle.not_nil!.source_ref.unit_key

      tree = sources.tree_for(signature_handle.not_nil!.source_ref.unit_key)
      forall_children = forall_node.children
      return nil if forall_children.empty?

      names = [] of String
      forall_children.each do |ref|
        parameter = tree.resolve(ref)
        return nil unless parameter.kind.type_parameter? && parameter.name && parameter.children.empty?
        names << parameter.name.not_nil!
      end
      return nil unless names.uniq.size == names.size

      variables = names.each_with_index.map do |_name, position|
        ProjectHirForallTypeVariableKey.new(event.declaration.source_ref, position.to_i32)
      end.to_a

      signature_prefix = signature.children[0...-1]
      parameter_refs = [] of NodeRef
      saw_result = false
      signature_prefix.each_with_index do |ref, position|
        node = tree.resolve(ref)
        if node.kind.method_parameter? && !saw_result
          parameter_refs << ref
        else
          saw_result = true
          return nil unless position == signature_prefix.size - 1 && type_syntax_node?(node.kind)
        end
      end

      parameter_positions = [] of Int32
      parameter_refs.each do |ref|
        parameter = tree.resolve(ref)
        return nil unless parameter.children.size == 1 && parameter.external_parameter_name.nil?
        restriction = tree.resolve(parameter.children.first)
        return nil unless restriction.kind.path? && !restriction.path_is_absolute && restriction.children.size == 1
        segment = tree.resolve(restriction.children.first)
        return nil unless segment.kind.path_segment? && segment.children.empty? && segment.name
        position = names.index(segment.name.not_nil!)
        return nil unless position
        parameter_positions << position.not_nil!.to_i32
      end

      return nil if parameter_positions.empty?
      FormalShape.new(variables, parameter_positions)
    rescue ArgumentError | IndexError
      nil
    end

    private def self.valid_root_candidate?(
      event : ProjectDeclarationEvent,
      site : ProjectDeclarationCallSite,
      sources : ProjectHirSourceSnapshot,
    ) : Bool
      root = sources.nominal_index.root_namespace_ref
      return false unless root_function_or_method?(event) &&
                          event.callable_owner_category.root? && event.lexical_owner.nil? &&
                          event.lexical_owner_namespace.owned_by?(sources.nominal_index.identity) &&
                          event.lexical_owner_namespace.id == root.id && event.receiver_category.none? &&
                          event.receiver.nil? && event.visibility.public? && event.generic_parameter_list.nil? &&
                          site.name && event.name == site.name.not_nil!

      declaration = sources.resolve(event.declaration)
      signature = event.signature
      return false unless signature &&
                          declaration.children.includes?(signature.not_nil!.source_ref.node_ref)
      signature_node = sources.resolve(signature.not_nil!)
      valid_signature = if event.declaration_kind.function?
                          declaration.kind.function_def? && signature_node.kind.function_signature? && event.callable_forall_list.nil?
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
        owner_event = index.inventory.events.find { |event| event.declaration.source_ref == enclosing.source_ref }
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
    ) : Bool
      return true if key.class == ProjectHirPrimitiveTypeKey
      variable = key.as?(ProjectHirForallTypeVariableKey)
      return false unless variable
      variable = variable.not_nil!
      event = index.inventory.events.find { |candidate| candidate.source_ref == variable.declaration_ref }
      return false unless event && event.not_nil!.callable_forall_list
      list = event.not_nil!.callable_forall_list.not_nil!
      node = sources.resolve(list)
      return false unless node.kind.forall_type_parameter_list?
      child_ref = node.children[variable.position]?
      return false unless child_ref
      parameter = sources.tree_for(list.source_ref.unit_key).resolve(child_ref.not_nil!)
      parameter.kind.type_parameter? && !parameter.name.nil? && parameter.children.empty?
    rescue ArgumentError | IndexError
      false
    end

    private def self.type_syntax_node?(kind : SyntaxNodeKind) : Bool
      kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::GenericType, SyntaxNodeKind::NilableType,
        SyntaxNodeKind::GroupedType, SyntaxNodeKind::UnionType)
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
