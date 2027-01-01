module AdamasV2
  # Parses the measured Lib C struct/union source slice without routing it
  # through nominal StructDef or semantic record declarations.
  private class LibAggregateParser
    @session : ParseSession
    @paths : PathParser
    @expressions : ExpressionParser
    @includes : IncludeParser
    @statements : StatementContinuation

    def initialize(
      @session : ParseSession,
      @expressions : ExpressionParser,
      @statements : StatementContinuation,
    )
      @paths = PathParser.new(@session)
      @includes = IncludeParser.new(@session, @expressions)
    end

    def parse(open : ParseToken, context : StatementContext) : NodeRef
      unless open.kind.keyword? && open.value.in?("struct", "union")
        @session.unsupported(open.span, "lib aggregate requires its source-owned struct or union keyword")
      end

      @session.with_nesting(open.span, "lib aggregate") do
        @session.consume_item
        skip_aggregate_name_newlines
        name = @session.with_scan_decision(LexScanDecision::TypeSyntax) do
          @paths.parse("lib aggregate name")
        end
        name_node = @session.node_for(name)
        unless !name_node.path_is_absolute && name_node.children.size == 1
          @session.reject(name_node.span, ParseIssueCode::UnexpectedToken, "lib aggregate name must be one relative constant")
        end
        consume_header_separator!(name)

        members = [] of NodeRef
        loop do
          consume_body_separators
          item = @session.current_item
          unless item
            @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected 'end' to close lib aggregate")
          end

          if ending = item.as?(ParseToken)
            if ending.kind.keyword? && ending.value == "end"
              @session.consume_item
              body_span = if first = members.first?
                            @session.source_span(@session.span_for(first).start_byte, @session.span_for(members.last).end_byte)
                          else
                            @session.source_span(ending.span.start_byte, ending.span.start_byte)
                          end
              body = @session.append(SyntaxNodeKind::LibAggregateBody, body_span, children: members)
              return @session.append(
                SyntaxNodeKind::LibAggregateDef,
                @session.source_span(open.span.start_byte, ending.span.end_byte),
                children: [name, body],
                is_struct: open.value == "struct",
                end_span: ending.span
              )
            end
          end

          unless token = item.as?(ParseToken)
            @session.unsupported(item.span, "lib aggregate member form is outside the parser slice")
          end
          members << parse_member(token, context, open.value == "struct")
        end
      end
    end

    private def parse_member(token : ParseToken, context : StatementContext, is_struct : Bool) : NodeRef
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
          @session.unsupported(@session.span_for(expression), "lib aggregate macro member form is outside the parser slice")
        end
        return expression
      end

      if token.kind.keyword? && token.value == "include" && is_struct
        return @session.with_scan_decision(LexScanDecision::TypeColon) do
          @includes.parse(token, context)
        end
      end

      parse_field(token, context)
    end

    private def parse_field(first_name : ParseToken, context : StatementContext) : NodeRef
      unless field_name_token?(first_name)
        @session.unsupported(first_name.span, "lib aggregate field must begin with a source identifier")
      end

      names = [] of NodeRef
      first = first_name
      @session.with_scan_decision(LexScanDecision::TypeColon) do
        loop do
          unless field_name_token?(first)
            @session.reject(first.span, ParseIssueCode::UnexpectedToken, "expected a C field name after ','")
          end
          @session.refuse_suffixed_name!(first, "C field names")
          @session.consume_item
          names << @session.append(SyntaxNodeKind::Var, first.span, name: first.value)

          skip_field_trivia
          separator = @session.current_token
          if separator && separator.kind.comma?
            @session.consume_item
            skip_field_trivia
            following = @session.current_token
            unless following
              @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected a C field name after ','")
            end
            first = following
            next
          end

          unless separator && separator.kind.colon?
            item = @session.current_item
            @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "C aggregate field names require ':' and a shared type")
          end
          @session.consume_item
          @session.reject_compact_crystal_type_symbol!(separator, "a C field type")
          break
        end
      end
      skip_field_trivia
      item = @session.raw_item_at(0)
      if item.nil? || (token = item.as?(ParseToken)) && (token.kind.semicolon? || token.kind.keyword? && token.value == "end")
        @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::ExpectedExpression, "expected a C field type after ':'")
      end

      type = @expressions.parse_lib_function_type(
        "lib aggregate field type",
        allow_bare_proc: true,
        allow_grouped_proc: true,
        comma_boundary: -> { false },
        context: context,
        allow_parenthesized_proc_inputs: true
      )
      @session.append(
        SyntaxNodeKind::LibAggregateField,
        @session.source_span(first_name.span.start_byte, @session.span_for(type).end_byte),
        children: names + [type]
      )
    end

    private def field_name_token?(token : ParseToken) : Bool
      # A leading `end` is consumed by the body loop as the aggregate terminator;
      # after a comma it is an ordinary field identifier, like other keywords.
      token.kind.identifier? || token.kind.keyword?
    end

    private def skip_aggregate_name_newlines : Nil
      loop do
        item = @session.current_item
        break unless item.is_a?(ParseTrivia) && item.kind.newline?
        @session.consume_item
      end
    end

    private def skip_field_trivia : Nil
      while item = @session.raw_item_at(0)
        break unless trivia = item.as?(ParseTrivia)
        @session.refuse_line_continuation!(trivia, "a C aggregate field")
        @session.advance_raw(1)
      end
    end

    private def consume_header_separator!(name : NodeRef) : Nil
      name_end = @session.span_for(name).end_byte
      separator_end = @session.committed_cursor_position.to_i64
      separator_seen = separator_end > name_end &&
                       SyntaxSourceLayout.new(@session.revision).skip_complete_control_separators(name_end, separator_end) == separator_end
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
        item = @session.current_item
        @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "lib aggregate name must be followed by a source separator")
      end
      separator_end = @session.committed_cursor_position.to_i64
      unless @session.committed_cursor_position.to_i64 > name_end
        @session.reject(@session.span_for(name), ParseIssueCode::UnexpectedToken, "lib aggregate header separator must own source trivia")
      end
      unless SyntaxSourceLayout.new(@session.revision).skip_complete_control_separators(name_end, separator_end) == separator_end
        @session.reject(@session.span_for(name), ParseIssueCode::UnexpectedToken, "lib aggregate header separator must be complete source trivia")
      end
    end

    private def consume_body_separators : Nil
      loop do
        item = @session.current_item
        case item
        when ParseTrivia
          if item.kind.horizontal_space? || item.kind.newline? || item.kind.comment?
            @session.consume_item
          else
            break
          end
        when ParseToken
          if item.kind.semicolon?
            @session.consume_item
          else
            break
          end
        else
          break
        end
      end
    end
  end
end
