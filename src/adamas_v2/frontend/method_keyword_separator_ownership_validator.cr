module AdamasV2
  # Keeps the marker inside a concrete method of a nominal type, with or
  # without a `self` receiver. Its shape is validated before parents exist.
  private class MethodKeywordSeparatorOwnershipValidator
    def initialize(@nodes : Array(SyntaxNode), @layout : SyntaxSourceLayout)
    end

    def validate_ownership!(parent_index : Array(Int32)) : Nil
      owner_validator = ReceiverFreeNominalMethodOwnerValidator.new(@nodes, @layout)
      @nodes.each_with_index do |node, index|
        next unless node.kind.method_keyword_separator?

        signature_index = parent_index[index]?
        unless signature_index && signature_index >= 0 && @nodes[signature_index].kind.method_signature? &&
               @nodes[signature_index].children.includes?(node.ref)
          raise ArgumentError.new("MethodKeywordSeparator must be a direct MethodSignature child")
        end

        method_index = parent_index[signature_index]?
        unless method_index && (owner_validator.valid?(method_index, parent_index, allow_visibility_wrapper: true) ||
               valid_receiver_owner?(method_index, parent_index))
          raise ArgumentError.new("MethodKeywordSeparator requires a nominal MethodDef owner")
        end
      end
    end

    private def valid_receiver_owner?(method_index : Int32, parent_index : Array(Int32)) : Bool
      method = @nodes[method_index]?
      receiver = method.try(&.children.first?).try { |ref| @nodes[ref.index.to_i32]? }
      return false unless method && receiver && receiver.kind.method_self_receiver?
      member_index = parent_index[method_index]?
      return false unless member_index && member_index >= 0
      unless @nodes[member_index].kind.visibility_modifier?
        return !DirectSelfNominalMethodOwnerFact.authenticate(@nodes, @layout, method_index, parent_index).nil?
      end

      VisibilityReceiverMethodOwnershipValidator.new(@nodes, @layout).validate!(method_index, member_index, parent_index)
      true
    end
  end
end
