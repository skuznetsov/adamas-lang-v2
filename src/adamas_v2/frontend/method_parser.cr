module AdamasV2
  # Owns nominal method headers and the source-owned body/end boundary. The
  # caller supplies body statement dispatch for this invocation only.
  private class MethodParser
    @session : ParseSession
    @expressions : ExpressionParser
    @definitions : DefinitionGrammarParser

    def initialize(@session : ParseSession, @expressions : ExpressionParser)
      @definitions = DefinitionGrammarParser.new(@session)
    end

    # Projects the ordinary untyped root-definition profile into the existing
    # MethodDef tree and method-body context. The shared root grammar has
    # already parsed the ordered signature and supplies the parameter scope.
    def parse_root_untyped(
      keyword : ParseToken,
      name : ParseToken,
      signature : NodeRef,
      parameter_names : Set(String),
      statements : StatementContinuation,
    ) : NodeRef
      @session.with_bindings(parameter_names) do
        @session.with_empty_typed_hash_preflight do
          @definitions.consume_body_separator!("method", StatementContext::MethodBody)
          parse_method_definition(
            keyword,
            name,
            nil,
            signature,
            statements,
            StatementSlot::DirectMethodBody,
            false
          )
        end
      end
    end

    def parse_definition(
      keyword : ParseToken,
      statements : StatementContinuation,
      allow_self_receiver : Bool = false,
      allow_self_parameter : Bool = false,
      allow_multiline_typed_header : Bool = false,
      allow_direct_self_case : Bool = false,
    ) : NodeRef
      @session.with_definition_scope do
        @session.with_bindings(Set(String).new) do
          parse_definition_in_scope(
            keyword,
            statements,
            allow_self_receiver,
            allow_self_parameter,
            allow_multiline_typed_header,
            allow_direct_self_case
          )
        end
      end
    end

    private def parse_definition_in_scope(
      keyword : ParseToken,
      statements : StatementContinuation,
      allow_self_receiver : Bool,
      allow_self_parameter : Bool,
      allow_multiline_typed_header : Bool,
      allow_direct_self_case : Bool,
    ) : NodeRef
      prefix = @definitions.parse_prefix(keyword, "method name")
      receiver_ref : NodeRef? = nil
      name = prefix.name
      if receiver_token = prefix.receiver
        @session.unsupported(receiver_token.span, "receiver-qualified method is outside this nominal-member route") unless allow_self_receiver
        receiver_ref = @session.append(SyntaxNodeKind::MethodSelfReceiver, receiver_token.span, value: "self")
      end
      unless method_name_token?(name)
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
      opening = @definitions.consume_optional_opening_paren
      result_colon = @definitions.consume_type_colon? unless opening
      if opening
        if opening.kind.left_paren?
          has_parentheses = true
          signature_start = opening.span.start_byte
          closing, parameters, has_default, has_untyped_parameter, has_instance_variable_parameter = parse_parameters(
            opening,
            names,
            allow_self_parameter && receiver_ref.nil?,
            !receiver_ref.nil?,
            allow_multiline_typed_header
          )
          signature_end = closing.span.end_byte
          @session.skip_horizontal_and_comments
        end
      end

      signature_children = parameters.dup
      unless result_colon
        @session.skip_horizontal_and_comments
        result_colon = @definitions.consume_type_colon?
      end
      if colon = result_colon
        return_type = if self_type = @session.current_token
                        if self_type.kind.keyword? && self_type.value == "self"
                          @session.consume_item
                          @session.append(SyntaxNodeKind::SelfType, self_type.span, value: "self")
                        else
                          @expressions.parse_type("method result")
                        end
                      else
                        @expressions.parse_type("method result")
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
        @definitions.consume_body_separator!("method", StatementContext::MethodBody)

        self_case_candidate = if receiver_ref && allow_direct_self_case
                                signature_node = @session.node_for(signature)
                                DirectSelfNominalMethodSignaturePolicy.valid_for_case?(signature_node) do |ref|
                                  @session.node_for(ref)
                                end
                              else
                                false
                              end
        statement_slot = receiver_ref ? StatementSlot::Disabled : StatementSlot::DirectMethodBody
        parse_method_definition(keyword, name, receiver_ref, signature, statements, statement_slot, self_case_candidate)
      end
    end

    private def parse_method_definition(
      keyword : ParseToken,
      name : ParseToken,
      receiver : NodeRef?,
      signature : NodeRef,
      statements : StatementContinuation,
      statement_slot : StatementSlot,
      self_case_candidate : Bool,
    ) : NodeRef
      @session.with_loop_transfer_method_scope(
        direct_root: receiver.nil?,
        owner_static_candidate: loop_transfer_owner_static_candidate?(receiver, signature),
        self_case_candidate: self_case_candidate
      ) do
        body_sequence = parse_method_body(statements, statement_slot)
        clauses = ExceptionClauseParser.new(@session)
        implicit_handler = if clauses.clause_starts?(body_sequence)
                             clauses.parse_implicit(body_sequence, statements, StatementContext::MethodBody)
                           end
        body_statements = implicit_handler ? [implicit_handler.not_nil!] : body_sequence.statements
        super_statement = body_sequence.statements.find do |statement|
          node = @session.node_for(statement)
          node.kind.call? && node.name == "super" && node.call_form.try(&.parenthesized_direct?) == true
        end
        if super_call = super_statement
          unless implicit_handler.nil? && body_sequence.statements.size == 1 && body_sequence.statements.first == super_call
            @session.unsupported(@session.span_for(super_call), "parenthesized super must be the sole MethodBody statement")
          end
        end
        ending = @definitions.consume_end!("method definition")
        body_ref = if implicit_handler
                     implicit_handler
                   else
                     body_node(body_statements)
                   end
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
        external_names = Set(String).new

        gap = ->(start_byte : Int64) {
          skip_admitted_header_gap!(start_byte, "multiline method signatures are outside the SourceSpan slice", allow_multiline_typed_header)
        }
        before_delimiter = ->(parameter : DefinitionParameterParts) {
          parameter_end = definition_parameter_end(parameter)
          @session.skip_horizontal_and_comments
          if item = @session.current_item
            if item.is_a?(ParseTrivia) && item.kind.newline? &&
               (has_untyped_parameter || ((has_default || has_instance_variable_parameter) && (!allow_multiline_typed_header || receiver_parameters)))
              @session.unsupported(item.span, "multiline method signatures are outside the SourceSpan slice")
            end
            if item.is_a?(ParseTrivia) && item.kind.newline? && parameter.restriction &&
               next_significant_after_trivia?.try(&.kind.right_paren?)
              skip_admitted_header_gap!(
                parameter_end,
                "multiline method parameter header is outside the SourceSpan slice",
                allow_multiline_typed_header
              )
            end
          end
          @session.current_token
        }
        after_parameter = ->(parameter : DefinitionParameterParts) {
          @session.bind(parameter.name.not_nil!) if parameter.name
          nil
        }

        closing, _ = @definitions.parse_parenthesized_parameters(
          opening,
          gap,
          before_delimiter,
          after_parameter
        ) do
          token = @session.current_token
          unless token
            item = @session.current_item
            @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected a method parameter")
          end
          if token.kind.comma?
            @session.reject(token.span, ParseIssueCode::UnexpectedToken, "expected a method parameter after ','")
          end

          if has_keyword_separator && !ContextualNameGrammar.parameter_name?(token.kind, token.value) && !token.kind.instance_variable?
            @session.unsupported(token.span, "keyword-only separator must be followed by a named parameter")
          end

          if token.kind.bitwise_and?
            @session.unsupported(token.span, "receiver-qualified methods do not admit typed block parameters") if receiver_parameters
            @session.unsupported(token.span, "typed block parameters after a keyword-only separator are outside the measured slice") if has_keyword_separator
            @session.reject(token.span, ParseIssueCode::UnexpectedToken, "method signature has more than one block parameter") if has_block_parameter
            formal, block_name, restriction = MethodBlockParameterParser.new(@session).parse!(token)
            parameters << formal
            if block_name && names.includes?(block_name)
              @session.reject(@session.span_for(formal), ParseIssueCode::UnexpectedToken, "duplicate method parameter #{block_name}")
            end
            names << block_name if block_name
            has_block_parameter = true
            @session.skip_horizontal_and_comments
            if following = @session.current_token
              @session.unsupported(following.span, "method block parameter defaults are outside the measured slice") if following.kind.assign?
            end
            DefinitionParameterParts.new(name: block_name, restriction: restriction, special_node: formal, final_parameter: true)
          elsif token.kind.star?
            @session.unsupported(token.span, "receiver-qualified methods do not admit a keyword-only separator") if receiver_parameters
            @session.unsupported(token.span, "keyword-only separator requires typed parameters") if has_untyped_parameter
            @session.unsupported(token.span, "method signature has more than one keyword-only separator") if has_keyword_separator
            separator, comma = BareMethodKeywordSeparatorParser.new(@session).parse!(token)
            parameters << separator
            has_keyword_separator = true
            positional_default_seen = false
            DefinitionParameterParts.new(
              special_node: separator,
              consumed_separator: comma,
              requires_following_parameter: true
            )
          else
            is_instance_variable = token.kind.instance_variable?
            @session.unsupported(token.span, "receiver-qualified methods do not admit instance-variable parameters") if receiver_parameters && is_instance_variable
            unless is_instance_variable || ContextualNameGrammar.parameter_name?(token.kind, token.value)
              @session.unsupported(token.span, "method parameter form is outside the SourceSpan slice")
            end
            parameter_name = if is_instance_variable
                               token.value.byte_slice(1, token.value.bytesize - 1)
                             else
                               token.value
                             end
            has_instance_variable_parameter ||= is_instance_variable
            after_name_gap = -> { @session.skip_horizontal_and_comments; nil }
            parsed = if is_instance_variable
                       @definitions.parse_named_parameter(
                         token,
                         parameter_name,
                         names,
                         "duplicate method parameter ",
                         after_name_gap,
                         instance_variable: true,
                         external_names: external_names
                       ) do |colon|
                         parse_method_parameter_type(colon, allow_multiline_typed_header, allow_self_parameter, true)
                       end
                     else
                       @definitions.parse_identifier_parameter(
                         names,
                         "duplicate method parameter ",
                         after_name_gap,
                         external_names: external_names
                       ) do |colon|
                         parse_method_parameter_type(colon, allow_multiline_typed_header, allow_self_parameter, false)
                       end
                     end

            token = parsed.name_token.not_nil!
            parameter_name = parsed.name.not_nil!
            if external_name = parsed.external_name_token
              @session.unsupported(external_name.span, "receiver-qualified methods do not admit external parameter names") if receiver_parameters
            end
            restriction = parsed.restriction
            is_instance_variable = parsed.instance_variable
            has_instance_variable_parameter ||= is_instance_variable
            if external_name = parsed.external_name_token
              if restriction.nil?
                @session.unsupported(external_name.span, "untyped external method parameter names are outside the SourceSpan slice")
              end
            end
            if is_instance_variable && restriction && @session.node_for(restriction.not_nil!).kind.self_type?
              @session.unsupported(@session.span_for(restriction.not_nil!), "Self is not admitted for an instance-variable method parameter")
            end
            if restriction.nil?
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
                  @expressions.parse(StatementContext::MethodBody)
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
            external_metadata = parsed.external_name_token.try do |external_token|
              ExternalParameterNameMetadata.new(external_token.value, external_token.span)
            end
            parameter_start = external_metadata.try(&.span.start_byte) || token.span.start_byte
            parameter_span = @session.source_span(parameter_start, parameter_end)
            kind = is_instance_variable ? SyntaxNodeKind::InstanceVariableParameter : SyntaxNodeKind::MethodParameter
            parameter_children = [] of NodeRef
            parameter_children << restriction.not_nil! if restriction
            parameter_children << default_ref.not_nil! if default_ref
            parameter_ref = @session.append(
              kind,
              parameter_span,
              name: parameter_name,
              children: parameter_children,
              name_span: token.span,
              external_parameter_name: external_metadata
            )
            parameters << parameter_ref
            DefinitionParameterParts.new(
              name_token: token,
              name: parameter_name,
              restriction: restriction,
              type_colon: parsed.type_colon,
              default_value: default_ref,
              instance_variable: is_instance_variable,
              has_default: !default_ref.nil?
            )
          end
        end

        {closing, parameters, has_default, has_untyped_parameter, has_instance_variable_parameter}
      end
    end

    private def parse_method_parameter_type(
      colon : ParseToken,
      allow_multiline_typed_header : Bool,
      allow_self_parameter : Bool,
      instance_variable : Bool,
    ) : NodeRef
      skip_admitted_header_gap!(colon.span.end_byte, "multiline method signatures are outside the SourceSpan slice", allow_multiline_typed_header)
      type_token = @session.current_token
      if type_token && type_token.kind.keyword? && type_token.value == "self"
        @session.unsupported(type_token.span, "Self parameter requires a direct receiver-free nominal MethodDef") unless allow_self_parameter && !instance_variable
        @session.consume_item
        self_type = @session.append(SyntaxNodeKind::SelfType, type_token.span, value: "self")
        if separator = @session.current_token
          @session.unsupported(separator.span, "Self cannot be composed in this type slot") if separator.kind.pipe?
        end
        self_type
      else
        @expressions.parse_type("method parameter")
      end
    end

    private def definition_parameter_end(parameter : DefinitionParameterParts) : Int64
      if default_ref = parameter.default_value
        @session.span_for(default_ref).end_byte
      elsif restriction = parameter.restriction
        @session.span_for(restriction).end_byte
      elsif name_token = parameter.name_token
        name_token.span.end_byte
      elsif special = parameter.special_node
        @session.span_for(special).end_byte
      else
        @session.eof_span.start_byte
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

    private def method_name_token?(token : ParseToken) : Bool
      token.kind.identifier? || ContextualNameGrammar.definition_keyword_name?(token.kind, token.value) ||
        token.kind.in?(LexTokenKind::EqualEqual, LexTokenKind::NotEqual, LexTokenKind::Less,
          LexTokenKind::LessEqual, LexTokenKind::Greater, LexTokenKind::GreaterEqual)
    end

    private def parse_method_body(statements : StatementContinuation, slot : StatementSlot) : StatementSequence
      StatementBodyParser.new(@session).parse_until_exception_boundary(
        statements,
        "method",
        StatementContext::MethodBody,
        slot
      )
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
