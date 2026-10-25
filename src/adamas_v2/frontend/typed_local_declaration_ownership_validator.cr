module AdamasV2
  # Validates recursive type slots after refs, arena, spans, unique parents,
  # reachability, and per-node shapes are established. Placement is checked
  # by source ownership and common expression validation, not an owner list.
  private class TypedLocalDeclarationOwnershipValidator
    def initialize(@nodes : Array(SyntaxNode))
    end

    def validate_ownership!(_parent_index : Array(Int32)) : Nil
      @nodes.each do |node|
        next unless node.kind.typed_local_declaration?
        validate_local_type_root!(node)
      end
    end

    private def validate_local_type_root!(declaration : SyntaxNode) : Nil
      refs = declaration.children
      unless refs.size == 2 || refs.size == 3
        raise ArgumentError.new("TypedLocalDeclaration requires two or three ordered slots")
      end
      type = @nodes[refs[1].index.to_i32]
      valid = type.kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::NilableType, SyntaxNodeKind::GenericType,
        SyntaxNodeKind::GroupedType, SyntaxNodeKind::UnionType, SyntaxNodeKind::TypeOf)
      unless valid
        raise ArgumentError.new("TypedLocalDeclaration type must be a recursive type")
      end
    end
  end
end
