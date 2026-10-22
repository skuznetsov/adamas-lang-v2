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
      unless assignment.kind.assign?
        @session.unsupported(assignment.span, "indexed write requires a plain '=' operator")
      end
      if access.safe?
        @session.unsupported(assignment.span, "safe index access cannot be an assignment target")
      end
      unless access.arguments.size == 1
        @session.unsupported(assignment.span, "indexed write requires exactly one index argument")
      end

      receiver_span = @session.span_for(access.receiver)
      value_span = @session.span_for(value)
      @session.append(
        SyntaxNodeKind::Call,
        @session.source_span(receiver_span.start_byte, value_span.end_byte),
        name: "[]=",
        children: [access.receiver, access.arguments[0], value],
        call_form: CallForm::IndexWrite,
        name_span: access.name_span(@session.revision)
      )
    end
  end
end
