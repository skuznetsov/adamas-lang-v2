module AdamasV2
  private struct MacroTemplateControlMarker
    getter opening : ParseToken
    getter keyword : ParseToken

    def initialize(@opening : ParseToken, @keyword : ParseToken)
    end
  end

  # Parses a macro declaration as literal template structure. Embedded Crystal
  # expressions still run through ExpressionParser and its ordinary grammar.
  private class MacroDeclarationParser
    @session : ParseSession
    @expressions : ExpressionParser
    @macro_variables : MacroVariableParser
    @statements : StatementContinuation
    @macro_statements : ContextualStatementContinuation
    @statement_bodies : StatementBodyParser

    def initialize(
      @session : ParseSession,
      @expressions : ExpressionParser,
      @statements : StatementContinuation,
    )
      @statement_bodies = StatementBodyParser.new(@session)
      @macro_variables = MacroVariableParser.new(@session, @expressions)
      @macro_statements = ->(context : StatementContext, slot : StatementSlot, expression_context : ExpressionParseContext) do
        @expressions.parse_statement(
          context,
          @statements,
          statement_slot: slot,
          expression_parse_context: expression_context
        )
      end
    end

    def parse(keyword : ParseToken, context : StatementContext) : NodeRef
      unless context.top_level? || context.nominal_body?
        @session.unsupported(keyword.span, "macro declarations are admitted only at the root or in nominal bodies")
      end

      @session.with_nesting(keyword.span, "macro declaration") do
        @session.with_definition_scope(callable: false) do
          @session.with_bindings(Set(String).new) do
            parse_in_scope(keyword)
          end
        end
      end
    end

    private def parse_in_scope(keyword : ParseToken) : NodeRef
      @session.consume_item
      skip_macro_keyword_name_separators
      name = @session.current_token
      unless name
        @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected a macro name")
      end
      unless ContextualNameGrammar.function_name?(name.kind, name.value)
        @session.reject(name.span, ParseIssueCode::UnexpectedToken, "expected a macro name")
      end
      @session.consume_item

      macro_context = macro_expression_context
      parameters = [] of DefinitionParameterParts
      header_end = name.span.end_byte
      parenthesized_header = false
      if opening = @session.peek_after_ignored(0).as?(ParseToken)
        if opening.kind.left_paren?
          actual_opening = @session.current_token || @session.reject(
            opening.span,
            ParseIssueCode::UnexpectedToken,
            "expected a macro parameter-list opener"
          )
          unless actual_opening.same_occurrence?(opening)
            @session.reject(opening.span, ParseIssueCode::UnexpectedToken, "macro parameter-list lookahead changed")
          end
          @session.consume_item
          closing, parameters = DefinitionParameterParser.new(
            @session,
            @expressions,
            DefinitionParameterPolicy::Macro,
            macro_context
          ).parse!(actual_opening)
          header_end = closing.span.end_byte
          parenthesized_header = true
        end
      end

      finish_unparenthesized_macro_header! unless parenthesized_header
      signature_children = [] of NodeRef
      parameters.each do |parameter|
        if parameter.name_token
          signature_children << build_macro_parameter(parameter)
        elsif special = parameter.special_node
          @session.unsupported(
            @session.span_for(special),
            "special formal parameters are outside the macro signature slice"
          )
        end
        # The shared formal parser records a bare `*` separator as a parse
        # fact without an AST node. Its source remains owned by the complete
        # signature span; named splats have their own source-authenticated kind.
      end
      signature = @session.append(
        SyntaxNodeKind::MacroSignature,
        @session.source_span(name.span.start_byte, header_end),
        name: name.value,
        name_span: name.span,
        children: signature_children
      )

      # The no-parentheses path has already consumed the ordinary header
      # separator. Parenthesized headers enter directly after their closing
      # parenthesis, leaving the following source bytes to template parsing.
      @session.enter_macro_template
      completed = false
      begin
        body, boundary = parse_template_body(Set(String).new)
        closing = boundary.as?(ParseMacroTemplateEnd)
        unless closing
          item = boundary || @session.current_item
          @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected macro closing end")
        end
        @session.consume_item
        @session.leave_macro_template
        completed = true
        @session.append(
          SyntaxNodeKind::MacroDef,
          @session.source_span(keyword.span.start_byte, closing.span.end_byte),
          children: [signature, body],
          end_span: closing.span
        )
      ensure
        @session.abort_macro_template unless completed
      end
    end

    private def skip_macro_keyword_name_separators : Nil
      while trivia = @session.current_item.as?(ParseTrivia)
        break unless trivia.kind.newline?
        @session.consume_item
      end
    end

    private def finish_unparenthesized_macro_header! : Nil
      item = @session.current_item
      case item
      when ParseTrivia
        @session.reject(item.span, ParseIssueCode::UnexpectedToken,
          "macro declarations without parentheses must separate the name from the body with a newline or semicolon") unless item.kind.newline?
        @session.consume_item
      when ParseToken
        @session.reject(item.span, ParseIssueCode::UnexpectedToken,
          "macro declarations without parentheses must separate the name from the body with a newline or semicolon") unless item.kind.semicolon?
        @session.consume_item
      else
        span = item ? item.span : @session.eof_span
        @session.reject(span, ParseIssueCode::UnexpectedToken,
          "macro declarations without parentheses must separate the name from the body with a newline or semicolon")
      end
      nil
    end

    private def build_macro_parameter(parameter : DefinitionParameterParts) : NodeRef
      token = parameter.name_token
      name = parameter.name
      unless token && name
        @session.unsupported(parameter.special_node.try { |ref| @session.span_for(ref) } || @session.eof_span,
          "macro parameter does not have a name")
      end

      children = [] of NodeRef
      finish = token.span.end_byte
      if default = parameter.default_value
        children << default
        finish = @session.span_for(default).end_byte
      end
      splat = parameter.splat_token
      kind = splat ? SyntaxNodeKind::MacroSplatParameter : SyntaxNodeKind::MacroParameter
      start = splat.try(&.span.start_byte) || token.span.start_byte

      @session.append(
        kind,
        @session.source_span(start, finish),
        name: name,
        name_span: token.span,
        children: children
      )
    end

    private def parse_template_body(stop_words : Set(String)) : Tuple(NodeRef, ParseEvent?)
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
          pieces << @macro_variables.parse(item, macro_expression_context)
        when ParseToken
          if item.kind.macro_output_open?
            pieces << parse_template_output
          elsif item.kind.macro_control_open?
            word = control_word_after_open
            if stop_words.includes?(word)
              return {build_template_body(body_start, item.span.start_byte, pieces), item}
            end
            case word
            when "if"
              pieces << parse_template_if
            when "for"
              pieces << parse_template_for
            when "else", "elsif", "end"
              @session.reject(item.span, ParseIssueCode::UnexpectedToken, "unexpected macro template control #{word}")
            when "unless", "while", "until", "case", "begin", "verbatim", "when",
                 "rescue", "ensure", "return", "break", "next", "yield"
              @session.unsupported(item.span, "macro template control #{word} is not represented")
            else
              pieces << parse_template_expression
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

    private def parse_template_output : NodeRef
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
        StatementContext::TopLevel,
        expression_parse_context: macro_expression_context
      )
      closing = expect_macro_close!(LexTokenKind::MacroOutputClose, opening.span)
      @session.append(
        SyntaxNodeKind::MacroTemplateOutput,
        @session.source_span(opening.span.start_byte, closing.span.end_byte),
        children: [expression]
      )
    end

    private def parse_template_expression : NodeRef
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

      expression_context = macro_expression_context
      sequence = @statement_bodies.parse_until_macro_control_close(
        @macro_statements,
        "macro expression",
        StatementContext::TopLevel,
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

    private def parse_template_if : NodeRef
      opening = @session.current_token || @session.reject(
        @session.eof_span,
        ParseIssueCode::UnexpectedToken,
        "expected macro if opener"
      )
      @session.with_nesting(opening.span, "macro template if") do
        parse_template_if_in_scope
      end
    end

    private def parse_template_if_in_scope : NodeRef
      marker = consume_control_marker("if")
      condition = parse_control_condition
      expect_control_close!(marker.opening.span)
      @session.push_macro_template_control(LexMacroTemplateControlKind::If)
      branch, _closing = parse_if_branch(marker.opening, condition, true)
      branch
    end

    private def parse_if_branch(
      opening : ParseToken,
      condition : NodeRef,
      root_branch : Bool,
    ) : Tuple(NodeRef, ParseToken)
      then_body, boundary = parse_template_body(Set{"else", "elsif", "end"})
      unless token = boundary.as?(ParseToken)
        item = boundary || @session.current_item
        @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected {% else %}, {% elsif %}, or {% end %}")
      end

      alternate : NodeRef? = nil
      closing : ParseToken
      word = control_word_after_open
      case word
      when "end"
        marker = consume_control_marker("end")
        closing = expect_control_close!(marker.opening.span)
        @session.pop_macro_template_control(LexMacroTemplateControlKind::If)
      when "else"
        marker = consume_control_marker("else")
        expect_control_close!(marker.opening.span)
        @session.next_macro_template_arm(LexMacroTemplateControlKind::If)
        else_body, else_boundary = parse_template_body(Set{"end"})
        unless else_boundary.as?(ParseToken)
          item = else_boundary || @session.current_item
          @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected {% end %} after {% else %}")
        end
        end_marker = consume_control_marker("end")
        closing = expect_control_close!(end_marker.opening.span)
        @session.pop_macro_template_control(LexMacroTemplateControlKind::If)
        alternate = @session.append(
          SyntaxNodeKind::MacroTemplateElse,
          @session.source_span(marker.opening.span.start_byte, @session.span_for(else_body).end_byte),
          children: [else_body]
        )
      when "elsif"
        marker = consume_control_marker("elsif")
        elsif_condition = parse_control_condition
        expect_control_close!(marker.opening.span)
        @session.next_macro_template_arm(LexMacroTemplateControlKind::If)
        nested, closing = @session.with_nesting(marker.opening.span, "macro template elsif") do
          parse_if_branch(marker.opening, elsif_condition, false)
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
        SyntaxNodeKind::MacroTemplateIf,
        @session.source_span(opening.span.start_byte, finish),
        children: children,
        end_span: root_branch ? closing.span : nil
      )
      {node, closing}
    end

    private def parse_template_for : NodeRef
      opening = @session.current_token || @session.reject(
        @session.eof_span,
        ParseIssueCode::UnexpectedToken,
        "expected macro for opener"
      )
      @session.with_nesting(opening.span, "macro template for") do
        parse_template_for_in_scope
      end
    end

    private def parse_template_for_in_scope : NodeRef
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

      iterable = parse_control_condition
      expect_control_close!(marker.opening.span, allow_line_continuation: true)
      @session.push_macro_template_control(LexMacroTemplateControlKind::For)
      body, boundary = parse_template_body(Set{"end"})
      unless boundary.as?(ParseToken)
        item = boundary || @session.current_item
        @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected {% end %} after template for body")
      end
      ending = consume_control_marker("end")
      ending_close = expect_control_close!(ending.opening.span)
      @session.pop_macro_template_control(LexMacroTemplateControlKind::For)
      children = variables
      children << iterable
      children << body
      @session.append(
        SyntaxNodeKind::MacroTemplateFor,
        @session.source_span(marker.opening.span.start_byte, ending_close.span.end_byte),
        children: children,
        end_span: ending_close.span
      )
    end

    private def macro_template_for_variable_token?(token : ParseToken) : Bool
      token.kind.in?(LexTokenKind::Identifier, LexTokenKind::Keyword, LexTokenKind::Underscore)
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

    private def parse_control_condition : NodeRef
      context = macro_expression_context
      @expressions.parse(StatementContext::TopLevel, expression_parse_context: context)
    end

    private def consume_control_marker(expected_word : String) : MacroTemplateControlMarker
      opening = @session.current_token || @session.reject(
        @session.eof_span,
        ParseIssueCode::UnexpectedToken,
        "expected macro control opener"
      )
      unless opening.kind.macro_control_open?
        @session.reject(opening.span, ParseIssueCode::UnexpectedToken, "expected macro control opener")
      end
      @session.consume_item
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

    private def skip_macro_layout : Nil
      loop do
        item = @session.current_item
        case item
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

    private def control_word_after_open : String
      opening = @session.current_token
      unless opening && opening.kind.macro_control_open?
        @session.reject(opening ? opening.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected macro control opener")
      end
      @session.peek_after_ignored(1).as?(ParseToken).try(&.value) ||
        @session.reject(opening.span, ParseIssueCode::UnexpectedToken, "expected a macro control word")
    end

    private def macro_expression_context : ExpressionParseContext
      ExpressionParseContext.new.for_macro_expression(@macro_statements)
    end
  end
end
