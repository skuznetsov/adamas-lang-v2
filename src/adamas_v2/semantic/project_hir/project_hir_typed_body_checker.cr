require "./project_hir_typed_call_types"
require "./project_hir_primitive_authority"
require "./adamas_scalar_generic_body"
require "../project_callable_index"
require "../project_callable_candidate_catalog_types"
require "../project_declaration_call_site"
require "../../compiler/pinned_crystal_source_environment"
require "../../frontend/callable_type_formals"

module AdamasV2
  # Checks only one source-owned callable body under a supplied, source-
  # consistent provisional instantiation. This does not select candidates,
  # prove actual call-argument types, or produce Ready evidence.
  class ProjectHirTypedBodyChecker
    PROFILE_ID = "cold-typed-call-v1"

    def self.check(
      index : ProjectCallableIndex,
      sources : ProjectHirSourceSnapshot,
      site : ProjectDeclarationCallSite,
      template : ProjectCallableCandidateTemplate,
      formal : ProjectHirFormalApplicable,
      key : ProjectHirProvisionalMethodInstanceKey,
      authority : ProjectHirPrimitiveAuthority,
      environment : PinnedCrystalSourceEnvironment,
    ) : ProjectHirBodyCheck
      blockers = [] of ProjectNominalNodeRef
      blockers << site.call.source_ref if site.class == ProjectDeclarationCallSite
      return unknown(blockers) unless index.class == ProjectCallableIndex && sources.class == ProjectHirSourceSnapshot
      return unknown(blockers) unless index.sources.same?(sources)
      return unknown(blockers) unless site.class == ProjectDeclarationCallSite && index.owns_call_site?(site)
      return unknown(blockers) unless template.class == ProjectCallableCandidateTemplate
      return unknown(blockers) unless formal.class == ProjectHirFormalApplicable
      return unknown(blockers) unless key.class == ProjectHirProvisionalMethodInstanceKey
      return unknown(blockers) unless authority.class == ProjectHirPrimitiveAuthority
      return unknown(blockers) unless environment.class == PinnedCrystalSourceEnvironment
      return unknown(blockers) unless formal.call_site.same?(site)
      return unknown(blockers) unless template.event.class == ProjectDeclarationEvent

      event = template.event
      issued_event = index.inventory.events.find { |candidate| candidate.same?(event) }
      return unknown(blockers) unless issued_event
      return unknown(blockers) unless event.source_ref == formal.candidate_declaration_ref &&
                                      event.source_ref == key.method_declaration_ref
      return unknown(blockers) unless formal.candidate_declaration_ref == event.source_ref
      return unknown(blockers) unless key.semantic_options.profile_id == PROFILE_ID &&
                                      key.semantic_options.language_version == environment.profile.crystal_version
      return unknown(blockers) unless key.substituted_receiver_type.nil? &&
                                      key.block_contract.class == ProjectHirBlockContractKey &&
                                      key.block_contract.kind.no_block? &&
                                      key.value_bindings.empty? && formal.value_bindings.empty?

      begin
        ProjectHirPrimitiveAuthority.assert_bound_to!(authority, sources, environment)
      rescue ArgumentError | IndexError | TypeCastError
        return unknown(blockers)
      end

      tree = sources.tree_for(event.source_ref.unit_key)
      declaration = sources.resolve(event.declaration)
      return unknown([event.source_ref]) unless supported_root_callable?(event, declaration)
      return unknown([event.source_ref]) unless template.declaration.source_ref == event.declaration.source_ref
      return unknown([event.source_ref]) unless sources.resolve(template.declaration).same?(declaration)

      signature_handle = event.signature
      body_handle = template.body
      return unknown([event.source_ref]) unless signature_handle && body_handle
      return unknown([event.source_ref]) unless template.signature &&
                                                template.signature.not_nil!.source_ref == signature_handle.not_nil!.source_ref

      signature_node = sources.resolve(signature_handle.not_nil!)
      body_node = sources.resolve(body_handle.not_nil!)
      expected_signature_kind = event.declaration_kind.function? ? SyntaxNodeKind::FunctionSignature : SyntaxNodeKind::MethodSignature
      expected_body_kind = event.declaration_kind.function? ? SyntaxNodeKind::FunctionBody : SyntaxNodeKind::MethodBody
      return unknown([event.source_ref]) unless signature_node.kind == expected_signature_kind && body_node.kind == expected_body_kind
      return unknown([event.source_ref]) unless declaration.children.includes?(signature_node.ref) &&
                                                declaration.children.includes?(body_node.ref)

      parsed_signature = signature_layout(sources, event, signature_handle.not_nil!, signature_node)
      return unknown([event.source_ref]) unless parsed_signature
      parameter_handles, result_handle, type_variable_names = parsed_signature

      source_parameter_types = [] of ProjectHirTypeKey
      parameter_names = [] of String
      parameter_handles.each do |parameter_handle|
        parameter_node = sources.resolve(parameter_handle)
        expected_parameter_kind = event.declaration_kind.function? ? SyntaxNodeKind::Parameter : SyntaxNodeKind::MethodParameter
        return unknown([parameter_handle.source_ref]) unless parameter_node.kind == expected_parameter_kind &&
                                                             parameter_node.children.size == 1 && parameter_node.name
        annotation_handle = sources.handle(event.source_ref.unit_key, tree, parameter_node.children.first)
        annotation_type = source_type_key(sources, authority, annotation_handle, event.source_ref, type_variable_names)
        return unknown([annotation_handle.source_ref]) unless annotation_type
        parameter_names << parameter_node.name.not_nil!
        source_parameter_types << annotation_type.not_nil!
      end
      return unknown([event.source_ref]) unless parameter_names.uniq.size == parameter_names.size

      bindings = key.type_bindings
      return unknown([event.source_ref]) unless bindings == formal.type_bindings
      expected_forall_positions = source_parameter_types.compact_map do |type_key|
        variable = type_key.as?(ProjectHirForallTypeVariableKey)
        variable.try(&.position)
      end.uniq.sort
      return unknown([event.source_ref]) unless bindings.size == expected_forall_positions.size
      return unknown([event.source_ref]) unless bindings.each_with_index.all? do |binding, index|
                                                  expected_variable = ProjectHirForallTypeVariableKey.new(event.source_ref, expected_forall_positions[index])
                                                  binding.class == ProjectHirTypeBinding && binding.parameter == expected_variable &&
                                                  primitive_type_key?(binding.argument)
                                                end

      binding_by_position = {} of Int32 => ProjectHirTypeKey
      bindings.each do |binding|
        binding_by_position[binding.parameter.position] = binding.argument
      end
      substituted_parameter_types = source_parameter_types.map do |type_key|
        if variable = type_key.as?(ProjectHirForallTypeVariableKey)
          binding_by_position[variable.position]?
        else
          type_key
        end
      end
      return unknown([event.source_ref]) if substituted_parameter_types.any?(&.nil?)

      mapping = key.formal_argument_mapping
      return unknown([site.call.source_ref]) unless mapping == formal.formal_argument_mapping
      return unknown([site.call.source_ref]) unless mapping.size == parameter_handles.size &&
                                                    key.argument_type_keys.size == parameter_handles.size &&
                                                    key.argument_type_keys.all? { |argument_type| primitive_type_key?(argument_type) } &&
                                                    mapping.each_with_index.all? do |entry, position|
                                                      entry.class == ProjectHirFormalArgumentMapping && entry.formal_position == position &&
                                                      entry.actual_argument_index == position
                                                    end
      return unknown([site.call.source_ref]) unless key.argument_type_keys.each_with_index.all? do |argument_type, position|
                                                      argument_type == substituted_parameter_types[position].not_nil!
                                                    end
      return unknown([site.call.source_ref]) unless supported_direct_call_site?(sources, site, event, parameter_handles.size)

      if tree.language_profile.experimental_adamas? && event.generic_callable? && !event.callable_forall_list
        proof = AdamasScalarGenericBody.new(index).check(event.declaration)
        if proof.is_a?(AdamasScalarGenericBody::Issue)
          return unknown([proof.node.source_ref]) if proof.unsupported
          diagnostic = ProjectHirTypedCallDiagnostic.new("AdamasScalarGenericBody", proof.node.source_ref, proof.message)
          return ProjectHirBodyDiagnostic.new(diagnostic)
        end
        # Preserve every inner obligation in operand-first order. A rigid
        # signature match supplies no executable body or macro evidence.
        requests = proof.calls.map { |call| ProjectHirPendingNestedCallRequest.new(call.call_site, call, key) }
        unless requests.empty?
          dependencies = ProjectHirTypedCallDependencySet.new(
            [] of ProjectHirCandidateSetDependency, [] of ProjectHirNestedCallDependency
          )
          return ProjectHirBodyPending.new(dependencies, requests)
        end
      end

      declared_result = source_type_key(sources, authority, result_handle, event.source_ref, type_variable_names)
      return unknown([result_handle.source_ref]) unless declared_result
      substituted_result = if variable = declared_result.not_nil!.as?(ProjectHirForallTypeVariableKey)
                             binding_by_position[variable.position]?
                           else
                             declared_result
                           end
      return unknown([result_handle.source_ref]) unless substituted_result
      return unknown([result_handle.source_ref]) unless primitive_type_key?(substituted_result.not_nil!)

      body_statements = body_node.children
      return unknown([body_handle.source_ref]) if body_statements.empty? || body_statements.size != 1
      body_root = sources.handle(event.source_ref.unit_key, tree, body_statements.first)
      body_root_node = sources.resolve(body_root)
      body_expressions = if body_root_node.kind.expressions?
                           body_root_node.children.map { |ref| sources.handle(event.source_ref.unit_key, tree, ref) }
                         else
                           [body_root]
                         end
      return unknown([body_handle.source_ref]) if body_expressions.empty?
      return unknown([body_handle.source_ref]) unless body_expressions.each_with_index.all? do |expression_handle, position|
                                                        !sources.resolve(expression_handle).kind.return? || position == body_expressions.size - 1
                                                      end

      parameter_types = {} of String => ProjectHirTypeKey
      parameter_names.each_with_index do |name, position|
        parameter_types[name] = substituted_parameter_types[position].not_nil!
      end

      pending = [] of ProjectHirPendingNestedCallRequest
      final_type : ProjectHirTypeKey? = nil
      body_expressions.each_with_index do |expression_handle, position|
        expression_node = sources.resolve(expression_handle)
        is_final = position == body_expressions.size - 1
        value_handle = expression_handle
        if expression_node.kind.return?
          return unknown([expression_handle.source_ref]) unless is_final && expression_node.children.size == 1
          value_handle = sources.handle(event.source_ref.unit_key, tree, expression_node.children.first)
        end

        expression_type = type_expression(sources, index, authority, value_handle, parameter_types)
        case expression_type
        when ProjectHirTypeKey
          final_type = expression_type if is_final
        when ProjectHirPendingNestedCallRequest
          pending << expression_type
        when ProjectHirBodyUnknown
          return expression_type
        else
          return unknown([expression_handle.source_ref])
        end
      end

      unless pending.empty?
        dependencies = ProjectHirTypedCallDependencySet.new(
          [] of ProjectHirCandidateSetDependency,
          [] of ProjectHirNestedCallDependency
        )
        return ProjectHirBodyPending.new(dependencies, pending)
      end
      return unknown([body_handle.source_ref]) unless final_type
      return ProjectHirBodyDiagnostic.new(
        ProjectHirTypedCallDiagnostic.new(
          "DeclaredResultMismatch",
          result_handle.source_ref,
          "body result type differs from the source-declared result type"
        )
      ) unless final_type.not_nil! == substituted_result.not_nil!

      ProjectHirBodyChecked.new(
        final_type.not_nil!,
        ProjectHirTypedCallDependencySet.new(
          [] of ProjectHirCandidateSetDependency,
          [] of ProjectHirNestedCallDependency
        )
      )
    rescue ArgumentError | IndexError | TypeCastError
      unknown([] of ProjectNominalNodeRef)
    end

    private def self.supported_root_callable?(event : ProjectDeclarationEvent, declaration : SyntaxNode) : Bool
      return false unless event.callable_owner_category.root? && event.receiver_category.none? && event.receiver.nil? &&
                          event.lexical_owner.nil? && event.generic_parameter_list.nil? &&
                          event.declaration_kind.in?(ProjectDeclarationKind::Function, ProjectDeclarationKind::Method)
      return false unless declaration.kind == event.syntax_kind
      event.declaration_kind.function? ? declaration.kind.function_def? : declaration.kind.method_def?
    end

    private def self.signature_layout(
      sources : ProjectHirSourceSnapshot,
      event : ProjectDeclarationEvent,
      signature_handle : ProjectHirNodeHandle,
      signature : SyntaxNode,
    ) : Tuple(Array(ProjectHirNodeHandle), ProjectHirNodeHandle, Array(String))?
      tree = sources.tree_for(event.source_ref.unit_key)
      return nil unless signature_handle.source_ref.unit_key == event.source_ref.unit_key &&
                        signature_handle.source_ref.node_ref == signature.ref
      refs = signature.children.dup
      type_variable_names = [] of String
      formal_refs = CallableTypeFormals.refs(tree, signature)
      formal_handles = event.callable_type_formal_refs
      return nil unless formal_refs == formal_handles.map(&.source_ref.node_ref)
      formal_handles.each do |handle|
        return nil unless handle.source_ref.unit_key == event.source_ref.unit_key
        sources.resolve(handle)
      end

      if signature.kind.method_signature? && refs.last?.try { |ref| tree.resolve(ref).kind.forall_type_parameter_list? }
        forall_ref = refs.pop
        forall_node = tree.resolve(forall_ref)
        return nil unless forall_node.children.size > 0 && event.callable_forall_list &&
                          event.callable_forall_list.not_nil!.source_ref.node_ref == forall_ref
        forall_node.children.each do |ref|
          parameter = tree.resolve(ref)
          return nil unless parameter.kind.type_parameter? && parameter.children.empty? && parameter.name && !parameter.name.not_nil!.empty?
          type_variable_names << parameter.name.not_nil!
        end
        return nil unless type_variable_names.uniq.size == type_variable_names.size
      elsif event.callable_forall_list
        return nil
      elsif !formal_refs.empty?
        formal_refs.each do |ref|
          formal = tree.resolve(ref)
          return nil unless formal.kind.path_segment? && formal.children.empty? && formal.name && !formal.name.not_nil!.empty?
          type_variable_names << formal.name.not_nil!
        end
        return nil unless type_variable_names.uniq.size == type_variable_names.size
      end

      parameter_kind = event.declaration_kind.function? ? SyntaxNodeKind::Parameter : SyntaxNodeKind::MethodParameter
      parameters = [] of ProjectHirNodeHandle
      while refs.first?.try { |ref| tree.resolve(ref).kind == parameter_kind }
        parameters << sources.handle(event.source_ref.unit_key, tree, refs.shift)
      end
      return nil unless refs.size == 1
      result_ref = refs.first
      result_node = tree.resolve(result_ref)
      return nil unless result_node.kind.path?
      result_handle = sources.handle(event.source_ref.unit_key, tree, result_ref)
      {parameters, result_handle, type_variable_names}
    end

    private def self.source_type_key(
      sources : ProjectHirSourceSnapshot,
      authority : ProjectHirPrimitiveAuthority,
      handle : ProjectHirNodeHandle,
      declaration_ref : ProjectNominalNodeRef,
      forall_names : Array(String),
    ) : ProjectHirTypeKey?
      node = sources.resolve(handle)
      return nil unless node.kind.path? && node.children.size == 1
      tree = sources.tree_for(handle.source_ref.unit_key)
      segment = tree.resolve(node.children.first)
      return nil unless segment.kind.path_segment? && segment.children.empty? && segment.name

      if node.path_is_absolute
        case resolution = authority.resolve_type_annotation(handle)
        when ProjectHirPrimitiveKnown
          evidence = resolution.evidence
          ProjectHirPrimitiveAuthority.assert_issued_current!(authority, evidence)
          return nil unless evidence.role.type_annotation?
          return ProjectHirPrimitiveTypeKey.new(evidence.primitive_type)
        when ProjectHirPrimitiveUnknown
          return nil
        else
          return nil
        end
      end

      name = CallableTypeFormals.bare_name(tree, node)
      return nil unless name
      position = forall_names.index(name.not_nil!)
      return nil unless position
      ProjectHirForallTypeVariableKey.new(declaration_ref, position)
    end

    private def self.primitive_type_key?(key : ProjectHirTypeKey) : Bool
      key.class == ProjectHirPrimitiveTypeKey
    end

    private def self.supported_direct_call_site?(
      sources : ProjectHirSourceSnapshot,
      site : ProjectDeclarationCallSite,
      event : ProjectDeclarationEvent,
      argument_count : Int32,
    ) : Bool
      return false unless site.class == ProjectDeclarationCallSite &&
                          site.invocation_kind.call? && site.block.nil? &&
                          site.call_form.try(&.parenthesized_direct?) == true &&
                          site.invocation.source_ref == site.call.source_ref &&
                          site.call_form == sources.resolve(site.call).call_form &&
                          site.name == event.name
      call = sources.resolve(site.call)
      return false unless call.kind.call? && call.name == event.name
      child_handles = site.call_children
      return false unless child_handles.size == call.children.size && child_handles.each_with_index.all? do |child, index|
                            argument = sources.resolve(child)
                            child.source_ref.node_ref == call.children[index] &&
                            !argument.kind.named_argument? && !argument.kind.block_argument?
                          end
      return false unless call.children.size == argument_count
      true
    end

    private def self.type_expression(
      sources : ProjectHirSourceSnapshot,
      index : ProjectCallableIndex,
      authority : ProjectHirPrimitiveAuthority,
      handle : ProjectHirNodeHandle,
      parameter_types : Hash(String, ProjectHirTypeKey),
    ) : ProjectHirTypeKey | ProjectHirPendingNestedCallRequest | ProjectHirBodyUnknown
      node = sources.resolve(handle)
      if node.kind.var? && node.children.empty? && node.name
        return parameter_types[node.name.not_nil!]? || unknown([handle.source_ref])
      end

      if node.kind.number_literal? || node.kind.bool_literal?
        case resolution = authority.resolve_literal(handle)
        when ProjectHirPrimitiveKnown
          evidence = resolution.evidence
          ProjectHirPrimitiveAuthority.assert_issued_current!(authority, evidence)
          return unknown([handle.source_ref]) unless evidence.role.literal?
          return ProjectHirPrimitiveTypeKey.new(evidence.primitive_type)
        when ProjectHirPrimitiveUnknown
          return ProjectHirBodyUnknown.new(ProjectHirBodyCheckUnknownReason::UnsupportedPrimitiveBinding, [handle.source_ref])
        else
          return ProjectHirBodyUnknown.new(ProjectHirBodyCheckUnknownReason::UnsupportedPrimitiveBinding, [handle.source_ref])
        end
      end

      if node.kind.call? && node.call_form.try(&.parenthesized_direct?) == true
        nested_site = index.call_site_for_call(handle)
        return unknown([handle.source_ref]) unless nested_site && index.owns_call_site?(nested_site.not_nil!)
        return unknown([handle.source_ref]) unless nested_site.not_nil!.call_form.try(&.parenthesized_direct?) == true &&
                                                   nested_site.not_nil!.block.nil? &&
                                                   nested_site.not_nil!.invocation_kind.call? &&
                                                   nested_site.not_nil!.invocation.source_ref == handle.source_ref
        return ProjectHirPendingNestedCallRequest.new(nested_site.not_nil!)
      end

      unknown([handle.source_ref])
    end

    private def self.unknown(blockers : Array(ProjectNominalNodeRef)) : ProjectHirBodyUnknown
      ProjectHirBodyUnknown.new(ProjectHirBodyCheckUnknownReason::UnsupportedBodyNode, blockers)
    end
  end
end
