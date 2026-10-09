module AdamasV2
  # The bounded signature predicate shared by the direct-self IsA owner and
  # direct-self Case admission. It does not establish type correctness.
  private class DirectSelfNominalMethodSignaturePolicy
    def self.valid?(signature : SyntaxNode, &node_for : NodeRef -> SyntaxNode?) : Bool
      refs = signature.children
      return false if refs.empty?

      parts = [] of SyntaxNode
      refs.each do |ref|
        part = yield ref
        return false unless part
        parts << part
      end

      result = parts.last?
      return false unless result
      return false unless result.kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::NilableType, SyntaxNodeKind::SelfType)

      parameters = parts[0...-1]
      parameters.each do |parameter|
        return false unless parameter.kind.method_parameter? && parameter.children.size == 1
        restriction = yield parameter.children.first
        return false unless restriction
        return false unless restriction.kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::NilableType)
      end
      !result.kind.self_type? || parameters.empty?
    end

    # Case admission is narrower than the existing IsA owner route. In
    # particular, a NilableType is supported here only when it wraps one Path;
    # this keeps Nilable(GenericType) out without changing valid? callers.
    def self.valid_for_case?(signature : SyntaxNode, &node_for : NodeRef -> SyntaxNode?) : Bool
      return false unless valid?(signature) { |ref| node_for.call(ref) }

      signature.children.each do |ref|
        part = node_for.call(ref)
        return false unless part
        if part.kind.method_parameter?
          return false unless part.children.size == 1
          restriction = node_for.call(part.children.first)
          return false unless restriction
          return false unless valid_case_nilable?(restriction, node_for)
        else
          return false unless valid_case_nilable?(part, node_for)
        end
      end
      true
    end

    private def self.valid_case_nilable?(node : SyntaxNode, node_for : Proc(NodeRef, SyntaxNode?)) : Bool
      return true unless node.kind.nilable_type?
      return false unless node.children.size == 1

      inner = node_for.call(node.children.first)
      !inner.nil? && inner.kind.path?
    end
  end
end
