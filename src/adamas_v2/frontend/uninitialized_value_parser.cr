module AdamasV2
  # Parses `uninitialized T` after the `=` of a variable. Only there does the
  # language read the word as a keyword that takes a type; after a constant, a
  # property, an index or `_`, and everywhere else, it is an ordinary name.
  # The node keeps the type, so no later consumer can take the slot for a call.
  private class UninitializedValueParser
    WORD = "uninitialized"

    def initialize(
      @session : ParseSession,
      @types : TypeParser,
      @expression_context_provider : Proc(ExpressionParseContext),
    )
    end

    # Looks at the first token after the layout that follows `=`.
    def ahead?(target : PlainAssignmentTarget) : Bool
      return false unless target.kind.local? || target.kind.instance_variable? ||
                          target.kind.class_variable? || target.kind.special_variable?

      word = @session.raw_item_at(0).as?(ParseToken)
      !!(word && word.kind.keyword? && word.value == WORD)
    end

    def parse(context : StatementContext) : NodeRef
      @session.refuse_line_continuation_after!(1, "an uninitialized value")
      word = @session.consume_item.as(ParseToken)
      expression_context = @expression_context_provider.call
      if expression_context.macro_names?
        @session.unsupported(word.span, "uninitialized values in macro expressions are outside the parser slice")
      end
      unless (following = @session.current_token) && type_start?(following)
        @session.reject(word.span, ParseIssueCode::ExpectedExpression, "expected a type after '#{WORD}'")
      end

      type = @types.parse("uninitialized variable", context, expression_context)
      refuse_proc_type_inputs!
      @session.append(
        SyntaxNodeKind::UninitializedValue,
        @session.source_span(word.span.start_byte, @session.span_for(type).end_byte),
        children: [type]
      )
    end

    # After a comma the type goes on as the input list of a Proc type when
    # another type can start there, also on the next line.
    private def refuse_proc_type_inputs! : Nil
      return unless (comma = @session.current_token) && comma.kind.comma?

      offset = 1
      while @session.raw_item_at(offset).is_a?(ParseTrivia)
        offset += 1
      end
      return unless following = @session.raw_item_at(offset).as?(ParseToken)
      return unless type_start?(following)

      @session.unsupported(comma.span, "a comma before a type after an uninitialized value is outside the parser slice")
    end

    private def type_start?(token : ParseToken) : Bool
      return token.value.in?("typeof", "self", "self?") if token.kind.keyword? || token.kind.identifier?

      token.kind.in?(LexTokenKind::Constant, LexTokenKind::DoubleColon, LexTokenKind::LeftParen, LexTokenKind::LeftBrace,
        LexTokenKind::ProcArrow, LexTokenKind::Underscore, LexTokenKind::Star)
    end
  end
end
