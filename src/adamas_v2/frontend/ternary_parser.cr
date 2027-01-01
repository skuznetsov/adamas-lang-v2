module AdamasV2
  # Adds the low-precedence conditional operator around an existing expression
  # grammar. The callbacks keep nominal and scalar expression entry points
  # compositional without carrying statement-only grants into either arm.
  private class TernaryParser
    @session : ParseSession

    def initialize(@session : ParseSession)
    end

    def parse(
      operand_parser : Proc(NodeRef),
      expression_parser : Proc(NodeRef),
      reject_unspaced_symbol_fallback : Bool = false,
    ) : NodeRef
      @session.with_ternary_delimiters do
        condition = operand_parser.call
        parse_after_condition_inner(condition, expression_parser, reject_unspaced_symbol_fallback)
      end
    end

    def parse_after_condition(
      condition : NodeRef,
      expression_parser : Proc(NodeRef),
      reject_unspaced_symbol_fallback : Bool = false,
    ) : NodeRef
      @session.with_ternary_delimiters do
        parse_after_condition_inner(condition, expression_parser, reject_unspaced_symbol_fallback)
      end
    end

    private def parse_after_condition_inner(
      condition : NodeRef,
      expression_parser : Proc(NodeRef),
      reject_unspaced_symbol_fallback : Bool,
    ) : NodeRef
      question = @session.current_token
      return condition unless question && question.kind.question?

      # Crystal reads a '?' that touches a constant type as `Type | Nil`.
      if ends_with_constant_type?(condition, question.span.start_byte)
        @session.unsupported(question.span, "a nilable type as an expression is outside the parser slice")
      end

      @session.consume_item
      skip_continuation_newlines!
      true_arm = expression_parser.call
      skip_continuation_newlines!

      colon = @session.current_token
      unless colon && colon.kind.colon?
        item = @session.current_item
        @session.refuse_further_argument!(item)
        @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::ExpectedExpression, "expected ':' after the true arm of a ternary expression")
      end
      if reject_unspaced_symbol_fallback && colon.span.end_byte < @session.revision.byte_size
        fallback_start = @session.revision.byte_at(colon.span.end_byte)
        if SymbolLiteralSourceShape.ascii_start_byte?(fallback_start)
          @session.unsupported(colon.span, "unspaced ternary fallback is outside the symbol-literal expression slice")
        elsif fallback_start == '['.ord.to_u8
          @session.unsupported(colon.span, "unspaced typed-array fallback is outside the expression slice")
        end
      end
      @session.consume_item
      skip_continuation_newlines!
      false_arm = expression_parser.call

      condition_span = @session.span_for(condition)
      false_span = @session.span_for(false_arm)
      @session.append(
        SyntaxNodeKind::Ternary,
        @session.source_span(condition_span.start_byte, false_span.end_byte),
        children: [condition, true_arm, false_arm]
      )
    end

    # True for `A` and also for `a | A`, whose last operand touches the '?'.
    private def ends_with_constant_type?(ref : NodeRef, end_byte : Int64) : Bool
      node = @session.node_for(ref)
      while node.span.end_byte == end_byte
        return true if node.kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::GenericApplication)
        last = node.children.last?
        return false unless last
        node = @session.node_for(last)
      end
      false
    end

    private def skip_continuation_newlines! : Nil
      while item = @session.current_item
        break unless item.is_a?(ParseTrivia) && item.kind.newline?
        @session.consume_item
      end
    end
  end
end
