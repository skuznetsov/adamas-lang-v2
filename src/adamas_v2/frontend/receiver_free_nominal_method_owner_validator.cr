module AdamasV2
  # Proves the narrow receiver-free MethodDef owner used by admitted
  # method-parameter type slots and multiline visibility-wrapped signatures.
  # A method may be a direct NominalBody member of a module/class or a direct
  # EnumBody member of an enum; neither edge grants general nominal ownership.
  private class ReceiverFreeNominalMethodOwnerValidator
    def initialize(@nodes : Array(SyntaxNode), @layout : SyntaxSourceLayout)
    end

    # A private or protected method that is a direct statement of the source.
    # It has no nominal owner, so only ordinary parameters may use this proof.
    def root_wrapped?(method_index : Int32, parent_index : Array(Int32)) : Bool
      return false unless method = receiver_free_method(method_index)
      wrapper_index = parent_index[method_index]?
      return false unless wrapper_index && wrapper_index >= 0 && valid_visibility_wrapper?(@nodes[wrapper_index], method)

      # The root is the statement itself or the sequence that holds it.
      sequence_index = parent_index[wrapper_index]? || return false
      sequence_index < 0 || (@nodes[sequence_index].kind.expressions? && parent_index[sequence_index]? == -1)
    end

    def valid?(method_index : Int32, parent_index : Array(Int32), allow_visibility_wrapper : Bool) : Bool
      return false unless method = receiver_free_method(method_index)

      member_index = method_index
      method_parent = parent_index[method_index]?
      return false unless method_parent
      if method_parent >= 0 && @nodes[method_parent].kind.visibility_modifier?
        return false unless allow_visibility_wrapper && valid_visibility_wrapper?(@nodes[method_parent], method)
        member_index = method_parent
      end

      body_index = parent_index[member_index]?
      return false unless body_index && body_index >= 0

      owner_index = parent_index[body_index]?
      return false unless owner_index && owner_index >= 0
      valid_body_owner_edge?(body_index, owner_index)
    end

    # Case and direct MethodBody brace admission need reverse coverage for a
    # visibility modifier in source when a candidate graph omits the
    # corresponding wrapper. Keep topology and source-prefix proof separate
    # so callers can reuse the latter without duplicating its scan.
    def valid_for_case?(method_index : Int32, parent_index : Array(Int32), allow_visibility_wrapper : Bool) : Bool
      return false unless valid?(method_index, parent_index, allow_visibility_wrapper)

      valid_source_prefix?(method_index, parent_index, allow_visibility_wrapper)
    end

    def valid_source_prefix?(method_index : Int32, parent_index : Array(Int32), allow_visibility_wrapper : Bool) : Bool
      return false unless method_index >= 0
      method = @nodes[method_index]?
      return false unless method && method.kind.method_def?

      member_index = method_index
      method_parent = parent_index[method_index]?
      return false unless method_parent
      if method_parent >= 0 && @nodes[method_parent].kind.visibility_modifier?
        return false unless allow_visibility_wrapper
        member_index = method_parent
      end

      body_index = parent_index[member_index]?
      return false unless body_index && body_index >= 0
      body = @nodes[body_index]?
      return false unless body && body.kind.in?(SyntaxNodeKind::NominalBody, SyntaxNodeKind::EnumBody)
      owner_index = parent_index[body_index]?
      return false unless owner_index && owner_index >= 0
      owner = @nodes[owner_index]?
      return false unless owner && valid_body_owner_edge?(body_index, owner_index)

      member = @nodes[member_index]
      member_position = body.children.index(member.ref)
      return false unless member_position

      prefix_start = if member_position > 0
                       previous_ref = body.children[member_position - 1]
                       @nodes[previous_ref.index.to_i32].span.end_byte
                     else
                       header_end = owner.children.size - 1
                       return false if header_end <= 0
                       header_children = owner.children[0...header_end]
                       header_ref = header_children.last?
                       return false unless header_ref
                       @nodes[header_ref.index.to_i32].span.end_byte
                     end

      prefix_start <= member.span.start_byte &&
        @layout.skip_complete_control_separators(prefix_start, member.span.start_byte) == member.span.start_byte
    end

    private def valid_body_owner_edge?(body_index : Int32, owner_index : Int32) : Bool
      body = @nodes[body_index]?
      owner = @nodes[owner_index]?
      return false unless body && owner && owner.children.last? == body.ref

      (body.kind.nominal_body? && owner.kind.in?(SyntaxNodeKind::ModuleDef, SyntaxNodeKind::ClassDef)) ||
        (body.kind.enum_body? && owner.kind.enum_def?)
    end

    private def receiver_free_method(method_index : Int32) : SyntaxNode?
      return unless method_index >= 0
      method = @nodes[method_index]?
      return unless method && method.kind.method_def? && method.children.size == 2 &&
                    method.children[0].index.to_i32 >= 0 &&
                    @nodes[method.children[0].index.to_i32].kind.method_signature? &&
                    @nodes[method.children[1].index.to_i32].kind.method_body?
      method
    end

    private def valid_visibility_wrapper?(wrapper : SyntaxNode, method : SyntaxNode) : Bool
      visibility = wrapper.visibility
      return false unless wrapper.kind.visibility_modifier? && wrapper.children.size == 1 &&
                          wrapper.children.first == method.ref && visibility &&
                          (visibility.private? || visibility.protected?) &&
                          wrapper.span.end_byte == method.span.end_byte

      keyword = visibility.private? ? "private" : "protected"
      return false unless @layout.keyword_matches_at?(wrapper.span.start_byte, keyword)

      keyword_end = wrapper.span.start_byte + keyword.bytesize
      method.span.start_byte > keyword_end &&
        @layout.skip_horizontal_only(keyword_end, method.span.start_byte) == method.span.start_byte &&
        @layout.keyword_matches_at?(method.span.start_byte, "def")
    end
  end
end
