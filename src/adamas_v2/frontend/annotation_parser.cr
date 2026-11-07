module AdamasV2
  private alias AnnotationArgumentParser = Proc(
    ParseToken,
    StatementContext,
    ExpressionParseContext,
    Tuple(Array(NodeRef), ParseToken, Bool),
  )

  # Parses Crystal annotation applications and empty annotation declarations.
  # Applications reuse the ordinary path and argument grammars; declarations
  # retain their own source node because they are not nominal-body members.
  private class AnnotationParser
    @session : ParseSession
    @paths : PathParser
    @parse_arguments : AnnotationArgumentParser

    def initialize(@session : ParseSession, @paths : PathParser, @parse_arguments : AnnotationArgumentParser)
    end

    def parse_application(
      opening : ParseToken,
      context : StatementContext,
      expression_context : ExpressionParseContext,
    ) : NodeRef
      unless opening.kind.annotation_open?
        @session.reject(opening.span, ParseIssueCode::UnexpectedToken, "expected an annotation opener")
      end

      @session.with_scan_decision(LexScanDecision::EmptyTypedHash) do
        @session.consume_item
        @session.with_nesting(opening.span, "annotation application") do
          path = @paths.parse("annotation")
          arguments = [] of NodeRef
          @session.skip_horizontal_and_comments
          if argument_open = @session.current_token
            if argument_open.kind.left_paren?
              parsed = @parse_arguments.call(argument_open, context, expression_context)
              arguments.concat(parsed[0])
            end
          end

          @session.skip_horizontal_and_comments
          closing = @session.current_token
          unless closing && closing.kind.right_bracket?
            item = @session.current_item
            @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected ']' to close annotation")
          end
          @session.consume_item
          @session.append(
            SyntaxNodeKind::Annotation,
            @session.source_span(opening.span.start_byte, closing.span.end_byte),
            children: [path] + arguments
          )
        end
      end
    end

    def parse_definition(keyword : ParseToken) : NodeRef
      if @session.callable_definition_scope?
        @session.unsupported(keyword.span, "annotation declarations inside a method or function are outside the parser slice")
      end

      @session.with_nesting(keyword.span, "annotation declaration") do
        @session.consume_item
        path = @paths.parse("annotation declaration")
        unless consume_required_separator
          item = @session.current_item
          @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken,
            "annotation declaration requires a statement separator before end")
        end

        ending = @session.current_token
        unless ending && ending.kind.keyword? && ending.value == "end"
          item = @session.current_item
          @session.unsupported(item ? item.span : @session.eof_span, "annotation declaration body must be empty")
        end
        @session.consume_item
        @session.append(
          SyntaxNodeKind::AnnotationDef,
          @session.source_span(keyword.span.start_byte, ending.span.end_byte),
          children: [path],
          end_span: ending.span
        )
      end
    end

    private def consume_required_separator : Bool
      separated = false
      loop do
        @session.skip_horizontal_and_comments
        item = @session.current_item
        case item
        when ParseTrivia
          break unless item.kind.newline?
          @session.consume_item
          separated = true
        when ParseToken
          break unless item.kind.semicolon?
          @session.consume_item
          separated = true
        else
          break
        end
      end
      separated
    end
  end
end
