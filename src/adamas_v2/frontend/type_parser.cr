module AdamasV2
  # Caller-owned annotation syntax. Paths share the expression recognizer;
  # nullable suffixes are iterated so AST depth, rather than host recursion,
  # remains the limiting resource.
  private class TypeParser
    @session : ParseSession
    @paths : PathParser

    def initialize(@session : ParseSession, @paths : PathParser)
    end

    def parse(description : String) : NodeRef
      @session.with_scan_decision(LexScanDecision::TypeSyntax) do
        parse_scoped(description)
      end
    end

    private def parse_scoped(description : String) : NodeRef
      # Grouped types are valid Crystal syntax but are not part of this
      # bounded grammar. Classify them before the path parser can reject the
      # opening parenthesis as a missing constant.
      @session.skip_horizontal_and_comments
      if first = @session.current_token
        if first.kind.identifier? && first.value == "self?"
          @session.unsupported(first.span, "self? type syntax is outside the parser slice")
        end
        if first.kind.keyword? && first.value == "self"
          @session.unsupported(first.span, "self type syntax is governed by its existing caller policy")
        end
        if first.kind.keyword? && first.value == "typeof"
          following = @session.peek_after_ignored(1).as?(ParseToken)
          if following && following.kind.left_paren?
            @session.unsupported(first.span, "typeof type syntax is outside the parser slice")
          end
        end
        if first.kind.underscore?
          @session.unsupported(first.span, "underscore type syntax is outside the parser slice")
        end
        @session.unsupported(first.span, "grouped type syntax is outside the parser slice") if first.kind.left_paren?
      end

      node = @paths.parse(description)
      loop do
        question = @session.current_token
        break unless question && question.kind.question?

        @session.consume_item
        child_span = @session.span_for(node)
        node = @session.append(
          SyntaxNodeKind::NilableType,
          @session.source_span(child_span.start_byte, question.span.end_byte),
          children: [node]
        )
      end

      # Keep other pin-valid type productions outside this slice with a
      # tree-free Unsupported result. In particular, the caller must not
      # later misclassify generic arguments or union separators as malformed
      # annotation delimiters.
      if suffix = @session.current_token
        if suffix.kind.left_paren?
          @session.unsupported(suffix.span, "generic type syntax is outside the parser slice")
        elsif suffix.kind.or?
          @session.unsupported(suffix.span, "union type syntax is outside the parser slice")
        end
      end

      node
    end
  end
end
