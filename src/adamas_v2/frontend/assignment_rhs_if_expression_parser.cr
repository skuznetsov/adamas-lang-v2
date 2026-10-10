module AdamasV2
  # Parses a prefix If only at the complete RHS boundary of a granted simple
  # local assignment. Ordinary conditions and arm values remain delegated to
  # the existing expression grammar.
  private class AssignmentRhsIfExpressionParser
    @session : ParseSession
    @expressions : ExpressionParser

    def initialize(@session : ParseSession, @expressions : ExpressionParser)
    end

    def parse(
      grant : AssignmentRhsIfGrant,
      statement_start_byte : Int64,
      target_name : String,
      context : StatementContext,
    ) : NodeRef
      possible_keyword = @session.current_token
      unless possible_keyword && possible_keyword.kind.keyword? && possible_keyword.value == "if"
        item = @session.current_item
        @session.unsupported(item ? item.span : @session.eof_span, "assignment RHS grant does not point at a prefix If")
      end
      keyword = possible_keyword.not_nil!

      unless grant.claim!(
               @session.assignment_rhs_if_method_start_byte,
               statement_start_byte,
               target_name,
               keyword.span.start_byte
             )
        @session.unsupported(keyword.span, "assignment RHS If grant origin mismatch or already consumed")
      end

      parse_value_if(keyword, context)
    end

    private def parse_value_if(keyword : ParseToken, context : StatementContext) : NodeRef
      @session.consume_item
      @session.with_nesting(keyword.span, "assignment RHS If") do
        condition = @expressions.parse(context)
        consume_required_separators!(keyword, "condition")

        then_value = parse_arm_value(context)
        consume_required_separators!(keyword, "then arm")

        possible_else = @session.current_token
        unless possible_else && possible_else.kind.keyword? && possible_else.value == "else"
          item = @session.current_item
          @session.unsupported(item ? item.span : @session.eof_span, "assignment RHS If requires an explicit else")
        end
        else_keyword = possible_else.not_nil!
        @session.consume_item
        consume_required_separators!(else_keyword, "else")

        else_value = parse_arm_value(context)
        consume_required_separators!(else_keyword, "else arm")

        possible_ending = @session.current_token
        unless possible_ending && possible_ending.kind.keyword? && possible_ending.value == "end"
          item = @session.current_item
          @session.unsupported(item ? item.span : @session.eof_span, "assignment RHS If arm must contain one expression and end")
        end
        ending = possible_ending.not_nil!
        @session.consume_item

        @session.append(
          SyntaxNodeKind::If,
          @session.source_span(keyword.span.start_byte, ending.span.end_byte),
          children: [condition, then_value, else_value],
          end_span: ending.span
        )
      end
    end

    private def parse_arm_value(context : StatementContext) : NodeRef
      keyword = @session.current_token
      if keyword && keyword.kind.keyword? && keyword.value == "if"
        parse_value_if(keyword, context)
      else
        @expressions.parse(context)
      end
    end

    private def consume_required_separators!(owner : ParseToken, boundary : String) : Nil
      separated = false
      loop do
        @session.skip_horizontal_and_comments
        case item = @session.current_item
        when ParseTrivia
          if item.kind.newline?
            @session.consume_item
            separated = true
          else
            break
          end
        when ParseToken
          if item.kind.semicolon?
            @session.consume_item
            separated = true
          else
            break
          end
        else
          break
        end
      end

      unless separated
        item = @session.current_item
        @session.unsupported(item ? item.span : owner.span, "assignment RHS If #{boundary} requires a statement separator")
      end
    end
  end
end
