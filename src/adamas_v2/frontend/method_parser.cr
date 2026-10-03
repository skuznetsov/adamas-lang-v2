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
      parameter_type_position : TypeParsePosition = TypeParsePosition::Default,
      result_type_position : TypeParsePosition = TypeParsePosition::Default,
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
      has_default = false
      has_untyped_parameter = false
      result_colon : ParseToken? = nil
      @session.skip_horizontal_and_comments
      opening = @session.with_scan_decision(LexScanDecision::TypeColon) do
        token = @session.current_token
        if token && token.kind.left_paren?
          @session.consume_item
          token
        elsif token && token.kind.colon?
          @session.consume_item
          result_colon = token
          nil
        else
          nil
        end
      end
      if opening
        if opening.kind.left_paren?
          @session.unsupported(opening.span, "receiver-qualified method parameters are outside the SourceSpan slice") if receiver_ref
          has_parentheses = true
          signature_start = opening.span.start_byte
          parameter_position = receiver_ref ? TypeParsePosition::Default : parameter_type_position
          closing, parameters, has_default, has_untyped_parameter = @session.with_bindings(Set(String).new) do
            parse_parameters(opening, names, allow_self_parameter, parameter_position)
          end
          signature_end = closing.span.end_byte
          @session.skip_horizontal_and_comments
        end
      end

      signature_children = parameters.dup
      unless result_colon
        result_colon = @session.with_scan_decision(LexScanDecision::TypeColon) do
          token = @session.current_token
          if token && token.kind.colon?
            @session.consume_item
            token
          else
            nil
          end
        end
      end
      if colon = result_colon
        return_type = if self_type = @session.current_token
                        if self_type.kind.keyword? && self_type.value == "self"
                          unless receiver_ref
                            @session.unsupported(self_type.span, "self method result requires the existing receiver-qualified policy")
                          end
                          @session.consume_item
                          @session.append(SyntaxNodeKind::SelfType, self_type.span, value: "self")
                        else
                          result_position = receiver_ref ? TypeParsePosition::Default : result_type_position
                          @expressions.parse_type_with_details("method result", result_position).ref
                        end
                      else
                        result_position = receiver_ref ? TypeParsePosition::Default : result_type_position
                        @expressions.parse_type_with_details("method result", result_position).ref
                      end
        signature_children << return_type
        signature_end = @session.span_for(return_type).end_byte
        if receiver_ref || (parameters.empty? && !has_parentheses)
          signature_start = colon.span.start_byte
        end
      end

      if receiver_ref && signature_children.empty?
        item = @session.current_item
        @session.unsupported(item ? item.span : @session.eof_span, "receiver-qualified method requires a result restriction")
      end

      signature_span = @session.source_span(signature_start, signature_end)
      if has_default || has_untyped_parameter
        layout = SyntaxSourceLayout.new(@session.revision)
        unless layout.line_terminator_free?(signature_span.start_byte, signature_span.end_byte)
          @session.unsupported(signature_span, "multiline method signatures are outside the SourceSpan slice")
        end
      end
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

    private def parse_parameters(
      opening : ParseToken,
      names : Set(String),
      allow_self_parameter : Bool,
      parameter_type_position : TypeParsePosition,
    ) : Tuple(ParseToken, Array(NodeRef), Bool, Bool)
      @session.with_nesting(opening.span, "method signature") do
        parameters = [] of NodeRef
        has_default = false
        has_untyped_parameter = false
        @session.skip_horizontal_and_comments
        if item = @session.current_item
          @session.unsupported(item.span, "multiline method signatures are outside the SourceSpan slice") if item.is_a?(ParseTrivia) && item.kind.newline?
        end
        if closing = @session.current_token
          if closing.kind.right_paren?
            @session.consume_item
            return {closing, parameters, has_default, has_untyped_parameter}
          end
        end

        loop do
          token = @session.current_token
          unless token
            item = @session.current_item
            @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected a method parameter")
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
          colon = @session.with_scan_decision(LexScanDecision::TypeColon) do
            candidate = @session.current_token
            if candidate && candidate.kind.colon?
              @session.consume_item
              candidate
            else
              nil
            end
          end

          restriction : NodeRef? = nil
          if colon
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
                     type_position = is_instance_variable ? TypeParsePosition::Default : parameter_type_position
                     parsed_type = @expressions.parse_type_with_details("method parameter", type_position)
                     parsed_type.ref
                   end
            restriction = type
          else
            if is_instance_variable
              item = @session.current_item
              @session.unsupported(item ? item.span : token.span, "untyped instance-variable method parameters are outside the SourceSpan slice")
            end
            if item = @session.current_item
              @session.unsupported(item.span, "multiline method signatures are outside the SourceSpan slice") if item.is_a?(ParseTrivia) && item.kind.newline?
            end
            following = @session.current_token
            unless following && following.kind.in?(LexTokenKind::Assign, LexTokenKind::Comma, LexTokenKind::RightParen)
              item = @session.current_item
              @session.unsupported(item ? item.span : @session.eof_span, "untyped method parameter header form is outside the SourceSpan slice")
            end
            has_untyped_parameter = true
          end

          previous_default = has_default
          default_ref : NodeRef? = nil
          if equals = @session.current_token
            if equals.kind.assign?
              @session.consume_item
              @session.skip_horizontal_and_comments
              if item = @session.current_item
                @session.unsupported(item.span, "multiline method parameter defaults are outside the SourceSpan slice") if item.is_a?(ParseTrivia) && item.kind.newline?
                if rhs_start = item.as?(ParseToken)
                  @session.reject(rhs_start.span, ParseIssueCode::ExpectedExpression, "expected one expression after method parameter default '='") if rhs_start.kind.assign?
                end
              else
                @session.reject(@session.eof_span, ParseIssueCode::ExpectedExpression, "expected one expression after method parameter default '='")
              end
              expression = @expressions.parse(StatementContext::MethodBody)
              expression_span = @session.span_for(expression)
              layout = SyntaxSourceLayout.new(@session.revision)
              default_span = @session.source_span(equals.span.start_byte, expression_span.end_byte)
              unless layout.valid_parameter_default_layout?(default_span, expression_span)
                @session.unsupported(default_span, "multiline or unsupported method parameter default layout")
              end
              default_ref = @session.append(SyntaxNodeKind::ParameterDefault, default_span, children: [expression])
              has_default = true
              @session.skip_horizontal_and_comments
              if item = @session.current_item
                @session.unsupported(item.span, "multiline method signatures with defaults are outside the SourceSpan slice") if item.is_a?(ParseTrivia) && item.kind.newline?
              end
            end
          elsif previous_default
            @session.reject(token.span, ParseIssueCode::UnexpectedToken, "method parameter following a default must also have a default")
          end
          if previous_default && default_ref.nil?
            @session.reject(token.span, ParseIssueCode::UnexpectedToken, "method parameter following a default must also have a default")
          end

          parameter_end = if default_ref
                            @session.span_for(default_ref.not_nil!).end_byte
                          elsif restriction
                            @session.span_for(restriction.not_nil!).end_byte
                          else
                            token.span.end_byte
                          end
          parameter_span = @session.source_span(token.span.start_byte, parameter_end)
          kind = is_instance_variable ? SyntaxNodeKind::InstanceVariableParameter : SyntaxNodeKind::MethodParameter
          parameter_children = [] of NodeRef
          parameter_children << restriction.not_nil! if restriction
          parameter_children << default_ref.not_nil! if default_ref
          parameters << @session.append(kind, parameter_span, name: parameter_name, children: parameter_children, name_span: token.span)
          @session.skip_horizontal_and_comments
          if item = @session.current_item
            if item.is_a?(ParseTrivia) && item.kind.newline? && (has_default || has_untyped_parameter)
              @session.unsupported(item.span, "multiline method signatures are outside the SourceSpan slice")
            end
            if item.is_a?(ParseTrivia) && item.kind.newline? && !restriction.nil? &&
               next_significant_after_trivia?.try(&.kind.right_paren?)
              @session.unsupported(item.span, "multiline method parameter header is outside the SourceSpan slice")
            end
          end

          following = @session.current_token
          unless following
            item = @session.current_item
            @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected ',' or ')' after method parameter")
          end
          if following.kind.comma?
            @session.consume_item
            @session.skip_horizontal_and_comments
            if item = @session.current_item
              if item.is_a?(ParseTrivia) && item.kind.newline?
                @session.unsupported(item.span, "multiline method signatures are outside the SourceSpan slice")
              end
            end
            @session.bind(parameter_name)
            if closing = @session.current_token
              if closing.kind.right_paren?
                @session.unsupported(closing.span, "trailing method parameter comma is outside the SourceSpan slice")
              end
            end
          elsif following.kind.right_paren?
            @session.consume_item
            @session.bind(parameter_name)
            return {following, parameters, has_default, has_untyped_parameter}
          elsif default_ref
            @session.unsupported(following.span, "method parameter default expression form is outside the SourceSpan slice")
          else
            @session.reject(following.span, ParseIssueCode::UnexpectedToken, "expected ',' or ')' after method parameter")
          end
        end
      end
    end

    private def next_significant_after_trivia? : ParseToken?
      offset = 0
      while item = @session.raw_item_at(offset)
        case item
        when ParseTrivia
          offset += 1
        when ParseToken
          return item
        else
          return nil
        end
      end
      nil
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
      StatementBodyParser.new(@session).parse_until_end(statements, "method")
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
