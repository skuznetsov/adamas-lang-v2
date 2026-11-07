module AdamasV2
  # Shared source form for direct include/extend declarations. The target
  # grammar stays the same for nominal bodies and admitted C struct bodies.
  private class IncludeParser
    @session : ParseSession
    @expressions : ExpressionParser

    def initialize(@session : ParseSession, @expressions : ExpressionParser)
    end

    def parse(keyword : ParseToken, context : StatementContext) : NodeRef
      unless keyword.kind.keyword? && keyword.value.in?("include", "extend")
        @session.unsupported(keyword.span, "mixin declaration requires its source-owned keyword")
      end

      @session.consume_item
      skip_target_trivia
      @session.with_scan_decision(LexScanDecision::TypeColon) do
        if target = @session.current_token
          if target.kind.colon?
            @session.reject(
              target.span,
              ParseIssueCode::UnexpectedToken,
              "#{keyword.value} target must be a constant path or generic type"
            )
          end
        end
      end
      target = if token = @session.current_token
                 if token.kind.keyword? && token.value == "self"
                   @session.consume_item
                   @session.append(SyntaxNodeKind::Var, token.span, name: "self")
                 else
                   @expressions.parse_path_or_generic_target("#{keyword.value} target", context)
                 end
               else
                 @expressions.parse_path_or_generic_target("#{keyword.value} target", context)
               end
      target_node = @session.node_for(target)
      @session.append(
        keyword.value == "extend" ? SyntaxNodeKind::Extend : SyntaxNodeKind::Include,
        @session.source_span(keyword.span.start_byte, target_node.span.end_byte),
        children: [target]
      )
    end

    private def skip_target_trivia : Nil
      while item = @session.raw_item_at(0)
        trivia = item.as?(ParseTrivia)
        break unless trivia && (trivia.kind.horizontal_space? || trivia.kind.comment? || trivia.kind.newline?)
        @session.advance_raw(1)
      end
    end
  end
end
