module AdamasV2
  # Parses the bounded command form of a direct nominal Property member.
  # Argument expressions and types remain owned by their existing parsers.
  private class PropertyMemberParser
    @session : ParseSession
    @expressions : ExpressionParser
    @transfer_entry_guard : CommonTransferEntryGuard

    def initialize(@session : ParseSession, proc_body_statements : StatementContinuation)
      @expressions = ExpressionParser.new(@session, proc_body_statements)
      @transfer_entry_guard = CommonTransferEntryGuard.new(@session)
    end

    def handles?(token : ParseToken) : Bool
      token.kind.identifier? && token.value == "property"
    end

    def zero_argument_command_ahead? : Bool
      argument_boundary?(@session.peek_after_ignored(1))
    end

    def parse(keyword : ParseToken) : NodeRef
      unless handles?(keyword)
        @session.unsupported(keyword.span, "nominal Property member requires the exact property command")
      end

      @session.consume_item
      @session.skip_horizontal_and_comments
      if token = @session.current_token
        if token.kind.left_paren?
          @session.unsupported(token.span, "parenthesized Property calls are outside the nominal member slice")
        end
      end

      arguments = [] of NodeRef
      unless argument_boundary?(@session.current_item)
        loop do
          arguments << parse_argument
          @session.skip_horizontal_and_comments
          delimiter = @session.current_item
          break unless delimiter.is_a?(ParseToken) && delimiter.kind.comma?

          comma = delimiter
          @session.consume_item
          skip_property_continuation_trivia
          if argument_boundary?(@session.current_item)
            @session.reject(comma.span, ParseIssueCode::ExpectedExpression, "expected a Property argument after ','")
          end
          if next_token = @session.current_token
            if next_token.kind.comma?
              @session.reject(next_token.span, ParseIssueCode::ExpectedExpression, "expected a Property argument")
            end
          end
        end
      end

      finish = arguments.last?.try { |argument| @session.span_for(argument).end_byte } || keyword.span.end_byte
      @session.append(
        SyntaxNodeKind::Call,
        @session.source_span(keyword.span.start_byte, finish),
        name: keyword.value,
        children: arguments,
        call_form: CallForm::NominalProperty,
        name_span: keyword.span
      )
    end

    private def parse_argument : NodeRef
      name = @session.current_token
      unless name && (name.kind.identifier? || ContextualNameGrammar.command_argument_keyword?(name.kind, name.value))
        item = @session.current_item
        @session.unsupported(item ? item.span : @session.eof_span, "nominal Property arguments must start with an identifier")
      end

      if name.value.ends_with?('?') || name.value.ends_with?('!')
        @session.unsupported(name.span, "suffix Property names are outside the nominal local-statement slice")
      end

      @session.consume_item
      @session.skip_horizontal_and_comments

      if property_type_colon?
        type = @expressions.parse_type("Property", StatementContext::NominalBody)
        target = @session.append(SyntaxNodeKind::Var, name.span, name: name.value)
        children = [target, type]
        type_span = @session.span_for(type)
        finish = type_span.end_byte

        @session.skip_horizontal_and_comments
        if assign = @session.current_token
          if assign.kind.assign?
            @session.consume_item
            value = parse_initializer(assign)
            initializer = @session.node_for(value)
            unless SyntaxNodeDeclarationValidator.property_initializer_kind?(initializer.kind)
              @session.unsupported(initializer.span, "expression is outside the typed Property initializer slice")
            end
            children << value
            finish = initializer.span.end_byte
          end
        end

        return @session.append(
          SyntaxNodeKind::TypeDeclaration,
          @session.source_span(name.span.start_byte, finish),
          children: children
        )
      end

      if assign = @session.current_token
        if assign.kind.assign?
          @session.consume_item
          previous = @session.binding_state(name.value)
          if previous.nil?
            @session.begin_binding(name.value)
          elsif previous.initializing?
            @session.reject(name.span, ParseIssueCode::SelfInitialization, "#{name.value} is still initializing")
          else
            # Reassigning an existing local keeps it visible in its own RHS.
          end
          value = parse_initializer(assign)
          if @session.empty_typed_hash_expression?(value)
            @session.unsupported(@session.span_for(value), "empty typed hashes require a typed Property initializer")
          end
          if @session.typed_array_literal_expression?(value)
            @session.unsupported(@session.span_for(value), "typed array literals require a typed Property initializer")
          end
          @session.bind(name.value)
          target = @session.append(SyntaxNodeKind::Var, name.span, name: name.value)
          return @session.append(
            SyntaxNodeKind::Assign,
            @session.source_span(name.span.start_byte, @session.span_for(value).end_byte),
            children: [target, value]
          )
        end
      end

      @expressions.parse_nominal_property_name(name)
    end

    private def parse_initializer(assign : ParseToken) : NodeRef
      @session.with_empty_typed_hash_preflight do
        @session.skip_horizontal_and_comments
        if item = @session.expression_start_item(StatementContext::NominalBody)
          if item.is_a?(ParseTrivia) && item.kind.newline?
            @session.unsupported(item.span, "line continuation after a Property initializer is outside the slice")
          end
          if token = item.as?(ParseToken)
            if token.kind.comma? || token.kind.semicolon? || token.kind.keyword? && token.value == "end"
              @session.reject(assign.span, ParseIssueCode::ExpectedExpression, "expected an expression after '='")
            end
          end
        else
          @session.reject(@session.eof_span, ParseIssueCode::ExpectedExpression, "expected an expression after '='")
        end

        @transfer_entry_guard.reject_leading_transfer!(StatementContext::NominalBody, "Property initializer")
        @expressions.parse(StatementContext::NominalBody)
      end
    end

    private def property_type_colon? : Bool
      @session.with_scan_decision(LexScanDecision::TypeColon) do
        token = @session.current_token
        if token && token.kind.colon?
          @session.consume_item
          true
        else
          false
        end
      end
    end

    private def argument_boundary?(item : ParseEvent?) : Bool
      case item
      when ParseTrivia
        item.kind.newline?
      when ParseToken
        item.kind.semicolon? || item.kind.keyword? && item.value == "end"
      when nil
        true
      else
        false
      end
    end

    private def skip_property_continuation_trivia : Nil
      loop do
        @session.skip_horizontal_and_comments
        item = @session.current_item
        break unless item.is_a?(ParseTrivia) && item.kind.newline?
        @session.advance_raw(1)
      end
    end
  end
end
