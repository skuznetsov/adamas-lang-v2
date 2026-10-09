module AdamasV2
  # Validates only TypedLocalDeclaration's direct statement and receiver-free
  # nominal owner route. SyntaxTreeValidator calls this after refs, arena,
  # spans, unique parents, reachability, and per-node shapes are established.
  # This is a current-tree check, not a transferable or cached owner grant.
  private class TypedLocalDeclarationOwnershipValidator
    def initialize(@nodes : Array(SyntaxNode), @layout : SyntaxSourceLayout)
    end

    def validate_ownership!(parent_index : Array(Int32)) : Nil
      owner = ReceiverFreeNominalMethodOwnerValidator.new(@nodes, @layout)
      @nodes.each_with_index do |node, index|
        next unless node.kind.typed_local_declaration?

        method_body_index = direct_method_body_parent?(index, parent_index)
        unless method_body_index >= 0
          raise ArgumentError.new("TypedLocalDeclaration must be a direct MethodBody statement")
        end
        method_index = parent_index[method_body_index]?
        unless method_index && owner.valid?(method_index, parent_index, allow_visibility_wrapper: true)
          raise ArgumentError.new("TypedLocalDeclaration requires a receiver-free nominal MethodDef owner")
        end
        validate_local_type_root!(node)
      end
    end

    private def direct_method_body_parent?(declaration_index : Int32, parent_index : Array(Int32)) : Int32
      parent = parent_index[declaration_index]?
      return -1 unless parent && parent >= 0
      immediate = @nodes[parent]
      if immediate.kind.method_body?
        return parent if immediate.children.size == 1 && immediate.children.first == @nodes[declaration_index].ref
        return -1
      end
      return -1 unless immediate.kind.expressions?

      body_index = parent_index[parent]?
      return -1 unless body_index && body_index >= 0
      body = @nodes[body_index]
      return -1 unless body.kind.method_body? && body.children.size == 1 && body.children.first == immediate.ref &&
                       immediate.children.includes?(@nodes[declaration_index].ref)

      body_index
    end

    private def validate_local_type_root!(declaration : SyntaxNode) : Nil
      refs = declaration.children
      unless refs.size == 3
        raise ArgumentError.new("TypedLocalDeclaration requires exactly three ordered slots")
      end
      type = @nodes[refs[1].index.to_i32]
      valid = if type.kind.path?
                true
              elsif type.kind.nilable_type? && type.children.size == 1
                child = @nodes[type.children.first.index.to_i32]
                child.kind.path?
              else
                false
              end
      unless valid
        raise ArgumentError.new("TypedLocalDeclaration type must be Path or one NilableType(Path)")
      end
    end
  end
end
