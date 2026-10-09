module AdamasV2
  # Keeps the new marker inside the already admitted receiver-free nominal
  # MethodDef corridor. Its syntax shape is validated before parent facts exist.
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
        unless method_index && owner_validator.valid?(method_index, parent_index, allow_visibility_wrapper: true)
          raise ArgumentError.new("MethodKeywordSeparator requires a receiver-free nominal MethodDef owner")
        end
      end
    end
  end
end
