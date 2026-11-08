module AdamasV2
  # Parses ordered key/value expressions after the shared brace entry observes
  # its first real FatArrow token.
  private class NonemptyHashLiteralParser
    @session : ParseSession
    @types : TypeParser
    @parse_expression : Proc(StatementContext, ExpressionParseContext, NodeRef)
    @transfer_entry_guard : CommonTransferEntryGuard

    def initialize(
      @session : ParseSession,
      @types : TypeParser,
      @parse_expression : Proc(StatementContext, ExpressionParseContext, NodeRef),
    )
      @transfer_entry_guard = CommonTransferEntryGuard.new(@session)
    end

    def parse_after_first(
      opening : ParseToken,
      first_key : NodeRef,
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
      type_headed_collection : Bool = false,
    ) : NodeRef
      children = [first_key]
      later_key = false

      loop do
        # Crystal permits line breaks between a later key and its arrow, but
        # the first key's arrow remains adjacent to the first expression.
        skip_newlines! if later_key
        arrow = current_token
        unless arrow.kind.fat_arrow?
          if type_headed_collection && later_key
            @session.reject(
              arrow.span,
              ParseIssueCode::UnexpectedToken,
              "expected '=>' after a type-headed collection hash key"
            )
          end
          if arrow.kind.colon?
            @session.unsupported(arrow.span, "named tuples are outside the ordinary hash-literal slice")
          end
          @session.unsupported(arrow.span, "expected '=>' after a nonempty hash key")
        end
        @session.consume_item

        # The ordinary hash production skips spaces and newlines after =>.
        skip_newlines!
        value = parse_value(context, expression_parse_context)
        children << value

        item = @session.current_item
        if trivia = item.as?(ParseTrivia)
          if trivia.kind.newline?
            skip_newlines!
            closing = current_token
            unless closing.kind.right_brace?
              @session.unsupported(closing.span, "newline before a hash comma or another pair is outside the hash slice")
            end
            @session.consume_item
            return finish_hash(opening, closing, children, context, expression_parse_context, type_headed_collection)
          end
        end

        token = item.as?(ParseToken)
        unless token
          if unsupported = item.as?(ParseUnsupported)
            @session.unsupported(unsupported.span, "opaque and typed nonempty hash forms are outside this slice")
          end
          if item
            @session.unsupported(item.span, "expected ',' or '}' after nonempty hash value")
          end
          @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected '}' after nonempty hash literal")
        end

        if token.kind.right_brace?
          @session.consume_item
          return finish_hash(opening, token, children, context, expression_parse_context, type_headed_collection)
        end
        unless token.kind.comma?
          @session.unsupported(token.span, "expected ',' or '}' after nonempty hash value")
        end

        @session.consume_item
        skip_newlines!
        next_item = @session.current_item
        next_token = next_item.as?(ParseToken)
        if next_token && next_token.kind.right_brace?
          @session.consume_item
          return finish_hash(opening, next_token, children, context, expression_parse_context, type_headed_collection)
        end
        if next_token && next_token.kind.star?
          @session.unsupported(next_token.span, "hash splat pairs are outside this slice")
        end
        children << parse_key(context, expression_parse_context)
        later_key = true
      end
    end

    private def parse_key(context : StatementContext, expression_parse_context : ExpressionParseContext) : NodeRef
      if token = @session.current_token
        if token.kind.star?
          @session.unsupported(token.span, "hash splat pairs are outside this slice")
        end
      end
      @transfer_entry_guard.reject_leading_transfer!(context, "hash key")
      @parse_expression.call(context, expression_parse_context)
    end

    private def parse_value(context : StatementContext, expression_parse_context : ExpressionParseContext) : NodeRef
      if token = @session.current_token
        if token.kind.star?
          @session.unsupported(token.span, "hash value splats are outside this slice")
        end
      end
      @parse_expression.call(context, expression_parse_context)
    end

    private def skip_newlines! : Nil
      while item = @session.current_item
        trivia = item.as?(ParseTrivia)
        break unless trivia && trivia.kind.newline?
        @session.consume_item
      end
    end

    private def current_token : ParseToken
      if token = @session.current_token
        token
      elsif item = @session.current_item
        @session.unsupported(item.span, "expected a hash arrow or closing brace")
      else
        @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected '}' after nonempty hash literal")
      end
    end

    private def hash_node(opening : ParseToken, closing : ParseToken, children : Array(NodeRef)) : NodeRef
      @session.append(
        SyntaxNodeKind::NonemptyHashLiteral,
        @session.source_span(opening.span.start_byte, closing.span.end_byte),
        children: children
      )
    end

    private def finish_hash(
      opening : ParseToken,
      closing : ParseToken,
      children : Array(NodeRef),
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
      type_headed_collection : Bool,
    ) : NodeRef
      body = hash_node(opening, closing, children)
      return body if type_headed_collection

      suffix = @session.current_token
      return body unless suffix && suffix.kind.keyword? && suffix.value == "of"

      @session.consume_item
      skip_newlines!
      key_type = @types.parse("typed hash key", context, expression_parse_context)
      arrow = @session.current_token
      unless arrow && arrow.kind.fat_arrow?
        item = @session.current_item
        @session.reject(
          item ? item.span : @session.eof_span,
          ParseIssueCode::UnexpectedToken,
          "expected '=>' between typed hash key and value",
        )
      end

      @session.consume_item
      skip_newlines!
      value_type = @types.parse("typed hash value", context, expression_parse_context)
      value_span = @session.span_for(value_type)
      @session.append(
        SyntaxNodeKind::TypedHashLiteral,
        @session.source_span(opening.span.start_byte, value_span.end_byte),
        children: [body, key_type, value_type],
      )
    end
  end
end
