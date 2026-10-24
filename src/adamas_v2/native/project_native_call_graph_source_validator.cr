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

    def self.validate_entry_shape!(
      entry : ProjectNativeCallGraphCallable,
      definition : SyntaxNode,
      body : SyntaxNode,
      parents : Hash(NodeRef, NodeRef),
    ) : Nil
      tree = entry.origin.tree
      case entry.reference
      when FunctionRef
        raise ArgumentError.new("graph FunctionRef must identify a top-level FunctionDef") unless definition.kind.function_def? && direct_root_statement?(tree, definition.ref, parents)
        children = definition.children
        raise ArgumentError.new("graph FunctionDef body handle differs from its exact body child") unless children.size == 2 && children.last == body.ref && body.kind.function_body?
        signature = tree.resolve(children.first)
        raise ArgumentError.new("graph FunctionDef has an unsupported signature shape") unless signature.kind.function_signature? && !signature.children.empty?
        signature_types = signature.children.map { |ref| tree.resolve(ref) }
        raise ArgumentError.new("graph FunctionDef signature differs from checked parameter count") unless signature_types.size == entry.parameter_count + 1
        signature_types[0...-1].each_with_index do |parameter, index|
          unless parameter.kind.parameter? && parameter.children.size == 1 &&
                 int32_type_syntax?(tree, tree.resolve(parameter.children.first))
            raise ArgumentError.new("graph FunctionDef formals must declare explicit ::Int32")
          end
          raise ArgumentError.new("graph FunctionDef formal type differs from checked signature") unless entry.parameter_types[index].int32?
        end
        unless int32_type_syntax?(tree, tree.resolve(signature_types.last.ref)) && entry.result_type.int32?
          raise ArgumentError.new("graph FunctionDef result must declare explicit ::Int32")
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
        raise ArgumentError.new("graph MethodDef must declare an explicit ::Int32 result") if signature_nodes.empty?
        result = signature_nodes.last
        params = signature_nodes[0...-1]
        raise ArgumentError.new("graph MethodDef formal count differs from checked signature") unless params.size == entry.parameter_count
        params.each_with_index do |parameter, index|
          unless parameter.kind.method_parameter? && parameter.children.size == 1 && parameter.external_parameter_name.nil? &&
                 int32_type_syntax?(tree, tree.resolve(parameter.children.first)) && entry.parameter_types[index].int32?
            raise ArgumentError.new("graph MethodDef formals must declare ordinary explicit ::Int32")
          end
        end
        unless int32_type_syntax?(tree, result) && entry.result_type.int32?
          raise ArgumentError.new("graph MethodDef result must declare explicit ::Int32")
        end
        validate_direct_class_self_method!(entry.origin, definition, parents)
      end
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
        unless definition.kind.function_def? && call.call_form == CallForm::ParenthesizedDirect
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
        segment_name = path_segment_name(caller_origin.tree, receiver)
        raise ArgumentError.new("method call receiver differs from the exact selected class owner") unless segment_name == class_owner_name(entry.origin.tree, owner)
      end
    end

    private def self.validate_direct_class_self_method!(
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
      raise ArgumentError.new("graph method owner must be a direct top-level class") unless direct_root_statement?(tree, owner.ref, parents)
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

    private def self.class_owner_name(tree : SyntaxTree, owner : SyntaxNode) : String
      path_ref = owner.children.first? || raise ArgumentError.new("class owner has no declaration Path")
      path = tree.resolve(path_ref)
      path_segment_name(tree, path)
    end

    private def self.path_segment_name(tree : SyntaxTree, node : SyntaxNode) : String
      raise ArgumentError.new("method receiver must be one direct class Path") unless node.kind.path? && !node.path_is_absolute && node.children.size == 1
      segment = tree.resolve(node.children.first)
      raise ArgumentError.new("method receiver Path has an invalid segment") unless segment.kind.path_segment?
      segment.name || raise ArgumentError.new("method receiver Path has no class name")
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
  end
end
