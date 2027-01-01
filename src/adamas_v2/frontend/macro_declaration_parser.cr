module AdamasV2
  # Parses a macro declaration as literal template structure. Embedded Crystal
  # expressions still run through ExpressionParser and its ordinary grammar.
  private class MacroDeclarationParser
    @session : ParseSession
    @expressions : ExpressionParser
    @template_parser : MacroTemplateParser

    def initialize(
      @session : ParseSession,
      @expressions : ExpressionParser,
      @template_parser : MacroTemplateParser,
    )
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
        @session.refuse_suffixed_name!(name, "macro names") if name.kind.identifier?
        if MethodDefinitionNameGrammar.matches_token?(name.kind, name.value) || name.kind.left_bracket?
          @session.unsupported(name.span, "operator macro names are outside the parser slice")
        end
        @session.reject(name.span, ParseIssueCode::UnexpectedToken, "expected a macro name")
      end
      @session.consume_item

      macro_context = @template_parser.expression_context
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
        body, boundary = @template_parser.parse_definition_body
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
        @session.refuse_line_continuation!(trivia, "a macro header")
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
  end
end
