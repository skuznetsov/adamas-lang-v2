module AdamasV2
  # Parses a typed local as a common expression atom. Binding publication
  # happens only after its optional initializer has been parsed.
  private class TypedLocalDeclarationParser
    @session : ParseSession
    @types : TypeParser
    @layout : SyntaxSourceLayout

    def initialize(@session : ParseSession, @types : TypeParser)
      @layout = SyntaxSourceLayout.new(@session.revision)
    end

    def parse(
      target : ParseToken,
      context : StatementContext,
      expression_context : ExpressionParseContext,
      &parse_expression : StatementContext, ExpressionParseContext -> NodeRef
    ) : NodeRef
      unless ContextualNameGrammar.typed_local_target?(target.kind, target.value) &&
             @layout.valid_identifier_spelling?(target.value, allow_suffix: false) &&
             @layout.span_matches?(target.span, target.value)
        @session.unsupported(target.span, "typed local declaration requires an ordinary source identifier")
      end

      previous = @session.binding_state(target.value)
      if previous.try(&.initializing?)
        @session.reject(target.span, ParseIssueCode::SelfInitialization, "#{target.value} is still initializing")
      end

      @session.consume_item
      @session.with_scan_decision(LexScanDecision::TypeColon) do
        @session.skip_horizontal_and_comments
        token = @session.current_item.as?(ParseToken)
        unless token && token.kind.colon?
          @session.unsupported(token ? token.span : @session.eof_span, "typed local declaration requires ':'")
        end
        unless @layout.valid_typed_local_post_colon_space?(token.span.start_byte)
          @session.unsupported(token.span, "typed local declaration requires ASCII whitespace after ':'")
        end
        @session.consume_item
      end

      skip_declaration_trivia
      type = @types.parse("local declaration")
      type_span = @session.span_for(type)
      unless @layout.valid_typed_local_colon_gap?(target.span.end_byte, type_span.start_byte)
        @session.unsupported(@session.source_span(target.span.end_byte, type_span.start_byte), "typed local colon gap does not match source whitespace")
      end

      # The equals sign may touch either side of its adjacent syntax. Keep
      # newline handling after '=' separate so a following statement is not
      # consumed when this declaration has no initializer.
      @session.skip_horizontal_and_comments
      assign = @session.current_item.as?(ParseToken)
      initializer = if assign && assign.kind.assign?
                      @session.consume_item
                      skip_declaration_trivia
                      yield context, expression_context.fresh_expression_boundary
                    else
                      nil
                    end
      if initializer
        initializer_span = @session.span_for(initializer.not_nil!)
        unless @layout.valid_typed_local_initializer_gap?(type_span.end_byte, initializer_span.start_byte)
          @session.unsupported(@session.source_span(type_span.end_byte, initializer_span.start_byte), "typed local initializer gap does not match source whitespace")
        end
      end

      end_byte = initializer.try { |value| @session.span_for(value).end_byte } || type_span.end_byte
      declaration_span = @session.source_span(target.span.start_byte, end_byte)

      if previous.nil? && expression_context.argument_root_byte != target.span.start_byte
        @session.bind(target.value)
      end

      target_ref = @session.append(SyntaxNodeKind::Var, target.span, name: target.value)
      children = [target_ref, type]
      children << initializer if initializer
      @session.append(
        SyntaxNodeKind::TypedLocalDeclaration,
        declaration_span,
        children: children
      )
    end

    private def skip_declaration_trivia : Nil
      loop do
        @session.skip_horizontal_and_comments
        item = @session.raw_item_at(0).as?(ParseTrivia)
        break unless item && item.kind.newline?
        @session.consume_item
      end
    end
  end
end
