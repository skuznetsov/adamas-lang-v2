module AdamasV2
  # Keeps IsAPredicate's authored direct-self owner route narrower than the
  # receiver Generic annotation route. Generic, Union, and Grouped signatures
  # remain inadmissible here.
  private class DirectSelfNominalMethodOwnerValidator
    def initialize(@nodes : Array(SyntaxNode), @layout : SyntaxSourceLayout)
    end

    def valid?(method_index : Int32, parents : Array(Int32)) : Bool
      fact = DirectSelfNominalMethodOwnerFact.authenticate(@nodes, @layout, method_index, parents)
      return false unless fact
      valid_typed_signature?(@nodes[fact.signature_index])
    end

    private def valid_typed_signature?(signature : SyntaxNode) : Bool
      refs = signature.children
      return false if refs.empty?

      parts = [] of SyntaxNode
      refs.each do |ref|
        part = child_for(ref)
        return false unless part
        parts << part
      end

      result = parts.last?
      return false unless result
      return false unless result.kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::NilableType, SyntaxNodeKind::SelfType)

      parameters = parts[0...-1]
      parameters.all? do |parameter|
        next false unless parameter.kind.method_parameter? && parameter.children.size == 1
        restriction = child_for(parameter.children.first)
        next false unless restriction
        restriction.kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::NilableType)
      end && (!result.kind.self_type? || parameters.empty?)
    end

    private def child_for(ref : NodeRef) : SyntaxNode?
      return nil if ref.index < 0 || ref.index >= @nodes.size
      @nodes[ref.index.to_i32]?
    end
  end
end
