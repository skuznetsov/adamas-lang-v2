module AdamasV2
  # Parses the bounded bodyless FFI declaration form while sharing the
  # ordinary path, statement-body, and type parsers with the rest of the
  # frontend.
  private class LibDefinitionParser
    @session : ParseSession
    @bodies : StatementBodyParser
    @paths : PathParser
    @expressions : ExpressionParser
    @functions : LibFunctionParser
    @type_aliases : TypeAliasParser
    @type_defs : LibTypeDefParser
    @constants : ConstantMemberParser
    @aggregates : LibAggregateParser
    @nominal_parser : NominalDeclarationParser
    @statements : StatementContinuation

    def initialize(
      @session : ParseSession,
      expressions : ExpressionParser,
      @nominal_parser : NominalDeclarationParser,
      @statements : StatementContinuation,
    )
      @expressions = expressions
      @bodies = StatementBodyParser.new(@session)
      @paths = PathParser.new(@session)
      @functions = LibFunctionParser.new(@session, expressions)
      @type_aliases = TypeAliasParser.new(@session, expressions)
      @type_defs = LibTypeDefParser.new(@session, expressions)
      @constants = ConstantMemberParser.new(@session, @statements)
      @aggregates = LibAggregateParser.new(@session, expressions, @statements)
    end

    def parse(open : ParseToken, context : StatementContext) : NodeRef
      if @session.callable_definition_scope?
        @session.reject(open.span, ParseIssueCode::UnexpectedToken, "lib declarations are not allowed inside a callable definition")
      end

      @session.with_nesting(open.span, "lib") do
        ensure_opening!(open)
        @session.consume_item
        skip_lib_name_newlines

        path = @session.with_scan_decision(LexScanDecision::TypeSyntax) do
          @paths.parse("lib name")
        end
        consume_header_separator!(path)

        member_parser = ->(member_context : StatementContext, _slot : StatementSlot) do
          parse_member(member_context)
        end
        members = @bodies.parse_until_end(
          member_parser,
          "lib",
          context,
          StatementSlot::Disabled,
          allow_adjacent_statements: true
        )

        ending = current_end!
        @session.consume_item

        body_span = if first = members.first?
                      first_span = @session.span_for(first)
                      last_span = @session.span_for(members.last)
                      @session.source_span(first_span.start_byte, last_span.end_byte)
                    else
                      @session.source_span(ending.span.start_byte, ending.span.start_byte)
                    end
        body = @session.append(SyntaxNodeKind::LibBody, body_span, children: members)
        @session.append(
          SyntaxNodeKind::LibDef,
          @session.source_span(open.span.start_byte, ending.span.end_byte),
          children: [path, body],
          end_span: ending.span
        )
      end
    end

    private def parse_member(context : StatementContext) : NodeRef
      item = @session.current_item
      unless item
        @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected a lib member or closing end")
      end

      token = item.as?(ParseToken)
      unless token
        @session.unsupported(item.span, "lib member form is outside the parser slice")
      end

      if token.kind.keyword?
        case token.value
        when "fun"
          return @functions.parse(token, context)
        when "alias"
          return @type_aliases.parse(token, context)
        when "type"
          return @type_defs.parse(token, context)
        when "enum"
          return @nominal_parser.parse_lib_enum(token, context, @statements)
        when "struct", "union"
          return @aggregates.parse(token, context)
        when "lib"
          @session.reject(token.span, ParseIssueCode::UnexpectedToken, "lib declarations cannot be nested directly inside a lib")
        end
      end

      if token.kind.annotation_open?
        return @expressions.parse_annotation_application(
          token,
          context,
          StatementSlot::Disabled,
          @statements
        )
      end

      if token.kind.in?(LexTokenKind::MacroControlOpen, LexTokenKind::MacroOutputOpen)
        expression = @expressions.parse_statement(
          context,
          @statements,
          allow_specialized_assignments: false,
          statement_slot: StatementSlot::Disabled
        )
        kind = @session.node_for(expression).kind
        unless kind.in?(
                 SyntaxNodeKind::MacroExpression,
                 SyntaxNodeKind::MacroOutputExpression,
                 SyntaxNodeKind::MacroTemplateBegin,
                 SyntaxNodeKind::MacroTemplateIf,
                 SyntaxNodeKind::MacroTemplateUnless,
                 SyntaxNodeKind::MacroTemplateFor
               )
          @session.unsupported(@session.span_for(expression), "lib macro member form is outside the parser slice")
        end
        return expression
      end

      if token.kind.constant?
        return @constants.parse_lib_constant(token)
      elsif token.kind.double_colon?
        @session.reject(
          token.span,
          ParseIssueCode::UnexpectedToken,
          "lib constant targets must be relative constant paths"
        )
      end

      @session.unsupported(token.span, "lib member form is outside the parser slice")
    end

    private def ensure_opening!(open : ParseToken) : Nil
      current = @session.current_token
      unless current && current.same_occurrence?(open) && current.kind.keyword? && current.value == "lib"
        @session.unsupported(open.span, "lib declaration requires its source-owned opening keyword")
      end
    end

    private def skip_lib_name_newlines : Nil
      loop do
        item = @session.current_item
        break unless item.is_a?(ParseTrivia) && item.kind.newline?
        @session.consume_item
      end
    end

    private def consume_header_separator!(path : NodeRef) : Nil
      path_end = @session.span_for(path).end_byte
      separator_end = @session.committed_cursor_position.to_i64
      separator_seen = separator_end > path_end &&
                       SyntaxSourceLayout.new(@session.revision).skip_complete_control_separators(path_end, separator_end) == separator_end

      loop do
        item = @session.current_item
        case item
        when ParseTrivia
          if item.kind.horizontal_space? || item.kind.newline? || item.kind.comment?
            @session.consume_item
            separator_seen = true
            separator_end = item.span.end_byte
          else
            break
          end
        when ParseToken
          if item.kind.semicolon?
            @session.consume_item
            separator_seen = true
            separator_end = item.span.end_byte
          else
            break
          end
        else
          break
        end
      end

      unless separator_seen
        boundary = @session.current_item
        @session.reject(
          boundary ? boundary.span : @session.eof_span,
          ParseIssueCode::UnexpectedToken,
          "lib name must be followed by a statement separator"
        )
      end

      separator_end = @session.committed_cursor_position.to_i64
      unless SyntaxSourceLayout.new(@session.revision).skip_complete_control_separators(path_end, separator_end) == separator_end && separator_end > path_end
        @session.reject(@session.span_for(path), ParseIssueCode::UnexpectedToken, "lib name separator is not source-complete")
      end
    end

    private def current_end! : ParseToken
      item = @session.current_item
      if token = item.as?(ParseToken)
        return token if token.kind.keyword? && token.value == "end"
      end
      @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected 'end' to close lib declaration")
    end
  end
end
