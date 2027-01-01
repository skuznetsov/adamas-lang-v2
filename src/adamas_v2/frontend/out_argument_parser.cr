module AdamasV2
  # Parses `out name` in a call argument slot. The language reads `out` as a
  # marker only where a positional argument or the value of a named argument
  # starts; everywhere else it is an ordinary method name. The wrapper node
  # keeps the marker, so no later consumer can take the slot for a value.
  private class OutArgumentParser
    def initialize(@session : ParseSession)
    end

    def marker_at_argument_start? : Bool
      token = @session.current_token
      !!(token && marker?(token))
    end

    # A command call continues with the marker only when something that can be
    # its target follows on the same line: `f out x`, but not `f out + 1`.
    def command_argument_ahead?(marker : ParseToken) : Bool
      return false unless marker?(marker)
      return false unless @session.raw_item_at(3).as?(ParseTrivia).try(&.kind.horizontal_space?)

      target = @session.raw_item_at(4).as?(ParseToken)
      !!(target && (target.kind.in?(LexTokenKind::InstanceVariable, LexTokenKind::Underscore) ||
        ContextualNameGrammar.typed_local_target?(target.kind, target.value)))
    end

    # The block skips the layout that separates the marker from its target; a
    # line break is allowed there even in a command call.
    def parse(macro_names : Bool, &) : NodeRef
      marker = @session.consume_item.as(ParseToken)
      @session.unsupported(marker.span, "out arguments in macro expressions are outside the parser slice") if macro_names
      yield

      if layout = @session.current_item.as?(ParseTrivia)
        @session.unsupported(layout.span, "this layout after out is outside the parser slice")
      end
      target = @session.current_token
      operand = case
                when target.nil?
                  reject_target!(@session.current_item.try(&.span) || @session.eof_span)
                when target.kind.instance_variable?
                  @session.consume_item
                  @session.append(SyntaxNodeKind::InstanceVariable, target.span, name: target.value)
                when target.kind.underscore?
                  @session.consume_item
                  @session.append(SyntaxNodeKind::DiscardTarget, target.span)
                when ContextualNameGrammar.typed_local_target?(target.kind, target.value)
                  if target.value.ends_with?('?') || target.value.ends_with?('!')
                    @session.unsupported(target.span, "a suffixed out argument name is outside the parser slice")
                  end
                  @session.consume_item
                  @session.bind(target.value)
                  @session.append(SyntaxNodeKind::Var, target.span, name: target.value)
                when target.kind.keyword?
                  @session.unsupported(target.span, "a keyword as an out argument name is outside the parser slice")
                else
                  reject_target!(target.span)
                end
      refuse_continuation!
      @session.append(
        SyntaxNodeKind::OutArgument,
        @session.source_span(marker.span.start_byte, @session.span_for(operand).end_byte),
        children: [operand]
      )
    end

    private def marker?(token : ParseToken) : Bool
      token.kind.keyword? && token.value == "out"
    end

    private def reject_target!(span : SourceSpan) : NoReturn
      @session.reject(span, ParseIssueCode::ExpectedExpression,
        "expected a variable, an instance variable or '_' after out")
    end

    # Nothing may continue the target. The argument list reports its own
    # delimiters, and keywords such as `if` or `do` belong to the outer call.
    private def refuse_continuation! : Nil
      following = @session.peek_after_ignored(0)
      return if following.nil? || following.is_a?(ParseTrivia)
      if token = following.as?(ParseToken)
        return if token.kind.in?(LexTokenKind::Comma, LexTokenKind::RightParen, LexTokenKind::RightBracket,
                    LexTokenKind::RightBrace, LexTokenKind::Semicolon, LexTokenKind::LeftBrace, LexTokenKind::Keyword)
      end
      @session.unsupported(following.span, "an out argument cannot continue with this token")
    end
  end
end
