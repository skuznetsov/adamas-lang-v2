module AdamasV2
  # Parses only the local declaration form selected by ParserRun's direct
  # method-body lookahead. Expression parsing remains caller-owned so this
  # helper cannot manufacture statement-slot or nested-expression grants.
  private class TypedLocalDeclarationParser
    @layout : SyntaxSourceLayout
    @transfer_entry_guard : CommonTransferEntryGuard

    def initialize(@session : ParseSession, @expressions : ExpressionParser)
      @layout = SyntaxSourceLayout.new(@session.revision)
      @transfer_entry_guard = CommonTransferEntryGuard.new(@session)
    end

    def parse(target : ParseToken, context : StatementContext, &parse_expression : StatementContext -> NodeRef) : NodeRef
      unless ContextualNameGrammar.typed_local_target?(target.kind, target.value) &&
             @layout.valid_identifier_spelling?(target.value, allow_suffix: false) &&
             @layout.span_matches?(target.span, target.value)
        @session.unsupported(target.span, "typed local declaration requires an ordinary source identifier")
      end
      if previous = @session.binding_state(target.value)
        if previous.initializing?
          @session.reject(target.span, ParseIssueCode::SelfInitialization, "#{target.value} is still initializing")
        end
        @session.unsupported(target.span, "typed local declaration must introduce a fresh local")
      end

      @session.consume_item
      @session.with_scan_decision(LexScanDecision::TypeColon) do
        @session.skip_horizontal_and_comments
        token = @session.current_item.as?(ParseToken)
        unless token && token.kind.colon?
          @session.unsupported(token ? token.span : @session.eof_span, "typed local declaration requires ':'")
        end
        unless @layout.valid_typed_local_post_colon_space?(token.span.start_byte)
          @session.unsupported(token.span, "typed local declaration requires horizontal whitespace after ':'")
        end
        @session.consume_item
      end

      type = @expressions.parse_type("local declaration")

      @session.skip_horizontal_and_comments
      assign = @session.current_item.as?(ParseToken)
      unless assign && assign.kind.assign?
        item = @session.current_item
        @session.unsupported(item ? item.span : @session.eof_span, "typed local declaration requires an initializer")
      end
      @session.consume_item

      @session.begin_binding(target.value)
      @session.skip_horizontal_and_comments
      if @session.expression_start_item(context).as?(ParseTrivia).try(&.kind.newline?)
        item = @session.expression_start_item(context).as(ParseTrivia)
        @session.unsupported(item.span, "typed local initializer must remain on one source line")
      end
      @transfer_entry_guard.reject_leading_transfer!(context, "typed local initializer")
      initializer = yield context
      initializer_span = @session.span_for(initializer)
      declaration_span = @session.source_span(target.span.start_byte, initializer_span.end_byte)
      unless @layout.line_terminator_free?(declaration_span.start_byte, declaration_span.end_byte) &&
             @layout.valid_horizontal_operator_gap?(target.span.end_byte, @session.span_for(type).start_byte, ':') &&
             @layout.valid_horizontal_operator_gap?(@session.span_for(type).end_byte, initializer_span.start_byte, '=')
        @session.unsupported(declaration_span, "typed local declaration requires same-line horizontal operator gaps")
      end

      @session.bind(target.value)
      target_ref = @session.append(SyntaxNodeKind::Var, target.span, name: target.value)
      @session.append(
        SyntaxNodeKind::TypedLocalDeclaration,
        declaration_span,
        children: [target_ref, type, initializer]
      )
    end
  end
end
