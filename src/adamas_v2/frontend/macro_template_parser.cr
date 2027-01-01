module AdamasV2
  private struct MacroTemplateControlMarker
    getter opening : ParseToken
    getter keyword : ParseToken

    def initialize(@opening : ParseToken, @keyword : ParseToken)
    end
  end

  # Shared raw-template parser used by macro declarations and standalone
  # template controls. Embedded expressions keep their ordinary shared parser.
  private class MacroTemplateParser
    @session : ParseSession
    @expressions : ExpressionParser
    @macro_variables : MacroVariableParser
    @macro_statements : ContextualStatementContinuation
    @statement_bodies : StatementBodyParser

    def initialize(
      @session : ParseSession,
      @expressions : ExpressionParser,
      statements : StatementContinuation,
    )
      @statement_bodies = StatementBodyParser.new(@session)
      @macro_variables = MacroVariableParser.new(@session, @expressions)
      @macro_statements = ->(context : StatementContext, slot : StatementSlot, expression_parse_context : ExpressionParseContext) do
        @expressions.parse_statement(
          context,
          statements,
          statement_slot: slot,
          expression_parse_context: expression_parse_context
        )
      end
    end

    def parse_definition_body : Tuple(NodeRef, ParseEvent?)
      parse_template_body(Set(String).new, StatementContext::TopLevel, macro_expression_context)
    end

    def expression_context : ExpressionParseContext
      macro_expression_context
    end

    def parse_standalone_control(
      opening : ParseToken,
      context : StatementContext,
      enclosing_context : ExpressionParseContext,
    ) : NodeRef
      word = control_word_after_open
      case word
      when "begin"
        parse_standalone_begin(opening, context, enclosing_context)
      when "if", "unless"
        parse_standalone_conditional(opening, context, enclosing_context, word)
      when "for"
        parse_standalone_for(opening, context, enclosing_context)
      else
        @session.unsupported(opening.span, "macro template control #{word} is outside the parser slice")
      end
    end

    private def parse_standalone_for(
      opening : ParseToken,
      context : StatementContext,
      enclosing_context : ExpressionParseContext,
    ) : NodeRef
      if enclosing_context.macro_names?
        @session.reject(opening.span, ParseIssueCode::UnexpectedToken, "nested macro expressions are invalid")
      end
      unless opening.kind.macro_control_open?
        @session.reject(opening.span, ParseIssueCode::UnexpectedToken, "expected a macro control opener")
      end

      expression_context = enclosing_context.for_macro_expression(@macro_statements)
      parse_template_for(context, expression_context, standalone: true)
    end

    def parse_standalone_begin(
      opening : ParseToken,
      context : StatementContext,
      enclosing_context : ExpressionParseContext,
    ) : NodeRef
      if enclosing_context.macro_names?
        @session.reject(opening.span, ParseIssueCode::UnexpectedToken, "nested macro expressions are invalid")
      end
      unless opening.kind.macro_control_open?
        @session.reject(opening.span, ParseIssueCode::UnexpectedToken, "expected a macro control opener")
      end

      @session.with_nesting(opening.span, "macro template begin") do
        marker = consume_control_marker("begin")
        expect_begin_control_close!("begin")
        @session.enter_macro_template
        completed = false
        begin
          node = parse_template_begin_body(
            marker,
            context,
            enclosing_context.for_macro_expression(@macro_statements),
            standalone: true
          )
          completed = true
          node
        ensure
          @session.abort_macro_template unless completed
        end
      end
    end

    private def parse_standalone_conditional(
      opening : ParseToken,
      context : StatementContext,
      enclosing_context : ExpressionParseContext,
      word : String,
    ) : NodeRef
      if enclosing_context.macro_names?
        @session.reject(opening.span, ParseIssueCode::UnexpectedToken, "nested macro expressions are invalid")
      end
      unless opening.kind.macro_control_open?
        @session.reject(opening.span, ParseIssueCode::UnexpectedToken, "expected a macro control opener")
      end

      @session.with_nesting(opening.span, "macro template #{word}") do
        expression_context = enclosing_context.for_macro_expression(@macro_statements)
        marker, condition, _header_close = parse_conditional_header(context, expression_context, word)
        @session.enter_macro_template
        completed = false
        begin
          @session.push_macro_template_control(LexMacroTemplateControlKind::If)
          node, closing = parse_conditional_branch(
            marker.opening,
            condition,
            true,
            word == "unless" ? SyntaxNodeKind::MacroTemplateUnless : SyntaxNodeKind::MacroTemplateIf,
            word == "if",
            context,
            expression_context
          )
          @session.leave_macro_template_control(closing.span)
          completed = true
          node
        ensure
          @session.abort_macro_template unless completed
        end
      end
    end

    private def parse_template_body(
      stop_words : Set(String),
      context : StatementContext,
      expression_context : ExpressionParseContext,
    ) : Tuple(NodeRef, ParseEvent?)
      body_start = @session.committed_cursor_position.to_i64
      pieces = [] of NodeRef
      loop do
        item = @session.current_item
        case item
        when ParseMacroTemplateText
          pieces << @session.append(SyntaxNodeKind::MacroTemplateText, item.span)
          @session.consume_item
        when ParseMacroTemplateEnd
          return {build_template_body(body_start, item.span.start_byte, pieces), item}
        when ParseMacroVariable
          pieces << @macro_variables.parse(item, expression_context)
        when ParseToken
          if item.kind.macro_output_open?
            pieces << parse_template_output(context, expression_context)
          elsif item.kind.macro_control_open?
            word = control_word_after_open
            if stop_words.includes?(word)
              return {build_template_body(body_start, item.span.start_byte, pieces), item}
            end
            case word
            when "if"
              pieces << parse_template_if(context, expression_context)
            when "unless"
              pieces << parse_template_unless(context, expression_context)
            when "for"
              pieces << parse_template_for(context, expression_context)
            when "begin"
              pieces << parse_template_begin(context, expression_context)
            when "else", "elsif", "end"
              @session.reject(item.span, ParseIssueCode::UnexpectedToken, "unexpected macro template control #{word}")
            when "while", "until", "case", "verbatim", "when",
                 "rescue", "ensure", "return", "break", "next", "yield"
              @session.unsupported(item.span, "macro template control #{word} is not represented")
            else
              pieces << parse_template_expression(context, expression_context)
            end
          else
            @session.unsupported(item.span, "token is outside macro template text")
          end
        when nil
          @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected macro closing end")
        else
          # ParseSession raises typed lexical and unsupported failures while
          # demanding items; no other event is admitted in raw template mode.
          @session.unsupported(item.span, "source event is outside macro template text")
        end
      end
    end

    private def build_template_body(start_byte : Int64, end_byte : Int64, pieces : Array(NodeRef)) : NodeRef
      @session.append(
        SyntaxNodeKind::MacroTemplateBody,
        @session.source_span(start_byte, end_byte),
        children: pieces
      )
    end

    private def parse_template_output(
      context : StatementContext,
      expression_context : ExpressionParseContext,
    ) : NodeRef
      opening = @session.current_token || @session.reject(
        @session.eof_span,
        ParseIssueCode::ExpectedExpression,
        "expected an output macro opener"
      )
      unless opening.kind.macro_output_open?
        @session.reject(opening.span, ParseIssueCode::UnexpectedToken, "expected an output macro opener")
      end
      @session.consume_item
      skip_macro_layout
      if closing = @session.current_token
        if closing.kind.macro_output_close?
          @session.reject(closing.span, ParseIssueCode::ExpectedExpression, "output macro requires one expression")
        end
      end
      expression = @expressions.parse(
        context,
        expression_parse_context: expression_context
      )
      closing = expect_macro_close!(LexTokenKind::MacroOutputClose, opening.span)
      @session.append(
        SyntaxNodeKind::MacroTemplateOutput,
        @session.source_span(opening.span.start_byte, closing.span.end_byte),
        children: [expression]
      )
    end

    private def parse_template_expression(
      context : StatementContext,
      expression_context : ExpressionParseContext,
    ) : NodeRef
      opening = @session.current_token || @session.reject(
        @session.eof_span,
        ParseIssueCode::ExpectedExpression,
        "expected a control macro opener"
      )
      unless opening.kind.macro_control_open?
        @session.reject(opening.span, ParseIssueCode::UnexpectedToken, "expected a control macro opener")
      end
      @session.consume_item
      skip_macro_layout
      if separator = @session.current_token
        if separator.kind.semicolon?
          @session.reject(separator.span, ParseIssueCode::UnexpectedToken, "macro control bodies cannot begin with a separator")
        end
        if separator.kind.keyword? && separator.value.in?(
             "if", "unless", "for", "while", "until", "case", "begin", "verbatim",
             "else", "elsif", "end", "when", "rescue", "ensure", "return", "break", "next", "yield"
           )
          @session.unsupported(separator.span, "dedicated macro control syntax is outside the expression-wrapper slice")
        end
      end

      sequence = @statement_bodies.parse_until_macro_control_close(
        @macro_statements,
        "macro expression",
        context,
        StatementSlot::Disabled,
        expression_context
      )
      closing = expect_macro_close!(LexTokenKind::MacroControlClose, opening.span)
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
      @session.append(
        SyntaxNodeKind::MacroTemplateExpression,
        @session.source_span(opening.span.start_byte, closing.span.end_byte),
        children: [body]
      )
    end

    private def parse_template_if(
      context : StatementContext,
      expression_context : ExpressionParseContext,
    ) : NodeRef
      parse_template_conditional(context, expression_context, "if", SyntaxNodeKind::MacroTemplateIf, true)
    end

    private def parse_template_unless(
      context : StatementContext,
      expression_context : ExpressionParseContext,
    ) : NodeRef
      parse_template_conditional(context, expression_context, "unless", SyntaxNodeKind::MacroTemplateUnless, false)
    end

    private def parse_template_conditional(
      context : StatementContext,
      expression_context : ExpressionParseContext,
      word : String,
      root_kind : SyntaxNodeKind,
      allow_elsif : Bool,
    ) : NodeRef
      opening = @session.current_token || @session.reject(
        @session.eof_span,
        ParseIssueCode::UnexpectedToken,
        "expected macro conditional opener"
      )
      @session.with_nesting(opening.span, "macro template #{word}") do
        parse_template_conditional_in_scope(context, expression_context, word, root_kind, allow_elsif)
      end
    end

    private def parse_template_conditional_in_scope(
      context : StatementContext,
      expression_context : ExpressionParseContext,
      word : String,
      root_kind : SyntaxNodeKind,
      allow_elsif : Bool,
    ) : NodeRef
      marker, condition, _header_close = parse_conditional_header(context, expression_context, word)
      @session.push_macro_template_control(LexMacroTemplateControlKind::If)
      branch, _closing = parse_conditional_branch(
        marker.opening,
        condition,
        true,
        root_kind,
        allow_elsif,
        context,
        expression_context
      )
      branch
    end

    private def parse_conditional_header(
      context : StatementContext,
      expression_context : ExpressionParseContext,
      word : String,
    ) : Tuple(MacroTemplateControlMarker, NodeRef, ParseToken)
      marker = consume_control_marker(word, allow_line_continuation: true)
      skip_conditional_header_gap!
      condition = parse_control_condition(context, expression_context)
      closing = expect_conditional_header_close!(word, marker.opening.span)
      {marker, condition, closing}
    end

    private def parse_conditional_branch(
      opening : ParseToken,
      condition : NodeRef,
      root_branch : Bool,
      root_kind : SyntaxNodeKind,
      allow_elsif : Bool,
      context : StatementContext,
      expression_context : ExpressionParseContext,
    ) : Tuple(NodeRef, ParseToken)
      then_body, boundary = parse_template_body(Set{"else", "elsif", "end"}, context, expression_context)
      unless token = boundary.as?(ParseToken)
        item = boundary || @session.current_item
        expected = allow_elsif ? "expected {% else %}, {% elsif %}, or {% end %}" : "expected {% else %} or {% end %}"
        @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, expected)
      end

      alternate : NodeRef? = nil
      closing : ParseToken
      word = control_word_after_open
      case word
      when "end"
        marker = consume_control_marker("end", allow_line_continuation: true)
        closing = expect_conditional_control_close!(marker.opening.span)
        @session.pop_macro_template_control(LexMacroTemplateControlKind::If)
      when "else"
        marker = consume_control_marker("else", allow_line_continuation: true)
        expect_conditional_control_close!(marker.opening.span)
        @session.next_macro_template_arm(LexMacroTemplateControlKind::If)
        else_body, else_boundary = parse_template_body(Set{"end"}, context, expression_context)
        unless else_boundary.as?(ParseToken)
          item = else_boundary || @session.current_item
          @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected {% end %} after {% else %}")
        end
        end_marker = consume_control_marker("end", allow_line_continuation: true)
        closing = expect_conditional_control_close!(end_marker.opening.span)
        @session.pop_macro_template_control(LexMacroTemplateControlKind::If)
        alternate = @session.append(
          SyntaxNodeKind::MacroTemplateElse,
          @session.source_span(marker.opening.span.start_byte, @session.span_for(else_body).end_byte),
          children: [else_body]
        )
      when "elsif"
        unless allow_elsif
          @session.reject(token.span, ParseIssueCode::UnexpectedToken, "elsif is not allowed in an unless template control")
        end
        marker, elsif_condition, _header_close = parse_conditional_header(context, expression_context, "elsif")
        @session.next_macro_template_arm(LexMacroTemplateControlKind::If)
        nested, closing = @session.with_nesting(marker.opening.span, "macro template elsif") do
          parse_conditional_branch(
            marker.opening,
            elsif_condition,
            false,
            SyntaxNodeKind::MacroTemplateIf,
            true,
            context,
            expression_context
          )
        end
        alternate = @session.append(
          SyntaxNodeKind::MacroTemplateElse,
          @session.source_span(marker.opening.span.start_byte, @session.span_for(nested).end_byte),
          children: [nested]
        )
      else
        @session.reject(token.span, ParseIssueCode::UnexpectedToken, "unexpected macro template branch #{word}")
      end

      children = [condition, then_body]
      children << alternate.not_nil! if alternate
      finish = if root_branch
                 closing.span.end_byte
               elsif alternate
                 @session.span_for(alternate.not_nil!).end_byte
               else
                 @session.span_for(then_body).end_byte
               end
      node = @session.append(
        root_branch ? root_kind : SyntaxNodeKind::MacroTemplateIf,
        @session.source_span(opening.span.start_byte, finish),
        children: children,
        end_span: root_branch ? closing.span : nil
      )
      {node, closing}
    end

    private def parse_template_for(
      context : StatementContext,
      expression_context : ExpressionParseContext,
      standalone : Bool = false,
    ) : NodeRef
      opening = @session.current_token || @session.reject(
        @session.eof_span,
        ParseIssueCode::UnexpectedToken,
        "expected macro for opener"
      )
      @session.with_nesting(opening.span, "macro template for") do
        parse_template_for_in_scope(context, expression_context, standalone)
      end
    end

    private def parse_template_for_in_scope(
      context : StatementContext,
      expression_context : ExpressionParseContext,
      standalone : Bool = false,
    ) : NodeRef
      marker = consume_control_marker("for")
      variables = [] of NodeRef
      loop do
        variable = current_macro_for_header_token
        unless variable && macro_template_for_variable_token?(variable)
          item = @session.current_item
          @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected a template for variable")
        end
        variable = @session.consume_item.as(ParseToken)
        variables << @session.append(
          SyntaxNodeKind::MacroTemplateForVariable,
          variable.span,
          name: variable.value,
          name_span: variable.span
        )

        following = current_macro_for_header_token
        if following && following.kind.comma?
          @session.consume_item
          next
        end
        unless following && following.kind.keyword? && following.value == "in"
          @session.reject(following ? following.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected 'in' after template for variables")
        end
        @session.consume_item
        skip_macro_for_header_line_continuations
        break
      end

      iterable = parse_control_condition(context, expression_context)
      expect_control_close!(marker.opening.span, allow_line_continuation: true)
      if standalone
        @session.enter_macro_template
      end
      completed = false
      begin
        @session.push_macro_template_control(LexMacroTemplateControlKind::For)
        body, boundary = parse_template_body(Set{"end"}, context, expression_context)
        unless boundary.as?(ParseToken)
          item = boundary || @session.current_item
          @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected {% end %} after template for body")
        end
        ending = consume_control_marker("end")
        ending_close = expect_ending_control_close!(ending.opening.span)
        @session.pop_macro_template_control(LexMacroTemplateControlKind::For)
        children = variables
        children << iterable
        children << body
        node = @session.append(
          SyntaxNodeKind::MacroTemplateFor,
          @session.source_span(marker.opening.span.start_byte, ending_close.span.end_byte),
          children: children,
          end_span: ending_close.span
        )
        if standalone
          @session.leave_macro_template_control(ending_close.span)
        end
        completed = true
        node
      ensure
        @session.abort_macro_template if standalone && !completed
      end
    end

    private def macro_template_for_variable_token?(token : ParseToken) : Bool
      token.kind.in?(LexTokenKind::Identifier, LexTokenKind::Keyword, LexTokenKind::Underscore)
    end

    private def parse_template_begin(
      context : StatementContext,
      expression_context : ExpressionParseContext,
    ) : NodeRef
      opening = @session.current_token || @session.reject(
        @session.eof_span,
        ParseIssueCode::UnexpectedToken,
        "expected macro begin opener"
      )
      @session.with_nesting(opening.span, "macro template begin") do
        marker = consume_control_marker("begin")
        expect_begin_control_close!("begin")
        parse_template_begin_body(marker, context, expression_context, standalone: false)
      end
    end

    private def parse_template_begin_body(
      marker : MacroTemplateControlMarker,
      context : StatementContext,
      expression_context : ExpressionParseContext,
      standalone : Bool,
    ) : NodeRef
      @session.push_macro_template_control(LexMacroTemplateControlKind::Begin)
      body, boundary = parse_template_body(Set{"end"}, context, expression_context)
      unless boundary.as?(ParseToken)
        item = boundary || @session.current_item
        @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected {% end %} after macro begin body")
      end
      ending = consume_control_marker("end")
      ending_close = expect_begin_control_close!("end")
      @session.pop_macro_template_control(LexMacroTemplateControlKind::Begin)
      @session.leave_macro_template_control(ending_close.span) if standalone
      @session.append(
        SyntaxNodeKind::MacroTemplateBegin,
        @session.source_span(marker.opening.span.start_byte, ending_close.span.end_byte),
        children: [body],
        end_span: ending_close.span
      )
    end

    private def expect_begin_control_close!(word : String) : ParseToken
      loop do
        item = @session.current_item
        case item
        when ParseTrivia
          if item.kind.horizontal_space?
            @session.consume_item
          else
            @session.reject(item.span, ParseIssueCode::UnexpectedToken, "macro begin #{word} marker requires an immediate closing marker")
          end
        when ParseToken
          if item.kind.macro_control_close?
            return @session.consume_item.as(ParseToken)
          end
          @session.reject(item.span, ParseIssueCode::UnexpectedToken, "macro begin #{word} marker requires an immediate closing marker")
        when nil
          @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected macro begin #{word} closing marker")
        else
          @session.reject(item.span, ParseIssueCode::UnexpectedToken, "expected macro begin #{word} closing marker")
        end
      end
    end

    private def current_macro_for_header_token : ParseToken?
      loop do
        item = @session.current_item
        case item
        when ParseTrivia
          return nil unless item.kind.line_continuation?
          @session.consume_item
        when ParseToken
          return item
        else
          return nil
        end
      end
    end

    private def skip_macro_for_header_line_continuations : Nil
      loop do
        item = @session.current_item
        break unless item.is_a?(ParseTrivia) && item.kind.line_continuation?
        @session.consume_item
      end
    end

    private def parse_control_condition(
      context : StatementContext,
      expression_context : ExpressionParseContext,
    ) : NodeRef
      @expressions.parse(context, expression_parse_context: expression_context)
    end

    private def consume_control_marker(
      expected_word : String,
      allow_line_continuation : Bool = false,
    ) : MacroTemplateControlMarker
      opening = @session.current_token || @session.reject(
        @session.eof_span,
        ParseIssueCode::UnexpectedToken,
        "expected macro control opener"
      )
      unless opening.kind.macro_control_open?
        @session.reject(opening.span, ParseIssueCode::UnexpectedToken, "expected macro control opener")
      end
      @session.consume_item
      skip_macro_layout(allow_line_continuation)
      keyword = @session.current_token
      unless keyword && keyword.kind.keyword? && keyword.value == expected_word
        @session.reject(keyword ? keyword.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected macro template control #{expected_word}")
      end
      @session.consume_item
      MacroTemplateControlMarker.new(opening, keyword)
    end

    private def expect_control_close!(opening_span : SourceSpan, allow_line_continuation : Bool = false) : ParseToken
      expect_macro_close!(LexTokenKind::MacroControlClose, opening_span, allow_line_continuation)
    end

    # The marker closes on the line of its `end`, unlike a marker that closes
    # after an expression.
    private def expect_ending_control_close!(opening_span : SourceSpan) : ParseToken
      if trivia = @session.current_item.as?(ParseTrivia)
        if trivia.kind.newline?
          @session.reject(trivia.span, ParseIssueCode::UnexpectedToken, "expected '%}' on the line of 'end'")
        end
      end
      expect_control_close!(opening_span)
    end

    private def skip_conditional_header_gap! : Nil
      loop do
        item = @session.current_item
        if item.is_a?(ParseTrivia) && (item.kind.horizontal_space? || item.kind.line_continuation?)
          @session.consume_item
        else
          break
        end
      end
    end

    private def expect_conditional_header_close!(word : String, opening_span : SourceSpan) : ParseToken
      loop do
        item = @session.current_item
        case item
        when ParseTrivia
          if item.kind.horizontal_space? || item.kind.line_continuation?
            @session.consume_item
          else
            # A newline after the condition may start an ordinary inline
            # conditional expression. Keep that valid Pin form unsupported.
            @session.unsupported(item.span, "macro template #{word} header is outside the parser slice")
          end
        when ParseToken
          if item.kind.macro_control_close?
            return @session.consume_item.as(ParseToken)
          end
          if item.kind.macro_control_open?
            @session.reject(item.span, ParseIssueCode::UnexpectedToken, "macro template #{word} header is missing its closing marker")
          end
          @session.unsupported(item.span, "macro template #{word} header is outside the parser slice")
        when nil
          @session.unsupported(opening_span, "macro template #{word} header is outside the parser slice")
        else
          @session.unsupported(item.span, "macro template #{word} header is outside the parser slice")
        end
      end
    end

    private def expect_conditional_control_close!(opening_span : SourceSpan) : ParseToken
      loop do
        item = @session.current_item
        case item
        when ParseTrivia
          if item.kind.horizontal_space? || item.kind.line_continuation?
            @session.consume_item
          else
            @session.reject(item.span, ParseIssueCode::UnexpectedToken, "macro conditional marker requires an immediate closing marker")
          end
        when ParseToken
          if item.kind.macro_control_close?
            return @session.consume_item.as(ParseToken)
          end
          @session.reject(item.span, ParseIssueCode::UnexpectedToken, "macro conditional marker requires an immediate closing marker")
        when nil
          @session.reject(opening_span, ParseIssueCode::UnexpectedToken, "expected macro conditional closing marker")
        else
          @session.reject(item.span, ParseIssueCode::UnexpectedToken, "expected macro conditional closing marker")
        end
      end
    end

    private def expect_macro_close!(
      kind : LexTokenKind,
      opening_span : SourceSpan,
      allow_line_continuation : Bool = false,
    ) : ParseToken
      loop do
        item = @session.current_item
        case item
        when ParseTrivia
          if item.kind.in?(TriviaKind::HorizontalSpace, TriviaKind::Newline, TriviaKind::Comment) ||
             (allow_line_continuation && item.kind.line_continuation?)
            @session.consume_item
          else
            @session.unsupported(item.span, "macro control header trivia is outside the parser slice")
          end
        when ParseToken
          if item.kind == kind
            return @session.consume_item.as(ParseToken)
          end
          @session.reject(item.span, ParseIssueCode::UnexpectedToken, "expected a macro wrapper closing marker")
        when nil
          @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected a macro wrapper closing marker")
        else
          @session.reject(item.span, ParseIssueCode::UnexpectedToken, "expected a macro wrapper closing marker")
        end
      end
    end

    private def skip_macro_layout(allow_line_continuation : Bool = false) : Nil
      loop do
        item = @session.current_item
        case item
        when ParseTrivia
          if item.kind.in?(TriviaKind::HorizontalSpace, TriviaKind::Newline, TriviaKind::Comment) ||
             (allow_line_continuation && item.kind.line_continuation?)
            @session.consume_item
          else
            break
          end
        else
          break
        end
      end
    end

    private def control_word_after_open : String
      opening = @session.current_token
      unless opening && opening.kind.macro_control_open?
        @session.reject(opening ? opening.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected macro control opener")
      end
      offset = 1
      while item = @session.raw_item_at(offset)
        case item
        when ParseTrivia
          if item.kind.in?(TriviaKind::HorizontalSpace, TriviaKind::Newline, TriviaKind::Comment)
            offset += 1
          else
            @session.refuse_line_continuation!(item, "a macro control")
            return @session.reject(item.span, ParseIssueCode::UnexpectedToken, "expected a macro control word")
          end
        when ParseToken
          if value = item.value
            return value
          end
          return @session.reject(item.span, ParseIssueCode::UnexpectedToken, "expected a macro control word")
        else
          return @session.reject(opening.span, ParseIssueCode::UnexpectedToken, "expected a macro control word")
        end
      end
      @session.reject(opening.span, ParseIssueCode::UnexpectedToken, "expected a macro control word")
    end

    private def macro_expression_context : ExpressionParseContext
      ExpressionParseContext.new.for_macro_expression(@macro_statements)
    end
  end
end
