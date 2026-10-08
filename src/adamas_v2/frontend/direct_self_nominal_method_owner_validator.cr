module AdamasV2
  # Authenticates the narrow authored `def self.name(...) : Type` corridor
  # used by IsAPredicate. This proves one direct final nominal method owner;
  # it does not grant typed receivers or visibility-wrapped method routes.
  private class DirectSelfNominalMethodOwnerValidator
    def initialize(@nodes : Array(SyntaxNode), @layout : SyntaxSourceLayout)
    end

    def valid?(method_index : Int32, parents : Array(Int32)) : Bool
      return false if method_index < 0
      method = @nodes[method_index]?
      return false unless method && method.kind.method_def? && method.children.size == 3

      receiver = child(method, 0)
      signature = child(method, 1)
      body = child(method, 2)
      return false unless receiver && signature && body && receiver.kind.method_self_receiver? &&
                          signature.kind.method_signature? && body.kind.method_body? &&
                          valid_source_method_definition?(method, receiver, signature, body) && valid_typed_signature?(signature)

      # Explicit self methods are admitted only as direct nominal members,
      # never through a visibility wrapper or a non-final nominal body.
      nominal_body_index = parents[method_index]?
      return false unless nominal_body_index && nominal_body_index >= 0
      nominal_body = @nodes[nominal_body_index]
      return false unless nominal_body.kind.nominal_body? && nominal_body.children.includes?(method.ref)

      owner_index = parents[nominal_body_index]?
      return false unless owner_index && owner_index >= 0
      owner = @nodes[owner_index]
      owner.kind.in?(SyntaxNodeKind::ModuleDef, SyntaxNodeKind::ClassDef) && owner.children.last? == nominal_body.ref
    end

    private def child(node : SyntaxNode, slot : Int32) : SyntaxNode?
      ref = node.children[slot]?
      return nil unless ref && ref.index >= 0 && ref.index < @nodes.size
      @nodes[ref.index.to_i32]?
    end

    private def valid_source_method_definition?(method : SyntaxNode, receiver : SyntaxNode, signature : SyntaxNode, body : SyntaxNode) : Bool
      name = method.name
      name_span = method.name_span
      ending = method.end_span
      return false unless name && name_span && ending && method.span.start_byte < receiver.span.start_byte &&
                          @layout.keyword_matches_at?(method.span.start_byte, "def") &&
                          @layout.keyword_span_matches?(ending, "end") &&
                          method.span.end_byte == ending.end_byte && @layout.span_matches?(receiver.span, "self") &&
                          @layout.span_matches?(name_span, name) && name_span.start_byte >= receiver.span.end_byte

      receiver_start = method.span.start_byte + "def".bytesize
      return false unless receiver_start < receiver.span.start_byte &&
                          @layout.skip_horizontal_only(receiver_start, receiver.span.start_byte) == receiver.span.start_byte &&
                          receiver.span.end_byte < name_span.start_byte

      dot = @layout.skip_horizontal_only(receiver.span.end_byte, name_span.start_byte)
      return false unless dot && dot < name_span.start_byte && @layout.span_matches_at?(dot, ".")
      return false unless @layout.skip_horizontal_only(dot + 1, name_span.start_byte) == name_span.start_byte &&
                          name_span.end_byte <= signature.span.start_byte &&
                          signature.span.end_byte < body.span.start_byte

      @layout.skip_control_separators(signature.span.end_byte, body.span.start_byte) == body.span.start_byte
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
        restriction = child(parameter, 0)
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
