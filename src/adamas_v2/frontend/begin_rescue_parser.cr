module AdamasV2
  # Parses Begin as an ordinary expression atom. The shared body and clause
  # parsers receive the expression's actual enclosing statement context.
  private class BeginRescueParser
    @session : ParseSession
    @bodies : StatementBodyParser
    @clauses : ExceptionClauseParser

    def initialize(@session : ParseSession)
      @bodies = StatementBodyParser.new(@session)
      @clauses = ExceptionClauseParser.new(@session)
    end

    def parse(
      keyword : ParseToken,
      context : StatementContext,
      statements : StatementContinuation,
    ) : NodeRef
      unless keyword.kind.keyword? && keyword.value == "begin"
        @session.unsupported(keyword.span, "Begin/rescue requires its source-owned keyword token")
      end

      @session.consume_item
      @session.with_nesting(keyword.span, "begin handler") do
        protected_sequence = @bodies.parse_until_exception_boundary(
          statements,
          "begin",
          context,
          StatementSlot::ExceptionBody
        )
        @clauses.parse_explicit(keyword, protected_sequence, statements, context)
      end
    end
  end
end
