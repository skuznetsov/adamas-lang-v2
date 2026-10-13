module AdamasV2
  # Publishes a source-authenticated indexed write only when the complete
  # statement owns a one-use grant. Bracket parsing itself stays in
  # IndexAccessParser so a rejected write never leaves an orphan read node.
  private class IndexWriteParser
    @session : ParseSession

    def initialize(@session : ParseSession)
    end

    def parse_after(
      access : ParsedIndexAccess,
      assignment : ParseToken,
      grant : IndexWriteStatementGrant?,
      &parse_value : -> NodeRef
    ) : NodeRef
      if @session.node_for(access.index).kind.range_literal?
        @session.unsupported(assignment.span, "exclusive index ranges cannot be indexed-write targets")
      end
      unless assignment.kind.assign?
        @session.unsupported(assignment.span, "indexed write requires a plain '=' operator")
      end
      if access.safe?
        @session.unsupported(assignment.span, "safe index access cannot be an assignment target")
      end

      receiver_span = @session.span_for(access.receiver)
      unless statement_grant = grant
        @session.unsupported(assignment.span, "indexed writes are outside this statement slot")
      end
      unless statement_grant.claim!(receiver_span.start_byte)
        @session.unsupported(assignment.span, "indexed write must begin at its direct statement origin")
      end

      @session.consume_item
      @session.skip_horizontal_and_comments
      if item = @session.current_item
        if item.is_a?(ParseTrivia) && item.kind.newline?
          @session.unsupported(item.span, "line continuation after indexed-write '=' is outside the parser slice")
        end
      else
        @session.reject(@session.eof_span, ParseIssueCode::ExpectedExpression, "expected an indexed-write value")
      end

      value = yield
      value_span = @session.span_for(value)
      @session.append(
        SyntaxNodeKind::Call,
        @session.source_span(receiver_span.start_byte, value_span.end_byte),
        name: "[]=",
        children: [access.receiver, access.index, value],
        call_form: CallForm::IndexWrite,
        name_span: access.name_span(@session.revision)
      )
    end
  end
end
