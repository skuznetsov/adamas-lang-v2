module AdamasV2
  # Proves only the ordinary parameter/final result slot and constrained
  # Generic argument shape for an authenticated direct self-method owner.
  # Source spans and delimiter layout are authenticated by earlier validators.
  private class ReceiverMethodGenericAnnotationOwnerValidator
    def initialize(@nodes : Array(SyntaxNode), @layout : SyntaxSourceLayout)
    end

    def valid_parameter_root?(
      root_index : Int32,
      parameter_index : Int32,
      signature_index : Int32,
      method_index : Int32,
      parents : Array(Int32),
    ) : Bool
      fact = DirectSelfNominalMethodOwnerFact.authenticate(@nodes, @layout, method_index, parents)
      return false unless fact && fact.signature_index == signature_index &&
                          parents[signature_index]? == method_index && parents[parameter_index]? == signature_index &&
                          parents[root_index]? == parameter_index

      parameter = @nodes[parameter_index]?
      signature = @nodes[signature_index]?
      root = @nodes[root_index]?
      return false unless parameter && signature && root && parameter.kind.method_parameter? &&
                          parameter.children.size == 1 && parameter.children.first == root.ref
      slot = signature.children.index(parameter.ref)
      return false unless slot && slot >= 0 && slot < signature.children.size - 1

      valid_generic_root?(root_index, parents)
    end

    def valid_result_root?(
      root_index : Int32,
      signature_index : Int32,
      method_index : Int32,
      parents : Array(Int32),
    ) : Bool
      fact = DirectSelfNominalMethodOwnerFact.authenticate(@nodes, @layout, method_index, parents)
      return false unless fact && fact.signature_index == signature_index &&
                          parents[signature_index]? == method_index && parents[root_index]? == signature_index

      signature = @nodes[signature_index]?
      root = @nodes[root_index]?
      return false unless signature && root && !signature.children.empty? && signature.children.last == root.ref

      valid_generic_root?(root_index, parents)
    end

    private def valid_generic_root?(index : Int32, parents : Array(Int32)) : Bool
      node = @nodes[index]?
      return false unless node
      if node.kind.nilable_type?
        child = node.children.first?
        return false unless node.children.size == 1 && child && parents[child.index.to_i32]? == index
        return valid_generic_root?(child.index.to_i32, parents)
      end

      node.kind.generic_type? && valid_generic_application?(index, parents)
    end

    private def valid_type_argument?(index : Int32, parents : Array(Int32), parent_index : Int32) : Bool
      node = @nodes[index]?
      return false unless node && parents[index]? == parent_index
      if node.kind.named_type_argument?
        value_ref = node.children.first?
        return false unless node.children.size == 1 && value_ref && valid_ref?(value_ref) &&
                            parents[value_ref.index.to_i32]? == index
        return valid_type_value?(value_ref.index.to_i32, parents, index)
      end

      valid_type_value?(index, parents, parent_index)
    end

    private def valid_type_value?(index : Int32, parents : Array(Int32), parent_index : Int32) : Bool
      node = @nodes[index]?
      return false unless node && parents[index]? == parent_index
      return true if node.kind.path?
      if node.kind.nilable_type?
        child = node.children.first?
        return false unless node.children.size == 1 && child && parents[child.index.to_i32]? == index
        return valid_type_value?(child.index.to_i32, parents, index)
      end

      node.kind.generic_type? && valid_generic_application?(index, parents)
    end

    private def valid_generic_application?(index : Int32, parents : Array(Int32)) : Bool
      node = @nodes[index]?
      return false unless node && node.kind.generic_type? && node.children.size >= 2

      base_ref = node.children.first
      return false unless valid_ref?(base_ref)
      base = @nodes[base_ref.index.to_i32]?
      return false unless base && base.kind.path? && parents[base_ref.index.to_i32]? == index

      node.children[1..].all? do |argument_ref|
        valid_ref?(argument_ref) && valid_type_argument?(argument_ref.index.to_i32, parents, index)
      end
    end

    private def valid_ref?(ref : NodeRef) : Bool
      ref.index >= 0 && ref.index < @nodes.size
    end
  end
end
