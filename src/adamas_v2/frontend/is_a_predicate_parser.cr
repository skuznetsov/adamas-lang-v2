module AdamasV2
  # Dedicated receiver pseudo-method parser. Its type entry point has a
  # separate grammar so IsA permissions cannot leak into ordinary annotations.
  private class IsAPredicateParser
    @session : ParseSession
    @types : TypeParser

    def initialize(@session : ParseSession, @types : TypeParser)
    end

    def parse_after(receiver : NodeRef, dot : ParseToken, keyword : ParseToken) : NodeRef
      unless dot.kind.dot? && keyword.kind.keyword? && keyword.value == "is_a?"
        @session.unsupported(keyword.span, "expected the measured receiver is_a? predicate")
      end

      predicate : NodeRef? = nil
      @session.with_scan_decision(LexScanDecision::TypeSyntax) do
        current = @session.current_token
        unless current && current.same_occurrence?(keyword)
          @session.unsupported(keyword.span, "IsA keyword is outside its receiver-postfix source position")
        end
        @session.consume_item

        parenthesized = false
        predicate_end = 0_i64
        target : NodeRef? = nil
        if opening = @session.current_token
          if opening.kind.left_paren?
            parenthesized = true
            @session.consume_item
            target = @types.parse_is_a_target(parenthesized)
            closing = @session.current_token
            unless closing && closing.kind.right_paren?
              @session.refuse_metaclass_type!(closing)
              item = @session.current_item
              @session.reject(
                item ? item.span : @session.eof_span,
                ParseIssueCode::ExpectedRightParen,
                "expected ')' after IsA target"
              )
            end
            @session.consume_item
            predicate_end = closing.span.end_byte
          end
        end

        unless parenthesized
          target = @types.parse_is_a_target(false)
          refuse_member_of_bare_target!
          predicate_end = @session.span_for(target.not_nil!).end_byte
        end

        target_ref = target.not_nil!
        receiver_span = @session.span_for(receiver)
        type_span = @session.span_for(target_ref)
        predicate_span = @session.source_span(receiver_span.start_byte, predicate_end)
        unless @session.is_a_predicate_shape_validator.valid_source_layout?(receiver_span, type_span, predicate_span)
          @session.unsupported(
            predicate_span,
            "IsAPredicate source layout is outside the measured receiver/type corridor"
          )
        end

        predicate = @session.append(
          SyntaxNodeKind::IsAPredicate,
          predicate_span,
          children: [receiver, target_ref]
        )
      end

      predicate.not_nil!
    end

    # Without parentheses the type takes a '.' on its own line, and only
    # `.class` may follow it there.
    private def refuse_member_of_bare_target! : Nil
      dot = @session.peek_after_ignored(0).as?(ParseToken)
      return unless dot && dot.kind.dot?
      if @session.peek_after_ignored(1).as?(ParseToken).try(&.value) == "class"
        @session.unsupported(dot.span, "metaclass types are outside the parser slice")
      end
      @session.reject(dot.span, ParseIssueCode::UnexpectedToken, "only '.class' may follow an unparenthesized is_a? type")
    end
  end
end
