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
      instance_variable_parameter_type_position : TypeParsePosition = TypeParsePosition::Default,
      result_type_position : TypeParsePosition = TypeParsePosition::Default,
      receiver_parameter_type_position : TypeParsePosition = TypeParsePosition::Default,
      receiver_result_type_position : TypeParsePosition = TypeParsePosition::Default,
      allow_multiline_typed_header : Bool = false,
      allow_direct_self_case : Bool = false,
      allow_visibility_self_case : Bool = false,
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
      unless method_name_token?(name.kind) ||
             (receiver_ref.nil? && name.kind.keyword? && name.value == "union")
        if name.kind.integer_literal? || name.kind.char_literal?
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
      has_instance_variable_parameter = false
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
          has_parentheses = true
          signature_start = opening.span.start_byte
          parameter_position = receiver_ref ? receiver_parameter_type_position : parameter_type_position
          instance_variable_parameter_position = receiver_ref ? TypeParsePosition::Default : instance_variable_parameter_type_position
          closing, parameters, has_default, has_untyped_parameter, has_instance_variable_parameter = @session.with_bindings(Set(String).new) do
            parse_parameters(
              opening,
              names,
              allow_self_parameter && receiver_ref.nil?,
              parameter_position,
              instance_variable_parameter_position,
              !receiver_ref.nil?,
              allow_multiline_typed_header
            )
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
                          @session.consume_item
                          @session.append(SyntaxNodeKind::SelfType, self_type.span, value: "self")
                        else
                          result_position = receiver_ref ? receiver_result_type_position : result_type_position
                          @expressions.parse_type_with_details("method result", result_position).ref
                        end
                      else
                        result_position = receiver_ref ? receiver_result_type_position : result_type_position
                        @expressions.parse_type_with_details("method result", result_position).ref
                      end
        signature_children << return_type
        signature_end = @session.span_for(return_type).end_byte
        unless has_parentheses
          signature_start = colon.span.start_byte
        end
      end

      if receiver_ref && result_colon.nil?
        item = @session.current_item
        @session.unsupported(item ? item.span : @session.eof_span, "receiver-qualified method requires a result restriction")
      end

      signature_span = @session.source_span(signature_start, signature_end)
      if has_default || has_untyped_parameter || has_instance_variable_parameter
        layout = SyntaxSourceLayout.new(@session.revision)
        multiline_special_owner = allow_multiline_typed_header && receiver_ref.nil? && !has_untyped_parameter
        if !layout.line_terminator_free?(signature_span.start_byte, signature_span.end_byte) &&
           (has_untyped_parameter || ((has_default || has_instance_variable_parameter) && !multiline_special_owner))
          @session.unsupported(signature_span, "multiline method signatures are outside the SourceSpan slice")
        end
      end
      signature = @session.append(SyntaxNodeKind::MethodSignature, signature_span, children: signature_children)
      @session.with_empty_typed_hash_preflight do
        consume_body_separator!(keyword)

        @session.with_bindings(names) do
          statement_slot = if receiver_ref
                             if allow_visibility_self_case
                               signature_node = @session.node_for(signature)
                               if DirectSelfNominalMethodSignaturePolicy.valid_for_case?(signature_node) { |ref| @session.node_for(ref) }
                                 StatementSlot::VisibilitySelfCaseMethodBody
                               else
                                 StatementSlot::Disabled
                               end
                             elsif allow_direct_self_case
                               signature_node = @session.node_for(signature)
                               if DirectSelfNominalMethodSignaturePolicy.valid_for_case?(signature_node) { |ref| @session.node_for(ref) }
                                 StatementSlot::DirectSelfCaseMethodBody
                               else
                                 StatementSlot::Disabled
                               end
                             else
                               StatementSlot::Disabled
                             end
                           else
                             StatementSlot::DirectMethodBody
                           end
          if statement_slot == StatementSlot::DirectSelfCaseMethodBody
            @session.with_assignment_rhs_if_method_scope(keyword.span.start_byte) do
              parse_method_definition(keyword, name, receiver_ref, signature, statements, statement_slot, names)
            end
          else
            parse_method_definition(keyword, name, receiver_ref, signature, statements, statement_slot, names)
          end
        end
      end
    end

    private def parse_method_definition(
      keyword : ParseToken,
      name : ParseToken,
      receiver : NodeRef?,
      signature : NodeRef,
      statements : StatementContinuation,
      statement_slot : StatementSlot,
      parameter_names : Set(String),
    ) : NodeRef
      @session.with_loop_transfer_method_scope(
        direct_root: receiver.nil?,
        owner_static_candidate: loop_transfer_owner_static_candidate?(receiver, signature),
        self_case_candidate: statement_slot == StatementSlot::DirectSelfCaseMethodBody
      ) do
        body_statements = @session.with_receiver_bearing_method_body_scope(!receiver.nil?) do
          @session.with_exclusive_index_range_method_scope(!receiver.nil?, parameter_names) do
            parse_method_body(statements, statement_slot)
          end
        end
        super_statement = body_statements.find do |statement|
          node = @session.node_for(statement)
          node.kind.call? && node.name == "super" && node.call_form.try(&.parenthesized_direct?) == true
        end
        if super_call = super_statement
          unless body_statements.size == 1 && body_statements.first == super_call
            @session.unsupported(@session.span_for(super_call), "parenthesized super must be the sole MethodBody statement")
          end
        end
        ending = consume_end!("method definition")
        body_ref = body_node(body_statements)
        body_span = body_ref ? @session.span_for(body_ref.not_nil!) : @session.source_span(ending.span.start_byte, ending.span.start_byte)
        body = @session.append(SyntaxNodeKind::MethodBody, body_span, children: body_ref ? [body_ref.not_nil!] : [] of NodeRef)
        method_children = if receiver
                            [receiver, signature, body]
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

    private def loop_transfer_owner_static_candidate?(receiver : NodeRef?, signature_ref : NodeRef) : Bool
      return false unless receiver
      signature = @session.node_for(signature_ref)
      return false unless signature.kind.method_signature? && signature.children.size == 1
      result = @session.node_for(signature.children.first)
      return false unless result.kind.path? && result.children.size == 1 && !result.path_is_absolute
      segment = @session.node_for(result.children.first)
      segment.kind.path_segment? && segment.name == "Int32"
    end

    private def parse_parameters(
      opening : ParseToken,
      names : Set(String),
      allow_self_parameter : Bool,
      parameter_type_position : TypeParsePosition,
      instance_variable_parameter_type_position : TypeParsePosition,
      receiver_parameters : Bool,
      allow_multiline_typed_header : Bool,
    ) : Tuple(ParseToken, Array(NodeRef), Bool, Bool, Bool)
      @session.with_nesting(opening.span, "method signature") do
        parameters = [] of NodeRef
        has_default = false
        has_untyped_parameter = false
        has_instance_variable_parameter = false
        has_keyword_separator = false
        has_block_parameter = false
        positional_default_seen = false
        skip_admitted_header_gap!(opening.span.end_byte, "multiline method signatures are outside the SourceSpan slice", allow_multiline_typed_header)
        if closing = @session.current_token
          if closing.kind.right_paren?
            unless method_header_gap_valid?(opening.span.end_byte, closing.span.start_byte, false)
              @session.unsupported(closing.span, "multiline empty method parameter lists are outside the SourceSpan slice")
            end
            @session.consume_item
            return {closing, parameters, has_default, has_untyped_parameter, has_instance_variable_parameter}
          end
        end

        loop do
          token = @session.current_token
          unless token
            item = @session.current_item
            @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected a method parameter")
          end
          if token.kind.bitwise_and?
            @session.unsupported(token.span, "receiver-qualified methods do not admit typed block parameters") if receiver_parameters
            @session.unsupported(token.span, "typed block parameters after a keyword-only separator are outside the measured slice") if has_keyword_separator
            @session.reject(token.span, ParseIssueCode::UnexpectedToken, "method signature has more than one block parameter") if has_block_parameter
            block_parameter, block_name = MethodBlockParameterParser.new(@session).parse!(token)
            if block_name && names.includes?(block_name)
              @session.reject(@session.span_for(block_parameter), ParseIssueCode::UnexpectedToken, "duplicate method parameter #{block_name}")
            end
            names << block_name if block_name
            parameters << block_parameter
            has_block_parameter = true
            @session.skip_horizontal_and_comments
            following = @session.current_token
            unless following
              item = @session.current_item
              @session.unsupported(item.span, "multiline method signature after a block parameter is outside the measured slice") if item && item.as?(ParseTrivia).try(&.kind.newline?)
              @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::ExpectedRightParen, "expected ')' after method block parameter")
            end
            @session.unsupported(following.span, "method block parameter defaults are outside the measured slice") if following.kind.assign?
            if following.kind.comma?
              comma = following
              @session.consume_item
              skip_admitted_header_gap!(comma.span.end_byte, "multiline method signatures are outside the SourceSpan slice", allow_multiline_typed_header)
              if closing = @session.current_token
                if closing.kind.right_paren?
                  @session.consume_item
                  @session.bind(block_name) if block_name
                  return {closing, parameters, has_default, has_untyped_parameter, has_instance_variable_parameter}
                end
                @session.reject(closing.span, ParseIssueCode::UnexpectedToken, "method block parameter must be final")
              end
              item = @session.current_item
              @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::ExpectedRightParen, "expected ')' after method block parameter")
            elsif following.kind.right_paren?
              @session.consume_item
              @session.bind(block_name) if block_name
              return {following, parameters, has_default, has_untyped_parameter, has_instance_variable_parameter}
            else
              @session.reject(following.span, ParseIssueCode::UnexpectedToken, "expected ',' or ')' after method block parameter")
            end
          end
          if token.kind.star?
            @session.unsupported(token.span, "receiver-qualified methods do not admit a keyword-only separator") if receiver_parameters
            @session.unsupported(token.span, "keyword-only separator requires typed parameters") if has_untyped_parameter
            @session.unsupported(token.span, "method signature has more than one keyword-only separator") if has_keyword_separator
            separator, comma = BareMethodKeywordSeparatorParser.new(@session).parse!(token)
            parameters << separator
            has_keyword_separator = true
            positional_default_seen = false
            following = skip_admitted_header_gap!(comma.span.end_byte, "multiline method signatures are outside the SourceSpan slice", allow_multiline_typed_header)
            unless following && (following.kind.identifier? || following.kind.instance_variable?)
              item = @session.current_item
              @session.unsupported(item ? item.span : @session.eof_span, "keyword-only separator must be followed by a named parameter")
            end
            next
          end
          if token.kind.comma?
            @session.reject(token.span, ParseIssueCode::UnexpectedToken, "expected a method parameter after ','")
          end
          is_instance_variable = token.kind.instance_variable?
          @session.unsupported(token.span, "receiver-qualified methods do not admit instance-variable parameters") if receiver_parameters && is_instance_variable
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
          has_instance_variable_parameter ||= is_instance_variable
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
          type_contains_composition = false
          type_contains_generic = false
          if colon
            skip_admitted_header_gap!(colon.span.end_byte, "multiline method signatures are outside the SourceSpan slice", allow_multiline_typed_header)
            type_token = @session.current_token
            type = if type_token && type_token.kind.keyword? && type_token.value == "self"
                     @session.unsupported(type_token.span, "Self parameter requires a direct receiver-free nominal MethodDef") unless allow_self_parameter && !is_instance_variable
                     @session.consume_item
                     self_type = @session.append(SyntaxNodeKind::SelfType, type_token.span, value: "self")
                     if separator = @session.current_token
                       @session.unsupported(separator.span, "Self cannot be composed in this type slot") if separator.kind.pipe?
                     end
                     self_type
                   else
                     type_position = is_instance_variable ? instance_variable_parameter_type_position : parameter_type_position
                     parsed_type = @expressions.parse_type_with_details("method parameter", type_position)
                     type_contains_composition = parsed_type.contains_composition
                     type_contains_generic = parsed_type.contains_generic
                     parsed_type.ref
                   end
            restriction = type
          else
            @session.unsupported(token.span, "keyword-only method parameters require a type restriction") if has_keyword_separator
            @session.unsupported(token.span, "receiver-qualified methods require typed parameters") if receiver_parameters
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

          previous_default = positional_default_seen
          default_ref : NodeRef? = nil
          if equals = @session.current_token
            if equals.kind.assign?
              @session.unsupported(equals.span, "receiver-qualified methods do not admit parameter defaults") if receiver_parameters
              @session.unsupported(equals.span, "type composition with a parameter default is outside the parser slice") if type_contains_composition
              @session.unsupported(equals.span, "Generic instance-variable parameter defaults are outside the parser slice") if is_instance_variable && type_contains_generic
              @session.consume_item
              expression = @session.with_empty_typed_hash_preflight do
                @session.skip_horizontal_and_comments
                if item = @session.expression_start_item(StatementContext::MethodBody)
                  @session.unsupported(item.span, "multiline method parameter defaults are outside the SourceSpan slice") if item.is_a?(ParseTrivia) && item.kind.newline?
                  if rhs_start = item.as?(ParseToken)
                    @session.reject(rhs_start.span, ParseIssueCode::ExpectedExpression, "expected one expression after method parameter default '='") if rhs_start.kind.assign?
                  end
                else
                  @session.reject(@session.eof_span, ParseIssueCode::ExpectedExpression, "expected one expression after method parameter default '='")
                end
                @session.with_receiver_shorthand_suppressed do
                  @expressions.parse(StatementContext::MethodBody)
                end
              end
              expression_span = @session.span_for(expression)
              layout = SyntaxSourceLayout.new(@session.revision)
              default_span = @session.source_span(equals.span.start_byte, expression_span.end_byte)
              unless layout.valid_parameter_default_layout?(default_span, expression_span)
                @session.unsupported(default_span, "multiline or unsupported method parameter default layout")
              end
              default_ref = @session.append(SyntaxNodeKind::ParameterDefault, default_span, children: [expression])
              has_default = true
              positional_default_seen = true unless has_keyword_separator
              @session.skip_horizontal_and_comments
            end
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
            if item.is_a?(ParseTrivia) && item.kind.newline? &&
               (has_untyped_parameter || ((has_default || has_instance_variable_parameter) && (!allow_multiline_typed_header || receiver_parameters)))
              @session.unsupported(item.span, "multiline method signatures are outside the SourceSpan slice")
            end
            if item.is_a?(ParseTrivia) && item.kind.newline? && !restriction.nil? &&
               next_significant_after_trivia?.try(&.kind.right_paren?)
              skip_admitted_header_gap!(
                parameter_end,
                "multiline method parameter header is outside the SourceSpan slice",
                allow_multiline_typed_header
              )
            end
          end

          following = @session.current_token
          unless following
            item = @session.current_item
            @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected ',' or ')' after method parameter")
          end
          if following.kind.comma?
            @session.consume_item
            skip_admitted_header_gap!(following.span.end_byte, "multiline method signatures are outside the SourceSpan slice", allow_multiline_typed_header)
            @session.bind(parameter_name)
            if closing = @session.current_token
              if closing.kind.right_paren?
                @session.consume_item
                return {closing, parameters, has_default, has_untyped_parameter, has_instance_variable_parameter}
              end
            end
          elsif following.kind.right_paren?
            @session.consume_item
            @session.bind(parameter_name)
            return {following, parameters, has_default, has_untyped_parameter, has_instance_variable_parameter}
          elsif default_ref
            @session.unsupported(following.span, "method parameter default expression form is outside the SourceSpan slice")
          else
            @session.reject(following.span, ParseIssueCode::UnexpectedToken, "expected ',' or ')' after method parameter")
          end
        end
      end
    end

    private def skip_admitted_header_gap!(start_byte : Int64, message : String, allow_line_feed : Bool) : ParseToken?
      @session.skip_horizontal_and_comments
      offset = 0
      token : ParseToken? = nil
      while item = @session.raw_item_at(offset)
        case item
        when ParseTrivia
          offset += 1
        when ParseToken
          token = item
          break
        else
          @session.advance_raw(offset + 1)
        end
      end
      return nil unless token
      unless method_header_gap_valid?(start_byte, token.span.start_byte, allow_line_feed)
        @session.unsupported(@session.source_span(start_byte, token.span.start_byte), message)
      end
      @session.advance_raw(offset) if offset > 0
      token
    end

    private def method_header_gap_valid?(start_byte : Int64, end_byte : Int64, allow_line_feed : Bool) : Bool
      return false if start_byte < 0 || start_byte > end_byte || end_byte > @session.revision.byte_size
      cursor = start_byte
      while cursor < end_byte
        byte = @session.revision.byte_at(cursor)
        return false unless byte.in?(0x20_u8, 0x09_u8) || (allow_line_feed && byte == 0x0a_u8)
        cursor += 1
      end
      true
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
        item = if separated
                 @session.expression_start_item(StatementContext::MethodBody)
               else
                 @session.current_item
               end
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

    private def parse_method_body(statements : StatementContinuation, slot : StatementSlot) : Array(NodeRef)
      StatementBodyParser.new(@session).parse_until_end(statements, "method", slot)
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
