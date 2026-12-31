require "../frontend/callable_type_formals"
require "../semantic/project_hir/adamas_scalar_generic_body"
require "../semantic/project_hir/project_hir_private_generic_signature"

module AdamasV2
  # Source syntax and ownership checks kept separate from scalar closure
  # validation. Parent indexes are built once per sealed unit, rather than
  # rescanning a whole syntax tree for every reached method.
  class ProjectNativeCallGraphSourceValidator
    private def initialize
    end

    def self.parent_indexes(
      origins : ProjectSourceOrigins,
      budget : ScalarCompileBudget,
    ) : Hash(SourceUnitKey, Hash(NodeRef, NodeRef))
      indexes = {} of SourceUnitKey => Hash(NodeRef, NodeRef)
      origins.origins.each do |origin|
        tree = origin.tree
        index = {} of NodeRef => NodeRef
        tree.nodes.each do |node|
          node.children.each { |child| index[child] = node.ref }
        end
        root_span = tree.resolve(tree.root).span
        charge!(budget, root_span, tree.nodes.size.to_i64)
        indexes[origin.unit_key] = index
      end
      indexes
    end

    # Rebuild symbolic evidence independently of the selection session.
    # Ordinary graphs need no second callable index. A source call has one
    # declaration target even when it occurs in multiple concrete bodies.
    class GenericCalls
      @checker : AdamasScalarGenericBody?
      @index : ProjectCallableIndex?

      def initialize(@bridge : ProjectHirNativeSourceBridge)
        @targets = {} of NodeRef => ProjectNominalNodeRef
      end

      def check!(entry : ProjectNativeCallGraphCallable) : Nil
        checker = @checker ||= AdamasScalarGenericBody.new(callable_index)
        proof = checker.check(entry.declaration)
        raise ArgumentError.new(proof.message) if proof.is_a?(AdamasScalarGenericBody::Issue)
        expected = proof.calls.map do |application|
          ref = application.call_site.call.source_ref.node_ref
          @targets[ref] = application.candidate_declaration_ref
          ref
        end
        actual = entry.body.nodes.select(&.kind.function_call?).map(&.function_syntax_ref)
        raise ArgumentError.new("graph generic body differs from its symbolic calls") unless expected == actual
      end

      def check_target!(call : NodeRef, declaration : ProjectHirNodeHandle) : Nil
        if target = @targets[call]?
          raise ArgumentError.new("graph generic target differs from its symbolic declaration") unless target == declaration.source_ref
        end
      end

      # Reconstruct the declaration proof from the sealed snapshot. The
      # untrusted payload is the concrete signature and lowered scalar tree.
      def check_private_forwarder!(entry : ProjectNativeCallGraphCallable) : Nil
        index = callable_index
        source_ref = entry.declaration.source_ref
        event = index.declaration_event(source_ref)
        proof = event && index.private_signature(event).as?(ProjectHirPrivateGenericSignature)
        unless event && proof && index.unique_callable?(event) && entry.origin.same?(@bridge.source_origins.root_origin) &&
               entry.definition_ref.source_ref == proof.declaration.source_ref && entry.body_ref.source_ref == proof.body.source_ref
          raise ArgumentError.new("private generic graph declaration requires a unique same-unit HIR signature")
        end
        types = entry.parameter_types
        unless types.size == 1 && (types.first.int32? || types.first.bool?) && entry.result_type == types.first
          raise ArgumentError.new("private generic graph result must equal its one Int32 or Bool formal")
        end

        # Both spellings lower to Sequence(LocalRead(0)). A constant with
        # the correct type and a span inside the method is not equivalent.
        name = index.sources.resolve(proof.parameter).name
        span = index.sources.resolve(proof.expression).span
        scalar = entry.body
        root = scalar.resolve(scalar.root)
        read = root.children.first?.try { |ref| scalar.resolve(ref) }
        unless scalar.nodes.size == 2 && scalar.local_count == 1 && scalar.local_names == [name] &&
               scalar.local_types == types && root.kind.sequence? && root.children.size == 1 &&
               read && read.kind.local_read? && read.local_slot == 0 && read.name == name && read.children.empty? &&
               read.span.start_byte == span.start_byte && read.span.end_byte == span.end_byte &&
               scalar.value_type(read.ref) == types.first && scalar.result_type == types.first
          raise ArgumentError.new("private generic graph scalar body must be the exact parameter read")
        end
      end

      private def callable_index : ProjectCallableIndex
        @index ||= ProjectCallableIndex.from_snapshot(@bridge.hir_snapshot)
      end
    end

    def self.validate_entry_shape!(
      bridge : ProjectHirNativeSourceBridge,
      entry : ProjectNativeCallGraphCallable,
      definition : SyntaxNode,
      body : SyntaxNode,
      parents : Hash(NodeRef, NodeRef),
      generic_calls : GenericCalls = GenericCalls.new(bridge),
    ) : Nil
      tree = entry.origin.tree
      case entry.reference
      when FunctionRef
        private_root_method = definition.kind.method_def? && private_root_method_wrapper?(tree, definition, parents)
        unless direct_root_statement?(tree, definition.ref, parents) || private_root_method
          raise ArgumentError.new("graph FunctionRef must identify a direct-root callable")
        end
        children = definition.children
        if definition.kind.function_def?
          raise ArgumentError.new("graph FunctionDef body handle differs from its exact body child") unless children.size == 2 && children.last == body.ref && body.kind.function_body?
          signature = tree.resolve(children.first)
          raise ArgumentError.new("graph FunctionDef has an unsupported signature shape") unless signature.kind.function_signature? && !signature.children.empty?
          signature_nodes = signature.children.map { |ref| tree.resolve(ref) }
          raise ArgumentError.new("graph FunctionDef signature differs from checked parameter count") unless signature_nodes.size == entry.parameter_count + 1
          params = signature_nodes[0...-1]
          result = signature_nodes.last
          params.each_with_index do |parameter, index|
            unless parameter.kind.parameter? && parameter.children.size == 1 && int32_type_syntax?(tree, tree.resolve(parameter.children.first))
              raise ArgumentError.new("graph callable formals must declare explicit ::Int32")
            end
            raise ArgumentError.new("graph callable formal type differs from checked signature") unless entry.parameter_types[index].int32?
          end
          validate_optional_result!(tree, result, entry.result_type, "graph root callable")
        elsif definition.kind.method_def? && private_root_method
          generic_calls.check_private_forwarder!(entry)
        elsif definition.kind.method_def?
          raise ArgumentError.new("graph root MethodDef must have no receiver") unless children.size == 2 &&
                                                                                       definition.visibility.nil? && !definition.is_abstract && !definition.path_is_absolute
          raise ArgumentError.new("graph root MethodDef body handle differs from its exact body child") unless children.last == body.ref && body.kind.method_body?
          signature = tree.resolve(children.first)
          raise ArgumentError.new("graph root MethodDef has an unsupported signature shape") unless signature.kind.method_signature?
          signature_nodes = signature.children.map { |ref| tree.resolve(ref) }
          forall_node = if signature_nodes.last?.try(&.kind.forall_type_parameter_list?)
                          signature_nodes.pop
                        else
                          nil
                        end
          raise ArgumentError.new("graph root MethodDef has an unsupported type-parameter suffix") if signature_nodes.any?(&.kind.type_parameter_list?)
          params = [] of SyntaxNode
          signature_nodes.each { |node| break unless node.kind.method_parameter?; params << node }
          result = if params.size < signature_nodes.size
                     raise ArgumentError.new("graph root MethodDef has an unsupported result suffix") unless params.size + 1 == signature_nodes.size
                     signature_nodes.last
                   else
                     nil
                   end
          raise ArgumentError.new("graph root MethodDef signature differs from checked parameter count") unless params.size == entry.parameter_count
          if forall_node || !CallableTypeFormals.refs(tree, signature).empty?
            validate_generic_root_signature!(tree, entry, params, result, signature, forall_node)
            if tree.language_profile.experimental_adamas? && !forall_node
              generic_calls.check!(entry)
            end
          else
            params.each_with_index do |parameter, index|
              unless parameter.kind.method_parameter? && parameter.children.size == 1 && int32_type_syntax?(tree, tree.resolve(parameter.children.first))
                raise ArgumentError.new("graph callable formals must declare explicit ::Int32")
              end
              raise ArgumentError.new("graph callable formal type differs from checked signature") unless entry.parameter_types[index].int32?
            end
            validate_optional_result!(tree, result, entry.result_type, "graph root callable")
          end
        else
          raise ArgumentError.new("graph FunctionRef target is outside the direct-root callable profile")
        end
      when NominalStaticMethodRef
        raise ArgumentError.new("graph method ref must identify a public direct class self method") unless definition.kind.method_def? &&
                                                                                                           definition.visibility.nil? && !definition.is_abstract && !definition.is_struct && !definition.path_is_absolute &&
                                                                                                           definition.children.first?.try { |ref| tree.resolve(ref).kind.method_self_receiver? } == true
        children = definition.children
        raise ArgumentError.new("graph MethodDef body handle differs from its exact body child") unless children.last? == body.ref && body.kind.method_body?
        signature_index = children.size - 2
        raise ArgumentError.new("graph MethodDef has an unsupported signature shape") if signature_index < 1
        signature = tree.resolve(children[signature_index])
        raise ArgumentError.new("graph MethodDef signature is not exact") unless signature.kind.method_signature?
        signature_nodes = signature.children.map { |ref| tree.resolve(ref) }
        raise ArgumentError.new("generic graph methods are outside this profile") if signature_nodes.any?(&.kind.type_parameter_list?)
        params = [] of SyntaxNode
        signature_nodes.each { |node| break unless node.kind.method_parameter?; params << node }
        result = if params.size < signature_nodes.size
                   raise ArgumentError.new("graph MethodDef has an unsupported result suffix") unless params.size + 1 == signature_nodes.size
                   signature_nodes.last
                 else
                   nil
                 end
        raise ArgumentError.new("graph MethodDef formal count differs from checked signature") unless params.size == entry.parameter_count
        params.each_with_index do |parameter, index|
          unless parameter.kind.method_parameter? && parameter.children.size == 1 && parameter.external_parameter_name.nil? &&
                 int32_type_syntax?(tree, tree.resolve(parameter.children.first)) && entry.parameter_types[index].int32?
            raise ArgumentError.new("graph MethodDef formals must declare ordinary explicit ::Int32")
          end
        end
        validate_optional_result!(tree, result, entry.result_type, "graph MethodDef")
        validate_direct_class_self_method!(bridge, entry.origin, definition, parents)
      end
    end

    private def self.validate_optional_result!(
      tree : SyntaxTree,
      result : SyntaxNode?,
      checked_type : ScalarValueType,
      label : String,
    ) : Nil
      return unless result
      node = result.not_nil!
      matches = if int32_type_syntax?(tree, node)
                  checked_type.int32?
                elsif bool_type_syntax?(tree, node)
                  checked_type.bool?
                else
                  false
                end
      raise ArgumentError.new("#{label} declared result differs from checked body result") unless matches
    end

    private def self.bool_type_syntax?(tree : SyntaxTree, node : SyntaxNode) : Bool
      node.kind.path? && node.path_is_absolute && node.children.size == 1 &&
        tree.resolve(node.children.first).kind.path_segment? && tree.resolve(node.children.first).name == "Bool"
    rescue ArgumentError | IndexError
      false
    end

    def self.validate_call_target!(
      bridge : ProjectHirNativeSourceBridge,
      caller_origin : ProjectSourceOrigin,
      call : SyntaxNode,
      entry : ProjectNativeCallGraphCallable,
      parent_indexes : Hash(SourceUnitKey, Hash(NodeRef, NodeRef)),
    ) : Nil
      native = bridge.to_native(entry.declaration)
      declared = bridge.source_origins.resolve(native)
      definition = declared.node
      raise ArgumentError.new("graph call name differs from its exact selected declaration") unless call.name == definition.name

      case entry.reference
      when FunctionRef
        parents = parent_indexes[entry.origin.unit_key]? || raise ArgumentError.new("FunctionRef target source has no parent index")
        unless (definition.kind.function_def? || root_method_definition?(definition, entry.origin, parents)) &&
               call.call_form == CallForm::ParenthesizedDirect
          raise ArgumentError.new("FunctionRef call is not a direct parenthesized source call")
        end
      when NominalStaticMethodRef
        unless definition.kind.method_def? && call.call_form == CallForm::ReceiverParenthesized
          raise ArgumentError.new("nominal method ref call is not an explicit class receiver call")
        end
        parents = parent_indexes[entry.origin.unit_key]? || raise ArgumentError.new("method call target source has no parent index")
        owner = method_owner_node(entry.origin, definition, parents)
        receiver_ref = call.children.first? || raise ArgumentError.new("method call has no exact receiver child")
        receiver = caller_origin.tree.resolve(receiver_ref)
        raise ArgumentError.new("method call receiver is not an exact captured Path") unless receiver.kind.path?
        nominal = bridge.hir_snapshot.nominal_index
        owner_handle = bridge.to_hir(entry.origin.ref(owner.ref))
        target_slot = nominal.slot_for_declaration(owner_handle.source_ref) || raise ArgumentError.new("method owner is absent from the exact nominal snapshot")
        call_handle = bridge.to_hir(caller_origin.ref(call.ref))
        call_sites = nominal.source_call_sites.select { |site| site.call_ref == call_handle.source_ref }
        raise ArgumentError.new("method call has no unique exact source-site fact") unless call_sites.size == 1
        site = call_sites.first
        caller_parents = parent_indexes[caller_origin.unit_key]? || raise ArgumentError.new("method call source has no parent index")
        direct_main_call = bridge.source_origins.root_origin.same?(caller_origin) &&
                           direct_root_statement?(caller_origin.tree, call.ref, caller_parents)
        admitted_scope = site.scope.non_declaration_scan? || (site.scope.declaration_scope? && direct_main_call)
        unless site.invocation_kind.call? && admitted_scope && site.call_form.try(&.receiver_parenthesized?)
          raise ArgumentError.new("method call source-site fact has a different call lane (#{site.invocation_kind}, #{site.scope}, #{site.call_form}; direct_main=#{direct_main_call})")
        end
        receiver_handle = bridge.to_hir(caller_origin.ref(receiver_ref))
        resolved = nominal.query_lexical_nominal_path(receiver_handle.source_ref, site.lexical_owner_namespace_ref)
        raise ArgumentError.new("method call receiver does not resolve to the exact selected owner slot") unless resolved.is_a?(ProjectNominalPathFound) && resolved.as(ProjectNominalPathFound).slot.id == target_slot.id
      end
    end

    private def self.root_method_definition?(
      definition : SyntaxNode,
      origin : ProjectSourceOrigin,
      parents : Hash(NodeRef, NodeRef),
    ) : Bool
      return false unless definition.kind.method_def? && definition.children.size == 2 && definition.visibility.nil? &&
                          !definition.is_abstract && !definition.path_is_absolute
      direct_root_statement?(origin.tree, definition.ref, parents) || private_root_method_wrapper?(origin.tree, definition, parents)
    rescue ArgumentError | IndexError
      false
    end

    private def self.private_root_method_wrapper?(
      tree : SyntaxTree,
      definition : SyntaxNode,
      parents : Hash(NodeRef, NodeRef),
    ) : Bool
      wrapper = parents[definition.ref]?
      return false unless wrapper && direct_root_statement?(tree, wrapper, parents)
      ProjectHirPrivateGenericSignature.candidate_definition(tree, tree.resolve(wrapper)).try(&.ref) == definition.ref
    end

    private def self.validate_direct_class_self_method!(
      bridge : ProjectHirNativeSourceBridge,
      origin : ProjectSourceOrigin,
      definition : SyntaxNode,
      parents : Hash(NodeRef, NodeRef),
    ) : Nil
      tree = origin.tree
      method_parent = parents[definition.ref]? || raise ArgumentError.new("graph method has no direct source owner")
      nominal = tree.resolve(method_parent)
      raise ArgumentError.new("graph method must be a direct member of NominalBody") unless nominal.kind.nominal_body?
      owner_ref = parents[nominal.ref]? || raise ArgumentError.new("graph method NominalBody has no class owner")
      owner = tree.resolve(owner_ref)
      raise ArgumentError.new("graph method owner must be a concrete ClassDef") unless owner.kind.class_def? && !owner.is_abstract && !owner.is_struct
      raise ArgumentError.new("generic graph method owners are outside this profile") if owner.children.any? do |child|
                                                                                           tree.resolve(child).kind.type_parameter_list?
                                                                                         end
      owner_handle = bridge.to_hir(origin.ref(owner.ref))
      slot = bridge.hir_snapshot.nominal_index.slot_for_declaration(owner_handle.source_ref) || raise ArgumentError.new("graph method owner is absent from the exact nominal snapshot")
      validate_graph_class_slot!(bridge, slot)
    end

    private def self.method_owner_node(
      origin : ProjectSourceOrigin,
      definition : SyntaxNode,
      parents : Hash(NodeRef, NodeRef),
    ) : SyntaxNode
      tree = origin.tree
      method_parent = parents[definition.ref]? || raise ArgumentError.new("graph method has no direct source owner")
      nominal = tree.resolve(method_parent)
      raise ArgumentError.new("graph method must be a direct member of NominalBody") unless nominal.kind.nominal_body?
      owner_ref = parents[nominal.ref]? || raise ArgumentError.new("graph method NominalBody has no class owner")
      owner = tree.resolve(owner_ref)
      raise ArgumentError.new("graph method owner must be a ClassDef") unless owner.kind.class_def?
      owner
    end

    private def self.validate_graph_class_slot!(
      bridge : ProjectHirNativeSourceBridge,
      slot : ProjectNominalSlotView,
    ) : Nil
      nominal = bridge.hir_snapshot.nominal_index
      raise ArgumentError.new("graph method owner slot must be a concrete nongeneric class") unless slot.kind.class? && !slot.is_abstract && slot.generic_header.nil?
      parent = nominal.parent_slot(slot) || raise ArgumentError.new("graph method owner has no canonical parent slot")
      current = parent
      until current.kind.root?
        raise ArgumentError.new("graph method owner path must contain only ordinary modules") unless current.kind.module?
        validate_graph_module_slot!(bridge, current)
        current = nominal.parent_slot(current) || raise ArgumentError.new("graph method owner has a broken canonical parent chain")
      end

      contributions = slot.contributions
      raise ArgumentError.new("graph method owner has no exact source contribution") if contributions.empty?
      contributions.each do |contribution|
        origin = bridge.source_origins.origin_for(contribution.declaration_ref.unit_key) || raise ArgumentError.new("graph method owner contribution is outside the source closure")
        declaration_ref = contribution.declaration_ref
        unless declaration_ref.source_revision.same?(origin.revision) && declaration_ref.arena_id.same?(origin.tree.arena_id)
          raise ArgumentError.new("graph method owner contribution belongs to another source snapshot")
        end
        declaration = origin.tree.resolve(declaration_ref.node_ref)
        event = nominal.source_declaration_events.find { |candidate| candidate.source_ref == contribution.declaration_ref }
        raise ArgumentError.new("graph method owner contribution has no exact declaration fact") unless event
        source_event = event.not_nil!
        raise ArgumentError.new("graph method owner contributions must be public class declarations") unless declaration.kind.class_def? && !declaration.is_struct && !declaration.is_abstract && source_event.declaration_kind.class? && source_event.syntax_kind.class_def? && source_event.visibility.public?
        raise ArgumentError.new("generic graph method owner contributions are outside the profile") if source_event.generic_parameter_list_ref
        raise ArgumentError.new("graph class contribution does not belong to its exact parent namespace") unless source_event.lexical_owner_namespace_ref.id == parent.id
        raise ArgumentError.new("graph class contribution maps to another canonical slot") unless nominal.slot_for_declaration(contribution.declaration_ref).try(&.id) == slot.id
        name_path = source_event.name_path_ref || raise ArgumentError.new("graph class contribution has no exact name path")
        raise ArgumentError.new("graph class contribution path differs from the registered slot contribution") unless name_path == contribution.name_path_ref
        path = origin.tree.resolve(name_path.node_ref)
        raise ArgumentError.new("graph class contribution must use a simple relative declaration header") unless path.kind.path? && !path.path_is_absolute && path.children.size == 1
        resolved = nominal.query_lexical_nominal_path(name_path, source_event.lexical_owner_namespace_ref)
        raise ArgumentError.new("graph class contribution path does not resolve to its exact slot") unless resolved.is_a?(ProjectNominalPathFound) && resolved.as(ProjectNominalPathFound).slot.id == slot.id
        children = declaration.children
        raise ArgumentError.new("graph class contribution has an unsupported source shape") unless children.size == 2 && children.first == name_path.node_ref
        raise ArgumentError.new("graph class contribution has a non-nominal body") unless origin.tree.resolve(children.last).kind.nominal_body?
      end
    end

    private def self.validate_graph_module_slot!(
      bridge : ProjectHirNativeSourceBridge,
      slot : ProjectNominalSlotView,
    ) : Nil
      nominal = bridge.hir_snapshot.nominal_index
      raise ArgumentError.new("graph namespace ancestry must be an ordinary nongeneric module") unless slot.kind.module? && slot.generic_header.nil?
      parent = nominal.parent_slot(slot) || raise ArgumentError.new("graph module has no canonical parent slot")
      slot.contributions.each do |contribution|
        origin = bridge.source_origins.origin_for(contribution.declaration_ref.unit_key) || raise ArgumentError.new("graph module contribution is outside the source closure")
        declaration_ref = contribution.declaration_ref
        unless declaration_ref.source_revision.same?(origin.revision) && declaration_ref.arena_id.same?(origin.tree.arena_id)
          raise ArgumentError.new("graph module contribution belongs to another source snapshot")
        end
        declaration = origin.tree.resolve(declaration_ref.node_ref)
        event = nominal.source_declaration_events.find { |candidate| candidate.source_ref == declaration_ref }
        raise ArgumentError.new("graph module contribution has no exact declaration fact") unless event
        source_event = event.not_nil!
        raise ArgumentError.new("graph module contributions must be public module declarations") unless declaration.kind.module_def? && source_event.declaration_kind.module? && source_event.syntax_kind.module_def? && source_event.visibility.public?
        raise ArgumentError.new("graph generic modules are outside the profile") if source_event.generic_parameter_list_ref
        raise ArgumentError.new("graph module contribution does not belong to its exact parent namespace") unless source_event.lexical_owner_namespace_ref.id == parent.id
        raise ArgumentError.new("graph module contribution maps to another canonical slot") unless nominal.slot_for_declaration(declaration_ref).try(&.id) == slot.id
        name_path = source_event.name_path_ref || raise ArgumentError.new("graph module contribution has no exact name path")
        raise ArgumentError.new("graph module contribution path differs from the registered slot contribution") unless name_path == contribution.name_path_ref
        path = origin.tree.resolve(name_path.node_ref)
        raise ArgumentError.new("graph module contribution must use a simple relative declaration header") unless path.kind.path? && !path.path_is_absolute && path.children.size == 1
        resolved = nominal.query_lexical_nominal_path(name_path, source_event.lexical_owner_namespace_ref)
        raise ArgumentError.new("graph module contribution path does not resolve to its exact slot") unless resolved.is_a?(ProjectNominalPathFound) && resolved.as(ProjectNominalPathFound).slot.id == slot.id
      end
    end

    private def self.direct_root_statement?(tree : SyntaxTree, ref : NodeRef, parents : Hash(NodeRef, NodeRef)) : Bool
      root = tree.resolve(tree.root)
      if root.kind.expressions?
        parents[ref]? == root.ref
      elsif root.kind.nop?
        false
      else
        root.ref == ref
      end
    end

    private def self.int32_type_syntax?(tree : SyntaxTree, node : SyntaxNode) : Bool
      node.kind.path? && node.path_is_absolute && node.children.size == 1 &&
        tree.resolve(node.children.first).kind.path_segment? && tree.resolve(node.children.first).name == "Int32"
    end

    private def self.charge!(budget : ScalarCompileBudget, span : SourceSpan, count : Int64) : Nil
      raise ArgumentError.new("graph compile budget charge is invalid") if count <= 0 || count > Int32::MAX
      budget.consume!(span, count.to_i32)
    end

    private def self.validate_generic_root_signature!(
      tree : SyntaxTree,
      entry : ProjectNativeCallGraphCallable,
      parameters : Array(SyntaxNode),
      result : SyntaxNode?,
      signature : SyntaxNode,
      forall_node : SyntaxNode?,
    ) : Nil
      exact_formal_refs = if forall = forall_node
                            raise ArgumentError.new("generic graph MethodDef requires an exact forall list") unless forall.kind.forall_type_parameter_list? && !forall.children.empty?
                            raise ArgumentError.new("generic graph MethodDef cannot mix forall and inline type formals") if parameters.any? { |parameter| parameter.value == "type" }
                            forall.children.each do |ref|
                              formal = tree.resolve(ref)
                              raise ArgumentError.new("generic graph forall parameters must be simple named variables") unless formal.kind.type_parameter? && formal.children.empty? && formal.name && !formal.name.not_nil!.empty?
                            end
                            forall.children
                          else
                            inline_refs = [] of NodeRef
                            parameters.each do |parameter|
                              next unless parameter.value == "type"
                              unless parameter.kind.method_parameter? && parameter.children.size == 1 && parameter.external_parameter_name.nil?
                                raise ArgumentError.new("generic graph inline type formal must be an ordinary positional parameter")
                              end
                              type = tree.resolve(parameter.children.first)
                              segment = CallableTypeFormals.bare_segment(type) { |ref| tree.resolve(ref) }
                              raise ArgumentError.new("generic graph inline type formal must bind one bare relative Path") unless segment
                              inline_refs << segment.not_nil!.ref
                            end
                            inline_refs
                          end
      reported_formal_refs = CallableTypeFormals.refs(tree, signature)
      raise ArgumentError.new("generic graph source type formals differ from the exact signature binders") unless reported_formal_refs == exact_formal_refs
      names = exact_formal_refs.map do |ref|
        formal = tree.resolve(ref)
        valid_formal = if forall_node
                         formal.kind.type_parameter? && formal.children.empty?
                       else
                         formal.kind.path_segment? && formal.children.empty?
                       end
        raise ArgumentError.new("generic graph type formals must be simple named variables") unless valid_formal && formal.name && !formal.name.not_nil!.empty?
        String.new(formal.name.not_nil!.to_slice)
      end
      raise ArgumentError.new("generic graph type formal names must be unique") unless !names.empty? && names.uniq.size == names.size

      bindings = {} of Int32 => ScalarValueType
      parameters.each_with_index do |parameter, index|
        unless parameter.kind.method_parameter? && parameter.children.size == 1 && parameter.external_parameter_name.nil?
          raise ArgumentError.new("generic graph formals must be ordinary positional parameters")
        end
        name = CallableTypeFormals.bare_name(tree, tree.resolve(parameter.children.first))
        position = name.try { |value| names.index(value) }
        raise ArgumentError.new("generic graph formal must name a declared callable type variable") unless position
        actual_type = entry.parameter_types[index]? || raise ArgumentError.new("generic graph formal has no checked actual type")
        if existing = bindings[position.not_nil!.to_i32]?
          raise ArgumentError.new("generic graph repeated type formal types differ") unless existing == actual_type
        else
          bindings[position.not_nil!.to_i32] = actual_type
        end
      end
      raise ArgumentError.new("generic graph signature leaves a callable type formal unbound") unless bindings.size == names.size

      if result_node = result
        result_name = CallableTypeFormals.bare_name(tree, result_node)
        result_position = result_name.try { |value| names.index(value) }
        raise ArgumentError.new("generic graph result must name a declared callable type variable") unless result_position
        declared_type = bindings[result_position.not_nil!.to_i32]? || raise ArgumentError.new("generic graph result variable is unbound")
        raise ArgumentError.new("generic graph result substitution differs from its checked body") unless declared_type == entry.result_type
      end
    end
  end
end
