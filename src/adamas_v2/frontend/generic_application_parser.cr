module AdamasV2
  # Expression-only seam from an already parsed constant Path into the
  # shared generic delimiter parser. Lowercase direct-call dispatch is kept
  # outside this helper.
  private class GenericApplicationParser
    @session : ParseSession
    @types : TypeParser

    def initialize(@session : ParseSession, @types : TypeParser)
    end

    def after_path(
      base : NodeRef,
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
    ) : NodeRef
      opener = @session.peek_after_ignored(0).as?(ParseToken)
      return base unless opener && opener.kind.left_paren?

      @types.parse_expression_path_application(base, context, expression_parse_context)
    end
  end
end
