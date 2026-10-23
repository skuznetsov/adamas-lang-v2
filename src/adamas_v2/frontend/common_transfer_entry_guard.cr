module AdamasV2
  # Rejects only a source-leading ungrouped Break/Next at a value-required
  # entry. It does not walk the resulting tree, so nested Case/control bodies
  # and grouped expressions keep their own grammar.
  private class CommonTransferEntryGuard
    @session : ParseSession
    @layout : SyntaxSourceLayout

    def initialize(@session : ParseSession)
      @layout = SyntaxSourceLayout.new(@session.revision)
    end

    def reject_leading_transfer!(context : StatementContext, role : String) : Nil
      token = @session.expression_start_item(context).as?(ParseToken)
      return unless token && token.kind.keyword? && token.value.in?("break", "next")
      return if @session.keyword_colon_space_follows?(token)

      reject_transfer_token!(token, role)
    end

    def reject_transfer_token!(token : ParseToken, role : String) : Nil
      return unless token.kind.keyword? && token.value.in?("break", "next")

      @session.reject(
        token.span,
        ParseIssueCode::UnexpectedToken,
        "Break/Next cannot start a #{role}"
      )
    end

    def direct_transfer_expression?(expression : NodeRef) : Bool
      node = @session.node_for(expression)
      node.kind.in?(SyntaxNodeKind::Break, SyntaxNodeKind::Next)
    end

    # Break/Next nodes produced from adjacent call-style payloads deliberately
    # omit the consumed closing parenthesis from their source span. Parent
    # expressions that end at that child need its authenticated physical end.
    def consumed_end_byte(expression : NodeRef) : Int64
      node = @session.node_for(expression)
      @layout.expression_consumed_end(node) { |ref| @session.node_for(ref) } || node.span.end_byte
    end

    def reject_direct_transfer_expression!(expression : NodeRef, role : String) : Nil
      return unless direct_transfer_expression?(expression)

      @session.reject(
        @session.span_for(expression),
        ParseIssueCode::UnexpectedToken,
        "Break/Next cannot be used as a #{role}"
      )
    end
  end
end
