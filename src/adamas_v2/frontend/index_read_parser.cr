module AdamasV2
  # Parses one source-owned bracket read after an already parsed receiver.
  # The expression callback keeps index contents in the existing expression
  # grammar and binding context.
  private class IndexReadParser
    @session : ParseSession
    @accesses : IndexAccessParser

    def initialize(@session : ParseSession)
      @accesses = IndexAccessParser.new(@session)
    end

    def parse_after(receiver : NodeRef, &parse_index : -> NodeRef) : NodeRef?
      access = @accesses.parse_after(receiver) { yield }
      return nil unless access

      if assignment = @session.current_token
        if assignment.kind.assign?
          @session.unsupported(assignment.span, "index writes are outside the index-read slice")
        end
      end

      publish(access)
    end

    def publish(access : ParsedIndexAccess) : NodeRef
      if @session.node_for(access.index).kind.range_literal? && access.safe?
        @session.unsupported(access.safe_suffix_span.not_nil!, "exclusive index ranges cannot use the safe-index suffix")
      end
      form = access.safe? ? CallForm::IndexReadSafe : CallForm::IndexRead
      @session.append(
        SyntaxNodeKind::Call,
        access.span,
        name: access.name,
        children: [access.receiver, access.index],
        call_form: form,
        name_span: access.name_span(@session.revision)
      )
    end
  end
end
