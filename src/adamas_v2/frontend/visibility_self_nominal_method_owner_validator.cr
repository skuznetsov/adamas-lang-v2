module AdamasV2
  # Authenticates the narrow visibility-wrapped `def self.name` owner used by
  # Case. The wrapper and all method boundaries are rechecked against source;
  # the signature policy supplies only the existing bounded Case shape.
  # Preconditions: SyntaxTreeValidator has already checked this immutable
  # arena's revision, refs, unique-parent map, and reachability. This helper
  # rechecks the owner route; it does not authenticate a transferable arena.
  private class VisibilitySelfNominalMethodOwnerValidator
    def initialize(@nodes : Array(SyntaxNode), @layout : SyntaxSourceLayout)
    end

    def valid_for_case?(method_index : Int32, parents : Array(Int32)) : Bool
      return false if method_index < 0 || method_index >= @nodes.size || parents.size != @nodes.size
      method = @nodes[method_index]?
      return false unless method && method.kind.method_def? && method.children.size == 3

      receiver_ref = method.children[0]?
      signature_ref = method.children[1]?
      body_ref = method.children[2]?
      return false unless receiver_ref && signature_ref && body_ref
      return false unless valid_ref?(receiver_ref) && valid_ref?(signature_ref) && valid_ref?(body_ref)

      receiver_index = receiver_ref.index.to_i32
      signature_index = signature_ref.index.to_i32
      body_index = body_ref.index.to_i32
      receiver = @nodes[receiver_index]
      signature = @nodes[signature_index]
      body = @nodes[body_index]
      return false unless parents[receiver_index] == method_index && parents[signature_index] == method_index &&
                          parents[body_index] == method_index && receiver.kind.method_self_receiver? &&
                          signature.kind.method_signature? && body.kind.method_body?
      return false unless valid_source_method_definition?(method, receiver, signature, body)
      return false unless DirectSelfNominalMethodSignaturePolicy.valid_for_case?(signature) do |ref|
                            valid_ref?(ref) ? @nodes[ref.index.to_i32]? : nil
                          end

      wrapper_index = parents[method_index]?
      return false unless wrapper_index && wrapper_index >= 0 && wrapper_index < @nodes.size
      wrapper = @nodes[wrapper_index]
      return false unless valid_visibility_wrapper?(wrapper, method)

      nominal_body_index = parents[wrapper_index]?
      return false unless nominal_body_index && nominal_body_index >= 0 && nominal_body_index < @nodes.size
      nominal_body = @nodes[nominal_body_index]
      return false unless nominal_body.kind.nominal_body? && nominal_body.children.includes?(wrapper.ref)

      nominal_owner_index = parents[nominal_body_index]?
      return false unless nominal_owner_index && nominal_owner_index >= 0 && nominal_owner_index < @nodes.size
      nominal_owner = @nodes[nominal_owner_index]
      nominal_owner.kind.in?(SyntaxNodeKind::ClassDef, SyntaxNodeKind::ModuleDef) &&
        nominal_owner.children.last? == nominal_body.ref
    end

    private def valid_ref?(ref : NodeRef) : Bool
      ref.index >= 0 && ref.index < @nodes.size
    end

    private def valid_source_method_definition?(
      method : SyntaxNode,
      receiver : SyntaxNode,
      signature : SyntaxNode,
      body : SyntaxNode,
    ) : Bool
      name = method.name
      name_span = method.name_span
      ending = method.end_span
      return false unless name && name_span && ending && method.visibility.nil? && method.span.start_byte < receiver.span.start_byte &&
                          @layout.keyword_matches_at?(method.span.start_byte, "def") &&
                          @layout.keyword_span_matches?(ending, "end") && method.span.end_byte == ending.end_byte &&
                          @layout.span_matches?(receiver.span, "self") && @layout.span_matches?(name_span, name) &&
                          name_span.start_byte >= receiver.span.end_byte && body.span.end_byte <= ending.start_byte

      receiver_start = method.span.start_byte + "def".bytesize
      return false unless receiver_start < receiver.span.start_byte &&
                          @layout.skip_horizontal_only(receiver_start, receiver.span.start_byte) == receiver.span.start_byte &&
                          receiver.span.end_byte < name_span.start_byte

      dot = @layout.skip_horizontal_only(receiver.span.end_byte, name_span.start_byte)
      return false unless dot && dot < name_span.start_byte && @layout.span_matches_at?(dot, ".")
      return false unless @layout.skip_horizontal_only(dot + 1, name_span.start_byte) == name_span.start_byte &&
                          name_span.end_byte <= signature.span.start_byte && signature.span.end_byte < body.span.start_byte

      @layout.skip_control_separators(signature.span.end_byte, body.span.start_byte) == body.span.start_byte
    end

    private def valid_visibility_wrapper?(wrapper : SyntaxNode, method : SyntaxNode) : Bool
      visibility = wrapper.visibility
      return false unless wrapper.kind.visibility_modifier? && wrapper.children.size == 1 &&
                          wrapper.children.first == method.ref && visibility &&
                          (visibility.private? || visibility.protected?) && wrapper.name.nil? && wrapper.value.nil? &&
                          wrapper.call_form.nil? && wrapper.name_span.nil? && !wrapper.path_is_absolute &&
                          !wrapper.is_struct && !wrapper.is_abstract && wrapper.end_span.nil? &&
                          wrapper.integer_literal.nil? && wrapper.span.start_byte < method.span.start_byte &&
                          wrapper.span.end_byte == method.span.end_byte

      keyword = visibility.private? ? "private" : "protected"
      return false unless @layout.keyword_matches_at?(wrapper.span.start_byte, keyword)

      keyword_end = wrapper.span.start_byte + keyword.bytesize
      @layout.skip_horizontal_only(keyword_end, method.span.start_byte) == method.span.start_byte &&
        @layout.keyword_matches_at?(method.span.start_byte, "def")
    end
  end
end
