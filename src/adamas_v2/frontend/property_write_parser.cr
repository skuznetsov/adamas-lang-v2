module AdamasV2
  # Publishes a receiver-property setter only after the shared plain-assignment
  # parser has consumed its exact `=` and RHS. The receiver is already parsed;
  # the final getter is never materialized as an orphan node.
  private class PropertyWriteParser
    @session : ParseSession

    def initialize(@session : ParseSession)
    end

    def publish(
      target : ParsedReceiverPropertyTarget,
      assignment : ParseToken,
      value : NodeRef,
    ) : NodeRef
      unless assignment.kind.assign?
        @session.reject(assignment.span, ParseIssueCode::InvalidAssignmentTarget, "property write requires a plain '=' operator")
      end

      receiver_span = @session.span_for(target.receiver)
      value_span = @session.span_for(value)
      @session.append(
        SyntaxNodeKind::Call,
        @session.source_span(receiver_span.start_byte, value_span.end_byte),
        name: "#{target.name.value}=",
        children: [target.receiver, value],
        call_form: CallForm::PropertyWrite,
        name_span: target.name.span
      )
    end
  end
end
