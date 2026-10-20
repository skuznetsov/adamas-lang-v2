module AdamasV2
  # Publishes an indexed write after the shared assignment production has
  # selected its pending bracket target. Bracket parsing itself stays in
  # IndexAccessParser so a rejected target never leaves an orphan read node.
  private class IndexWriteParser
    @session : ParseSession

    def initialize(@session : ParseSession)
    end

    def publish(
      access : ParsedIndexAccess,
      assignment : ParseToken,
      value : NodeRef,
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
