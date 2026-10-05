module AdamasV2
  private struct VisibilityReceiverMethodOwnerFact
    getter method_ref : NodeRef
    getter visibility_ref : NodeRef
    getter nominal_body_ref : NodeRef
    getter nominal_owner_ref : NodeRef

    def initialize(
      @method_ref : NodeRef,
      @visibility_ref : NodeRef,
      @nominal_body_ref : NodeRef,
      @nominal_owner_ref : NodeRef,
    )
    end
  end

  # Mints an owner fact only after the receiver method's wrapper, source
  # keywords, horizontal gaps, and final nominal ownership agree.
  private class VisibilityReceiverMethodOwnershipValidator
    def initialize(@nodes : Array(SyntaxNode), @layout : SyntaxSourceLayout)
    end

    def validate!(method_index : Int32, visibility_index : Int32, parent_index : Array(Int32)) : VisibilityReceiverMethodOwnerFact
      method = @nodes[method_index]
      wrapper = @nodes[visibility_index]
      receiver_ref = method.children.first?
      unless method.kind.method_def? && receiver_ref && @nodes[receiver_ref.index.to_i32].kind.method_self_receiver?
        raise ArgumentError.new("visibility owner fact requires a receiver-bearing MethodDef")
      end
      unless wrapper.kind.visibility_modifier? && wrapper.children.size == 1 && wrapper.children.first == method.ref && wrapper.visibility
        raise ArgumentError.new("visibility-wrapped receiver MethodDef requires one exact Private/Protected wrapper")
      end

      keyword = wrapper.visibility.not_nil!.private? ? "private" : "protected"
      unless @layout.keyword_matches_at?(wrapper.span.start_byte, keyword)
        raise ArgumentError.new("visibility-wrapped receiver MethodDef requires a source-matching private/protected keyword")
      end

      keyword_end = wrapper.span.start_byte + keyword.bytesize
      unless method.span.start_byte > keyword_end &&
             @layout.skip_horizontal_only(keyword_end, method.span.start_byte) == method.span.start_byte
        raise ArgumentError.new("visibility-wrapped receiver MethodDef requires a nonempty horizontal-only keyword gap")
      end

      unless @layout.keyword_matches_at?(method.span.start_byte, "def")
        raise ArgumentError.new("visibility-wrapped receiver MethodDef requires a source-matching def keyword")
      end

      receiver = @nodes[receiver_ref.not_nil!.index.to_i32]
      definition_end = method.span.start_byte + "def".bytesize
      unless receiver.span.start_byte > definition_end &&
             @layout.skip_horizontal_only(definition_end, receiver.span.start_byte) == receiver.span.start_byte
        raise ArgumentError.new("visibility-wrapped receiver MethodDef requires a nonempty horizontal-only def/receiver gap")
      end

      # SyntaxTreeValidator builds this table from range-checked child refs
      # after enforcing unique parents, so the indexed edge proves membership
      # without rescanning a potentially large NominalBody.
      body_index = parent_index[visibility_index]
      unless body_index >= 0 && @nodes[body_index].kind.nominal_body?
        raise ArgumentError.new("visibility-wrapped receiver MethodDef must be a direct NominalBody member")
      end

      body = @nodes[body_index]
      owner_index = parent_index[body_index]
      unless owner_index >= 0 && @nodes[owner_index].kind.in?(SyntaxNodeKind::ModuleDef, SyntaxNodeKind::ClassDef) &&
             @nodes[owner_index].children.last? == body.ref
        raise ArgumentError.new("visibility-wrapped receiver MethodDef requires the final NominalBody of a ModuleDef/ClassDef owner")
      end

      VisibilityReceiverMethodOwnerFact.new(method.ref, wrapper.ref, body.ref, @nodes[owner_index].ref)
    end
  end
end
