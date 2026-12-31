require "./project_hir_local_types"

module AdamasV2
  # The complete method type language admitted by the first local nominal
  # contract checker. Receiver denotes the exact implementing root type after
  # substituting a requirement's `self` type.
  enum ProjectHirContractType
    Receiver
    Bool
    Int32
  end

  record ProjectHirContractMember,
    declaration : ProjectHirNodeHandle,
    name : String,
    input : ProjectHirContractType?,
    result : ProjectHirContractType

  # Leaf checks for one already-selected declaration. This class does not
  # discover nominal declarations, select methods, or analyze generic callers.
  class ProjectHirContractMembers
    MAX_MEMBERS = 32

    alias Handle = ProjectHirNodeHandle
    alias Owner = ProjectHirSourceRootTypeKey
    alias Type = ProjectHirContractType
    alias Member = ProjectHirContractMember

    def initialize(@sources : ProjectHirSourceSnapshot, @types : ProjectHirLocalTypes)
      unless @sources.class == ProjectHirSourceSnapshot && @types.class == ProjectHirLocalTypes && @types.owns?(@sources)
        raise ArgumentError.new("contract members require local types from the same source snapshot")
      end
    end

    def requirement(declaration : Handle) : Member?
      return nil unless @types.ready_source?
      tree = @sources.tree_for(declaration.source_ref.unit_key)
      node = @sources.resolve(declaration)
      return nil unless node.kind.abstract_method_def? && node.is_abstract && node.visibility.nil? &&
                        node.children.size == 1 && (name = node.name) && !name.empty?
      owner = direct_owner(tree, node)
      return nil unless owner && owner.is_abstract && !owner.is_struct
      types = signature_types(tree, tree.resolve(node.children.first), nil)
      Member.new(declaration, name, types[0], types[1]) if types
    rescue ArgumentError | IndexError
      nil
    end

    def implementation?(requirement : Member, declaration : Handle, owner : Owner) : Bool
      return false unless self.requirement(requirement.declaration) == requirement
      return false unless owner_declaration = @types.declaration_for(owner)
      tree = @sources.tree_for(declaration.source_ref.unit_key)
      node = @sources.resolve(declaration)
      return false unless node.kind.method_def? && node.visibility.nil? && !node.is_abstract &&
                          node.name == requirement.name && node.children.size == 2 &&
                          direct_owner(tree, node).try(&.ref) == @sources.resolve(owner_declaration).ref
      signature = tree.resolve(node.children.first)
      return false unless signature_types(tree, signature, owner) == {requirement.input, requirement.result}
      body = tree.resolve(node.children.last)
      body.kind.method_body? && body_type(tree, body, signature, requirement.input, true) == requirement.result
    rescue ArgumentError | IndexError
      false
    end

    def helper?(declaration : Handle, contract : Owner) : Bool
      tree = @sources.tree_for(declaration.source_ref.unit_key)
      node = @sources.resolve(declaration)
      return false unless node.kind.function_def? && node.visibility.nil? && node.children.size == 2 && root?(tree, node)
      signature = tree.resolve(node.children.first)
      return false unless signature.kind.function_signature? && signature.children.size == 2
      parameter = tree.resolve(signature.children.first)
      return false unless parameter.kind.parameter? && plain?(parameter) &&
                          annotation_key(tree, parameter.children.first) == contract &&
                          annotation_key(tree, signature.children.last) == ProjectHirPrimitiveTypeKey.new(:bool)
      body = tree.resolve(node.children.last)
      body.kind.function_body? && body_type(tree, body, signature, Type::Receiver, false) == Type::Bool
    rescue ArgumentError | IndexError
      false
    end

    private def root?(tree : SyntaxTree, node : SyntaxNode) : Bool
      root = tree.resolve(tree.root)
      root.ref == node.ref || (root.kind.expressions? && root.children.includes?(node.ref))
    end

    private def direct_owner(tree : SyntaxTree, node : SyntaxNode) : SyntaxNode?
      body = tree.parent_of(node.ref)
      return nil unless body && body.kind.nominal_body?
      owner = tree.parent_of(body.ref)
      owner if owner && owner.kind.class_def? && owner.children.last? == body.ref && root?(tree, owner)
    end

    # Exactly an optional unlabelled positional argument and a result.
    # Receivers, defaults, splats, effects and forall carry extra syntax.
    private def signature_types(tree : SyntaxTree, signature : SyntaxNode, owner : Owner?) : Tuple(Type?, Type)?
      return nil unless signature.kind.method_signature? && signature.children.size.in?(1..2)
      if signature.children.size == 2
        parameter = tree.resolve(signature.children.first)
        return nil unless parameter.kind.method_parameter? && plain?(parameter)
        input = member_type(tree, parameter.children.first, owner)
        return nil unless input
      end
      result = member_type(tree, signature.children.last, owner)
      {input, result} if result
    end

    private def plain?(parameter : SyntaxNode) : Bool
      !!parameter.name && parameter.children.size == 1 && !parameter.value && !parameter.external_parameter_name
    end

    private def annotation_key(tree : SyntaxTree, ref : NodeRef) : ProjectHirTypeKey?
      @types.resolve_root_annotation(@sources.handle(tree.revision.unit, tree, ref))
    end

    private def member_type(tree : SyntaxTree, ref : NodeRef, owner : Owner?) : Type?
      node = tree.resolve(ref)
      return Type::Receiver if node.kind.self_type? && node.children.empty?
      case key = annotation_key(tree, ref)
      when ProjectHirPrimitiveTypeKey
        return Type::Bool if key.kind.bool?
        return Type::Int32 if key.kind.int32?
      when Owner
        return Type::Receiver if key == owner
      end
      nil
    end

    private def body_type(tree : SyntaxTree, body : SyntaxNode, signature : SyntaxNode, input : Type?, instance : Bool) : Type?
      return nil unless body.children.size == 1
      node = tree.resolve(body.children.first)
      if node.kind.return? && node.children.size == 1
        node = tree.resolve(node.children.first)
      end
      return nil unless node.children.empty?
      if node.kind.var?
        return Type::Receiver if instance && node.name == "self"
        return input if input && node.name == tree.resolve(signature.children.first).name
      elsif node.kind.bool_literal?
        return Type::Bool
      elsif node.kind.number_literal? && node.integer_literal.try(&.int32_value)
        return Type::Int32
      end
      nil
    end
  end
end
