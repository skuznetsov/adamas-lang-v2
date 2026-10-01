module AdamasV2
  # Keeps nominal member dispatch and visibility ownership separate from the
  # declaration headers and from ParserRun's legacy expression grammar.
  private class NominalMemberParser
    @session : ParseSession
    @expressions : ExpressionParser
    @methods : MethodParser

    def initialize(@session : ParseSession)
      @expressions = ExpressionParser.new(@session)
      @methods = MethodParser.new(@session, @expressions)
    end

    def parse_statement(token : LexToken, statements : StatementContinuation) : NodeRef
      if token.kind.keyword? && token.value == "def"
        return @methods.parse_definition(token, statements, allow_self_receiver: true)
      end

      if token.kind.keyword? && token.value.in?("private", "protected")
        return parse_visibility_modifier(token, statements)
      end

      if token.kind.instance_variable?
        return parse_instance_variable_declaration(token)
      end

      if token.kind.class_variable?
        return parse_class_variable_assignment(token)
      end

      if token.kind.identifier? && token.value == "getter"
        return parse_getter(token)
      end

      @session.unsupported(token.span, "nominal member form is outside the SourceSpan slice")
    end

    def parse_visibility_modifier(keyword : LexToken, statements : StatementContinuation) : NodeRef
      visibility = keyword.value == "private" ? DeclarationVisibility::Private : DeclarationVisibility::Protected
      @session.consume_item
      @session.skip_horizontal_and_comments
      declaration = @session.current_token
      unless declaration && declaration.kind.keyword? && declaration.value == "def"
        @session.unsupported(keyword.span, "member visibility wrapper requires a method definition")
      end
      method = @methods.parse_definition(declaration, statements)
      @session.append(
        SyntaxNodeKind::VisibilityModifier,
        @session.source_span(keyword.span.start_byte, @session.span_for(method).end_byte),
        children: [method],
        visibility: visibility
      )
    end

    private def parse_instance_variable_declaration(variable : LexToken) : NodeRef
      @session.consume_item
      @session.skip_horizontal_and_comments
      colon = @session.current_token
      unless colon && colon.kind.colon?
        item = @session.current_item
        @session.unsupported(item ? item.span : @session.eof_span, "typed instance-variable declaration requires ':'")
      end
      @session.consume_item
      path = @expressions.parse_path("instance-variable type")
      target = @session.append(SyntaxNodeKind::InstanceVariable, variable.span, name: variable.value)
      @session.append(
        SyntaxNodeKind::TypeDeclaration,
        @session.source_span(variable.span.start_byte, @session.span_for(path).end_byte),
        children: [target, path]
      )
    end

    private def parse_class_variable_assignment(variable : LexToken) : NodeRef
      name = @expressions.validated_class_variable_name(variable)
      following = @session.peek_after_ignored(1).as?(LexToken)
      unless following && following.kind.assign?
        range = following && following.kind.colon? ? following.span : variable.span
        @session.unsupported(range, "nominal class-variable members require an initializer")
      end

      @session.consume_item
      assign = @session.current_token || @session.reject(@session.eof_span, ParseIssueCode::ExpectedExpression, "expected '=' after class variable")
      @session.reject(assign.span, ParseIssueCode::UnexpectedToken, "expected '=' after class variable") unless assign.kind.assign?
      @session.consume_item
      skip_class_variable_initializer_trivia
      if item = @session.current_item
        if token = item.as?(LexToken)
          if token.kind.keyword? && token.value == "end"
            @session.reject(assign.span, ParseIssueCode::ExpectedExpression, "expected an expression after '='")
          end
        end
      else
        @session.reject(assign.span, ParseIssueCode::ExpectedExpression, "expected an expression after '='")
      end

      value = @expressions.parse(StatementContext::NominalBody)
      target = @session.append(SyntaxNodeKind::ClassVariable, variable.span, name: name)
      value_span = @session.span_for(value)
      @session.append(
        SyntaxNodeKind::Assign,
        @session.source_span(variable.span.start_byte, value_span.end_byte),
        children: [target, value]
      )
    end

    private def skip_class_variable_initializer_trivia : Nil
      loop do
        item = @session.current_item
        break unless item.is_a?(LexTrivia) && item.kind.newline?
        @session.advance_raw(1)
      end
    end

    private def parse_getter(keyword : LexToken) : NodeRef
      @session.consume_item
      @session.skip_horizontal_and_comments
      name = @session.current_token
      unless name
        item = @session.current_item
        @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected a getter name")
      end
      unless name.kind.identifier?
        @session.unsupported(name.span, "getter name form is outside the SourceSpan slice")
      end
      @session.consume_item
      @session.skip_horizontal_and_comments
      colon = @session.current_token
      unless colon && colon.kind.colon?
        item = @session.current_item
        @session.unsupported(item ? item.span : @session.eof_span, "typed getter requires ':'")
      end
      @session.consume_item
      type = @expressions.parse_path("getter type")
      type_span = @session.span_for(type)
      target = @session.append(SyntaxNodeKind::Var, name.span, name: name.value)
      declaration = @session.append(
        SyntaxNodeKind::TypeDeclaration,
        @session.source_span(name.span.start_byte, type_span.end_byte),
        children: [target, type]
      )
      @session.append(
        SyntaxNodeKind::Call,
        @session.source_span(keyword.span.start_byte, type_span.end_byte),
        name: keyword.value,
        children: [declaration],
        call_form: CallForm::ImplicitArguments,
        name_span: keyword.span
      )
    end
  end
end
