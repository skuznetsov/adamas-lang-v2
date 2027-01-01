module AdamasV2
  # Rejects only a source-leading ungrouped control transfer at a
  # value-required entry. It does not walk the resulting tree, so nested
  # Case/control bodies and grouped expressions keep their own grammar.
  private class CommonTransferEntryGuard
    @session : ParseSession
    @layout : SyntaxSourceLayout

    def initialize(@session : ParseSession)
      @layout = SyntaxSourceLayout.new(@session.revision)
    end

    def reject_leading_transfer!(context : StatementContext, role : String) : Nil
      item = @session.expression_start_item(context)
      @session.refuse_line_break_before_condition!(item) if role == "condition"
      token = item.as?(ParseToken)
      return unless token && transfer_keyword?(token)
      return if @session.keyword_colon_space_follows?(token)

      reject_transfer_token!(token, role)
    end

    def reject_transfer_token!(token : ParseToken, role : String) : Nil
      return unless transfer_keyword?(token)

      @session.reject(
        token.span,
        ParseIssueCode::UnexpectedToken,
        "#{token.value.capitalize} cannot start a #{role}"
      )
    end

    def direct_transfer_expression?(expression : NodeRef) : Bool
      node = @session.node_for(expression)
      node.kind.control_transfer?
    end

    # Transfer nodes produced from adjacent call-style payloads deliberately
    # omit the consumed closing parenthesis from their source span. Parent
    # expressions that end at that child need its authenticated physical end.
    def consumed_end_byte(expression : NodeRef) : Int64
      node = @session.node_for(expression)
      @layout.expression_consumed_end(node) { |ref| @session.node_for(ref) } || node.span.end_byte
    end

    def reject_direct_transfer_expression!(expression : NodeRef, role : String) : Nil
      return unless direct_transfer_expression?(expression)
      return if role == "operator receiver" && signed_transfer_operator_candidate?(@session.node_for(expression))

      @session.reject(
        @session.span_for(expression),
        ParseIssueCode::UnexpectedToken,
        "#{@session.node_for(expression).kind.control_transfer_keyword.not_nil!.capitalize} cannot be used as a #{role}"
      )
    end

    private def transfer_keyword?(token : ParseToken) : Bool
      token.kind.keyword? && token.value.in?("return", "break", "next")
    end

    # Operator parsers call the direct-value guard after consuming the
    # operator but before parsing its right operand. Let only a source-shaped
    # signed-integer candidate reach the tree-level authenticated exception;
    # every other direct transfer receiver still fails at this shallow edge.
    private def signed_transfer_operator_candidate?(node : SyntaxNode) : Bool
      return false unless node.kind.control_transfer?
      token = @session.current_token
      return false unless token && token.kind.integer_literal?
      consumed_end = @layout.expression_consumed_end(node) { |ref| @session.node_for(ref) }
      return false unless consumed_end && @layout.line_terminator_free?(consumed_end, token.span.start_byte)
      operator_start = @layout.skip_syntax_trivia(consumed_end, token.span.start_byte)
      return false unless operator_start && operator_start < token.span.start_byte
      operator = @session.revision.byte_at(operator_start)
      return false unless operator.in?(0x2b_u8, 0x2d_u8)
      # Pin's transfer exception requires the sign to touch its integer token.
      return false unless operator_start + 1 == token.span.start_byte

      keyword_end = node.span.start_byte + node.kind.control_transfer_keyword.not_nil!.bytesize.to_i64
      adjacent_parentheses = keyword_end < @session.revision.byte_size &&
                             @session.revision.byte_at(keyword_end) == '('.ord.to_u8
      adjacent_parentheses ||
        (node.children.empty? && consumed_end == keyword_end && operator_start == keyword_end)
    end
  end
end
