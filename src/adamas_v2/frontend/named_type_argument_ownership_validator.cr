module AdamasV2
  # A named type wrapper is a GenericType argument only. Its own shape and
  # value are checked before this parent edge is authenticated.
  private class NamedTypeArgumentOwnershipValidator
    def initialize(@nodes : Array(SyntaxNode))
    end

    def validate_ownership!(parent_index : Array(Int32)) : Nil
      @nodes.each_with_index do |node, index|
        next unless node.kind.named_type_argument?

        owner_index = parent_index[index]
        unless owner_index >= 0 && @nodes[owner_index].kind.generic_type? &&
               @nodes[owner_index].children.size > 1 && @nodes[owner_index].children.index(node.ref).try { |slot| slot > 0 }
          raise ArgumentError.new("NamedTypeArgument requires a direct non-base GenericType argument owner")
        end
      end
    end
  end
end
