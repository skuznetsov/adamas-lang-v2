module AdamasV2
  private alias MacroExpressionContinuation = Proc(StatementContext, ExpressionParseContext, NodeRef)
  private alias MacroTemplateControlContinuation = Proc(ParseToken, StatementContext, ExpressionParseContext, NodeRef)

  # Produces the two source-owned expression wrappers while leaving expression
  # precedence and statement separators with their ordinary shared parsers.
  private class MacroExpressionParser
    @session : ParseSession
    @parse_expression : MacroExpressionContinuation
    @parse_statement : ContextualStatementContinuation
    @parse_template_control : MacroTemplateControlContinuation?
    @statement_bodies : StatementBodyParser

    def initialize(
      @session : ParseSession,
      @parse_expression : MacroExpressionContinuation,
      @parse_statement : ContextualStatementContinuation,
    )
      @parse_template_control = nil
      @statement_bodies = StatementBodyParser.new(@session)
    end

    def template_control_parser=(parser : MacroTemplateControlContinuation) : Nil
      @parse_template_control = parser
    end

    def parse(
      opening : ParseToken,
      context : StatementContext,
      enclosing_context : ExpressionParseContext,
    ) : NodeRef
      if enclosing_context.macro_names?
        @session.reject(opening.span, ParseIssueCode::UnexpectedToken, "nested macro expressions are invalid")
      end

      unless opening.kind.in?(LexTokenKind::MacroControlOpen, LexTokenKind::MacroOutputOpen)
        @session.reject(opening.span, ParseIssueCode::UnexpectedToken, "expected a macro expression opener")
      end

      word = opening.kind.macro_control_open? ? macro_control_word_after_open(opening) : nil
      if opening.kind.macro_control_open? && word && word.in?("end", "else", "elsif")
        @session.reject(opening.span, ParseIssueCode::UnexpectedToken, "unexpected macro template control #{word}")
      end
      if opening.kind.macro_control_open? && word && word.in?("begin", "if", "unless", "for")
        parser = @parse_template_control || @session.unsupported(opening.span, "macro template control is outside the parser slice")
        return parser.call(opening, context, enclosing_context)
      end

      @session.consume_item
      @session.with_nesting(opening.span, "macro expression") do
        expression_context = enclosing_context.for_macro_expression(@parse_statement)
        if opening.kind.macro_control_open?
          parse_control(opening, context, expression_context)
        else
          parse_output(opening, context, expression_context)
        end
      end
    end

    private def parse_control(
      opening : ParseToken,
      context : StatementContext,
      expression_context : ExpressionParseContext,
    ) : NodeRef
      # Demand the first body expression in operand context while skipping its
      # leading layout and checking the control-only boundaries.
      @session.with_regex_operand do
        skip_leading_layout
        if separator = @session.current_token
          if separator.kind.semicolon?
            @session.reject(separator.span, ParseIssueCode::UnexpectedToken, "macro control bodies cannot begin with a separator")
          end
        end
        if token = @session.current_token
          if token.kind.keyword? && token.value.in?("if", "unless", "for", "begin", "verbatim", "else", "elsif", "end")
            @session.unsupported(token.span, "dedicated macro control syntax is outside the expression-wrapper slice")
          end
        end
      end

      sequence = @statement_bodies.parse_until_macro_control_close(
        @parse_statement,
        "macro expression",
        context,
        StatementSlot::Disabled,
        expression_context
      )
      closing = current_macro_close!(LexTokenKind::MacroControlClose)
      body = if sequence.statements.empty?
               @session.append(SyntaxNodeKind::Nop, @session.source_span(closing.span.start_byte, closing.span.start_byte))
             elsif sequence.statements.size == 1
               sequence.statements.first
             else
               first_span = @session.span_for(sequence.statements.first)
               last_span = @session.span_for(sequence.statements.last)
               @session.append(
                 SyntaxNodeKind::Expressions,
                 @session.source_span(first_span.start_byte, last_span.end_byte),
                 children: sequence.statements
               )
             end
      @session.consume_item
      @session.append(
        SyntaxNodeKind::MacroExpression,
        @session.source_span(opening.span.start_byte, closing.span.end_byte),
        children: [body]
      )
    end

    private def parse_output(
      opening : ParseToken,
      context : StatementContext,
      expression_context : ExpressionParseContext,
    ) : NodeRef
      # The first expression byte must be demanded in operand context. Without
      # this, a leading slash is cached as an unsupported token while checking
      # for an empty output after its leading layout.
      @session.with_regex_operand do
        skip_leading_layout
        if closing = @session.current_token
          if closing.kind.macro_output_close?
            @session.reject(closing.span, ParseIssueCode::ExpectedExpression, "output macro requires one expression")
          end
        end
      end

      body = @parse_expression.call(context, expression_context)
      closing = current_macro_close!(LexTokenKind::MacroOutputClose)
      @session.consume_item
      @session.append(
        SyntaxNodeKind::MacroOutputExpression,
        @session.source_span(opening.span.start_byte, closing.span.end_byte),
        children: [body]
      )
    end

    private def current_macro_close!(kind : LexTokenKind) : ParseToken
      loop do
        item = @session.current_item
        case item
        when ParseTrivia
          if item.kind.in?(TriviaKind::HorizontalSpace, TriviaKind::Newline, TriviaKind::Comment)
            @session.consume_item
          else
            @session.unsupported(item.span, "macro wrapper trailing trivia is outside the expression slice")
          end
        when ParseToken
          return item if item.kind == kind
          @session.reject(item.span, ParseIssueCode::UnexpectedToken, "macro expression must contain exactly one expression before its closing marker")
        when nil
          @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected a macro closing marker")
        else
          @session.reject(item.span, ParseIssueCode::UnexpectedToken, "expected a macro closing marker")
        end
      end
    end

    private def skip_leading_layout : Nil
      loop do
        case item = @session.current_item
        when ParseTrivia
          if item.kind.in?(TriviaKind::HorizontalSpace, TriviaKind::Newline, TriviaKind::Comment)
            @session.consume_item
          else
            break
          end
        else
          break
        end
      end
    end

    private def macro_control_word_after_open(opening : ParseToken) : String?
      offset = 1
      while item = @session.raw_item_at(offset)
        case item
        when ParseTrivia
          return nil unless item.kind.in?(TriviaKind::HorizontalSpace, TriviaKind::Newline, TriviaKind::Comment)
          offset += 1
        when ParseToken
          return item.value if item.kind.keyword?
          return nil
        else
          return nil
        end
      end
      nil
    end
  end
end
