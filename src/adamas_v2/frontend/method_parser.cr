module AdamasV2
  # Owns nominal method headers and the source-owned body/end boundary. The
  # caller supplies body statement dispatch for this invocation only.
  private class MethodParser
    @session : ParseSession
    @expressions : ExpressionParser

    def initialize(@session : ParseSession, @expressions : ExpressionParser)
    end

    def parse_definition(
      keyword : ParseToken,
      statements : StatementContinuation,
      allow_self_receiver : Bool = false,
      allow_self_parameter : Bool = false,
    ) : NodeRef
      @session.consume_item
      receiver_ref : NodeRef? = nil
      name = @session.current_token
      unless name
        item = @session.current_item
        @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected a method name after 'def'")
      end
      if name.kind.keyword? && name.value == "self"
        @session.unsupported(name.span, "receiver-qualified method is outside this nominal-member route") unless allow_self_receiver
        receiver_token = name
        @session.consume_item
        dot = @session.current_token
        unless dot && dot.kind.dot?
          item = @session.current_item
          @session.unsupported(item ? item.span : @session.eof_span, "self receiver requires '.' before the method name")
        end
        @session.consume_item
        receiver_ref = @session.append(SyntaxNodeKind::MethodSelfReceiver, receiver_token.span, value: "self")
        name = @session.current_token
        unless name
          item = @session.current_item
          @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected a method name after 'self.'")
        end
      end
      unless method_name_token?(name.kind)
        if name.kind.integer_literal?
          @session.reject(name.span, ParseIssueCode::UnexpectedToken, "expected a method name after 'def'")
        end
        @session.unsupported(name.span, "method name form is outside the SourceSpan slice")
      end
      @session.consume_item

      parameters = [] of NodeRef
      names = Set(String).new
      signature_start = name.span.end_byte
      signature_end = name.span.end_byte
      has_parentheses = false
      @session.skip_horizontal_and_comments
      if opening = @session.current_token
        if opening.kind.left_paren?
          @session.unsupported(opening.span, "receiver-qualified method parameters are outside the SourceSpan slice") if receiver_ref
          has_parentheses = true
          signature_start = opening.span.start_byte
          closing, parameters = parse_parameters(opening, names, allow_self_parameter)
          signature_end = closing.span.end_byte
          @session.skip_horizontal_and_comments
        end
      end

      signature_children = parameters.dup
      if colon = @session.current_token
        if colon.kind.colon?
          @session.consume_item
          return_type = if receiver_ref && (self_type = @session.current_token) && self_type.kind.keyword? && self_type.value == "self"
                          @session.consume_item
                          @session.append(SyntaxNodeKind::SelfType, self_type.span, value: "self")
                        else
                          @expressions.parse_path("method result type")
                        end
          signature_children << return_type
          signature_end = @session.span_for(return_type).end_byte
          if receiver_ref || (parameters.empty? && !has_parentheses)
            signature_start = colon.span.start_byte
          end
        end
      end

      if receiver_ref && signature_children.empty?
        item = @session.current_item
        @session.unsupported(item ? item.span : @session.eof_span, "receiver-qualified method requires a result restriction")
      end

      signature_span = @session.source_span(signature_start, signature_end)
      signature = @session.append(SyntaxNodeKind::MethodSignature, signature_span, children: signature_children)
      consume_body_separator!(keyword)

      @session.with_bindings(names) do
        body_statements = parse_method_body(statements)
        ending = consume_end!("method definition")
        body_ref = body_node(body_statements)
        body_span = body_ref ? @session.span_for(body_ref.not_nil!) : @session.source_span(ending.span.start_byte, ending.span.start_byte)
        body = @session.append(SyntaxNodeKind::MethodBody, body_span, children: body_ref ? [body_ref.not_nil!] : [] of NodeRef)
        method_children = if receiver_ref
                            [receiver_ref.not_nil!, signature, body]
                          else
                            [signature, body]
                          end
        @session.append(
          SyntaxNodeKind::MethodDef,
          @session.source_span(keyword.span.start_byte, ending.span.end_byte),
          name: name.value,
          children: method_children,
          name_span: name.span,
          end_span: ending.span
        )
      end
    end

    private def parse_parameters(opening : ParseToken, names : Set(String), allow_self_parameter : Bool) : Tuple(ParseToken, Array(NodeRef))
      @session.consume_item
      @session.with_nesting(opening.span, "method signature") do
        parameters = [] of NodeRef
        @session.skip_horizontal_and_comments
        if item = @session.current_item
          @session.unsupported(item.span, "multiline method signatures are outside the SourceSpan slice") if item.is_a?(ParseTrivia) && item.kind.newline?
        end
        if closing = @session.current_token
          if closing.kind.right_paren?
            @session.consume_item
            return {closing, parameters}
          end
        end

        loop do
          token = @session.current_token
          unless token
            item = @session.current_item
            @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected a typed method parameter")
          end
          if token.kind.star?
            @session.unsupported(token.span, "splat method parameters are outside the SourceSpan slice")
          end
          if token.kind.comma?
            @session.reject(token.span, ParseIssueCode::UnexpectedToken, "expected a method parameter after ','")
          end
          is_instance_variable = token.kind.instance_variable?
          unless is_instance_variable || token.kind.identifier?
            @session.unsupported(token.span, "method parameter form is outside the SourceSpan slice")
          end
          parameter_name = if is_instance_variable
                             token.value.byte_slice(1, token.value.bytesize - 1)
                           else
                             token.value
                           end
          if names.includes?(parameter_name)
            @session.reject(token.span, ParseIssueCode::UnexpectedToken, "duplicate method parameter #{parameter_name}")
          end
          names << parameter_name
          @session.consume_item
          @session.skip_horizontal_and_comments
          colon = @session.current_token
          unless colon && colon.kind.colon?
            item = @session.current_item
            @session.unsupported(item ? item.span : @session.eof_span, "untyped method parameters are outside the SourceSpan slice")
          end
          @session.consume_item
          @session.skip_horizontal_and_comments
          if item = @session.current_item
            @session.unsupported(item.span, "multiline method signatures are outside the SourceSpan slice") if item.is_a?(ParseTrivia) && item.kind.newline?
          end
          type_token = @session.current_token
          type = if type_token && type_token.kind.keyword? && type_token.value == "self"
                   @session.unsupported(type_token.span, "Self parameter requires a direct receiver-free nominal MethodDef") unless allow_self_parameter && !is_instance_variable
                   @session.consume_item
                   @session.append(SyntaxNodeKind::SelfType, type_token.span, value: "self")
                 else
                   @expressions.parse_path("method parameter type")
                 end
          if following = @session.current_token
            if following.kind.left_paren?
              @session.unsupported(following.span, "generic method parameter types are outside the SourceSpan slice")
            end
          end
          type_span = @session.span_for(type)
          parameter_span = @session.source_span(token.span.start_byte, type_span.end_byte)
          kind = is_instance_variable ? SyntaxNodeKind::InstanceVariableParameter : SyntaxNodeKind::MethodParameter
          parameters << @session.append(kind, parameter_span, name: parameter_name, children: [type], name_span: token.span)
          @session.skip_horizontal_and_comments

          following = @session.current_token
          unless following
            item = @session.current_item
            @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected ',' or ')' after method parameter")
          end
          if following.kind.comma?
            @session.consume_item
            @session.skip_horizontal_and_comments
            if closing = @session.current_token
              if closing.kind.right_paren?
                @session.unsupported(closing.span, "trailing method parameter comma is outside the SourceSpan slice")
              end
            end
          elsif following.kind.right_paren?
            @session.consume_item
            return {following, parameters}
          else
            @session.reject(following.span, ParseIssueCode::UnexpectedToken, "expected ',' or ')' after method parameter")
          end
        end
      end
    end

    private def method_name_token?(kind : LexTokenKind) : Bool
      kind.identifier? || kind.in?(LexTokenKind::EqualEqual, LexTokenKind::NotEqual, LexTokenKind::Less,
        LexTokenKind::LessEqual, LexTokenKind::Greater, LexTokenKind::GreaterEqual)
    end

    private def consume_body_separator!(keyword : ParseToken) : Nil
      separated = false
      loop do
        item = @session.current_item
        case item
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
        @session.skip_horizontal_and_comments
      end
      @session.unsupported(keyword.span, "method header requires a statement separator") unless separated
    end

    private def parse_method_body(statements : StatementContinuation) : Array(NodeRef)
      result = [] of NodeRef
      loop do
        @session.skip_horizontal_and_comments
        item = @session.current_item
        break unless item
        if token = item.as?(ParseToken)
          break if token.kind.keyword? && token.value == "end"
          if token.kind.keyword? && token.value.in?("else", "elsif", "then")
            @session.reject(token.span, ParseIssueCode::UnexpectedToken, "unexpected keyword #{token.value}")
          end
        end
        result << statements.call(StatementContext::MethodBody)
        @session.skip_horizontal_and_comments
        case item = @session.current_item
        when nil
          break
        when ParseTrivia
          if item.kind.newline?
            consume_body_separators
          else
            @session.unsupported(item.span, "unexpected trivia after method statement")
          end
        when ParseToken
          if item.kind.semicolon?
            consume_body_separators
          elsif item.kind.keyword? && item.value == "end"
            break
          else
            @session.unsupported(item.span, "same-line method body syntax is outside the SourceSpan slice")
          end
        else
          @session.unsupported(item.span, "method body syntax is outside the SourceSpan slice")
        end
      end
      result
    end

    private def consume_body_separators : Nil
      loop do
        @session.skip_horizontal_and_comments
        item = @session.current_item
        case item
        when ParseTrivia
          if item.kind.newline?
            @session.consume_item
          else
            break
          end
        when ParseToken
          if item.kind.semicolon?
            @session.consume_item
          else
            break
          end
        else
          break
        end
      end
    end

    private def consume_end!(construct : String) : ParseToken
      token = @session.current_token
      if token && token.kind.keyword? && token.value == "end"
        @session.consume_item.as(ParseToken)
      elsif token
        @session.reject(token.span, ParseIssueCode::UnexpectedToken, "expected 'end' to close #{construct}")
      else
        @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected 'end' to close #{construct}")
      end
    end

    private def body_node(statements : Array(NodeRef)) : NodeRef?
      return nil if statements.empty?
      return statements.first if statements.size == 1

      @session.append(
        SyntaxNodeKind::Expressions,
        @session.source_span(@session.span_for(statements.first).start_byte, @session.span_for(statements.last).end_byte),
        children: statements
      )
    end
  end
end
