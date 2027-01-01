module AdamasV2
  private enum DefinitionParameterPolicy
    Method
    Macro
  end

  # Neutral result of one formal production. The adapters project these parsed
  # facts to FunctionSignature or MethodSignature only after the whole header
  # has been consumed.
  private struct DefinitionParameterParts
    getter name_token : ParseToken?
    getter name : String?
    getter external_name_token : ParseToken?
    getter restriction : NodeRef?
    getter type_colon : ParseToken?
    getter type_binder : ParseToken?
    getter default_value : NodeRef?
    getter default_equals_token : ParseToken?
    getter special_node : NodeRef?
    getter splat_token : ParseToken?
    getter instance_variable : Bool
    getter has_default : Bool
    getter consumed_separator : ParseToken?
    getter requires_following_parameter : Bool
    getter final_parameter : Bool

    def initialize(
      @name_token : ParseToken? = nil,
      @name : String? = nil,
      @external_name_token : ParseToken? = nil,
      @restriction : NodeRef? = nil,
      @type_colon : ParseToken? = nil,
      @type_binder : ParseToken? = nil,
      @default_value : NodeRef? = nil,
      @default_equals_token : ParseToken? = nil,
      @special_node : NodeRef? = nil,
      @splat_token : ParseToken? = nil,
      @instance_variable : Bool = false,
      @has_default : Bool = false,
      @consumed_separator : ParseToken? = nil,
      @requires_following_parameter : Bool = false,
      @final_parameter : Bool = false,
    )
    end

    def untyped? : Bool
      @restriction.nil?
    end
  end

  # Owns the complete parenthesized formal-list grammar shared by every def
  # host. It returns ordered parse facts, never a host-specific definition AST.
  private class DefinitionParameterParser
    @session : ParseSession
    @expressions : ExpressionParser
    @policy : DefinitionParameterPolicy
    @default_expression_context : ExpressionParseContext?
    @names : Set(String)
    @external_names : Set(String)
    @has_keyword_separator : Bool
    @has_splat_parameter : Bool
    @has_block_parameter : Bool
    @has_default : Bool
    @has_untyped_parameter : Bool
    @has_instance_variable_parameter : Bool
    @positional_default_seen : Bool

    def initialize(
      @session : ParseSession,
      @expressions : ExpressionParser,
      @policy : DefinitionParameterPolicy = DefinitionParameterPolicy::Method,
      @default_expression_context : ExpressionParseContext? = nil,
      *,
      @adamas_binders : Bool = false,
      @root_c_export : Bool = false,
    )
      @names = Set(String).new
      @external_names = Set(String).new
      @has_keyword_separator = false
      @has_splat_parameter = false
      @has_block_parameter = false
      @has_default = false
      @has_untyped_parameter = false
      @has_instance_variable_parameter = false
      @positional_default_seen = false
    end

    def parse!(opening : ParseToken) : Tuple(ParseToken, Array(DefinitionParameterParts))
      @session.with_nesting(opening.span, "definition signature") do
        parameters = [] of DefinitionParameterParts
        token = next_signature_token
        if token && token.kind.right_paren?
          unless horizontal_gap_only?(opening.span.end_byte, token.span.start_byte)
            @session.unsupported(@session.source_span(opening.span.end_byte, token.span.start_byte), "empty definition signatures allow only horizontal space")
          end
          return {@session.consume_item.as(ParseToken), parameters}
        elsif token
          unless signature_list_gap_supported?(opening.span.end_byte, token.span.start_byte)
            @session.unsupported(@session.source_span(opening.span.end_byte, token.span.start_byte), "definition parameter layout is outside the measured signature slice")
          end
        end

        after_separator = false
        loop do
          unless token
            item = @session.current_item
            @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected a definition parameter or ')'")
          end
          if token.kind.comma?
            @session.reject(token.span, ParseIssueCode::UnexpectedToken, "expected a definition parameter after ','")
          end
          if @has_keyword_separator && !parameter_token?(token) && !(token.kind.bitwise_and? && !@policy.macro? && !after_separator)
            @session.unsupported(token.span, "keyword-only separator must be followed by a named parameter")
          end

          parameter = parse_parameter(token)
          after_separator = parameter.requires_following_parameter
          parameters << parameter
          bind_parameter_after_default(parameter)

          if separator = parameter.consumed_separator
            if separator.kind.right_paren?
              return {separator, parameters}
            end
            token = next_signature_token
            if token && !signature_list_gap_supported?(separator.span.end_byte, token.span.start_byte)
              @session.unsupported(@session.source_span(separator.span.end_byte, token.span.start_byte), "definition parameter layout is outside the measured signature slice")
            end
            if token && token.kind.right_paren?
              @session.reject(token.span, ParseIssueCode::UnexpectedToken, "keyword-only separator must be followed by a named parameter") if parameter.requires_following_parameter
              @session.reject(token.span, ParseIssueCode::UnexpectedToken, "method block parameter must be final") if parameter.final_parameter
              return {@session.consume_item.as(ParseToken), parameters}
            end
          else
            token = next_signature_token
            unless token && token.kind.in?(LexTokenKind::Comma, LexTokenKind::RightParen)
              @session.refuse_metaclass_type!(token)
              item = @session.current_item
              @session.refuse_further_argument!(item)
              @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected ',' or ')' after definition parameter")
            end
            if token.kind.comma? && !horizontal_gap_only?(parameter_end_byte(parameter), token.span.start_byte)
              following = @session.peek_after_ignored(1).as?(ParseToken)
              if following && following.kind.right_paren? && line_terminator_in?(parameter_end_byte(parameter), token.span.start_byte)
                @session.reject(token.span, ParseIssueCode::UnexpectedToken, "newline before a final definition-parameter comma")
              end
              @session.unsupported(token.span, "newline or comment before a definition-parameter comma is outside the SourceSpan slice")
            elsif !token.kind.comma? && !signature_list_gap_supported?(parameter_end_byte(parameter), token.span.start_byte)
              @session.unsupported(@session.source_span(parameter_end_byte(parameter), token.span.start_byte), "definition parameter layout is outside the measured signature slice")
            end
            comma = token
            @session.consume_item
            return {token, parameters} if token.kind.right_paren?
            token = next_signature_token
            if token && !signature_list_gap_supported?(comma.span.end_byte, token.span.start_byte)
              @session.unsupported(@session.source_span(comma.span.end_byte, token.span.start_byte), "definition parameter layout is outside the measured signature slice")
            end
            if token && token.kind.right_paren?
              @session.reject(token.span, ParseIssueCode::UnexpectedToken, "keyword-only separator must be followed by a named parameter") if parameter.requires_following_parameter
              @session.reject(token.span, ParseIssueCode::UnexpectedToken, "method block parameter must be final") if parameter.final_parameter
              return {@session.consume_item.as(ParseToken), parameters}
            end
          end

          if parameter.final_parameter
            @session.reject(token ? token.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "method block parameter must be final")
          end
        end
      end
    end

    def has_default? : Bool
      @has_default
    end

    def has_untyped_parameter? : Bool
      @has_untyped_parameter
    end

    def has_instance_variable_parameter? : Bool
      @has_instance_variable_parameter
    end

    private def parse_parameter(token : ParseToken, splat_token : ParseToken? = nil) : DefinitionParameterParts
      if token.kind.bitwise_and?
        @session.unsupported(token.span, "macro block parameters are outside the macro signature slice") if @policy.macro?
        return parse_block_parameter(token)
      end
      if token.kind.star?
        if @policy.macro? && (following = @session.peek_after_ignored(1).as?(ParseToken)) && parameter_token?(following) &&
           horizontal_gap_only?(token.span.end_byte, following.span.start_byte)
          @session.unsupported(token.span, "macro signature has more than one splat formal") if @has_keyword_separator
          @session.consume_item
          @session.skip_horizontal_and_comments
          current = @session.current_token || @session.reject(
            token.span,
            ParseIssueCode::UnexpectedToken,
            "expected a macro splat parameter name"
          )
          unless current.same_occurrence?(following)
            @session.reject(token.span, ParseIssueCode::UnexpectedToken, "macro splat parameter lookahead changed")
          end
          @has_keyword_separator = true
          @positional_default_seen = false
          return parse_parameter(current, token)
        end
        if !@policy.macro? && (following = @session.peek_after_ignored(1).as?(ParseToken)) && parameter_token?(following) &&
           horizontal_gap_only?(token.span.end_byte, following.span.start_byte)
          @session.reject(token.span, ParseIssueCode::UnexpectedToken, "method signature has more than one splat parameter") if @has_splat_parameter
          @session.consume_item
          @session.skip_horizontal_and_comments
          current = @session.current_token || @session.reject(
            token.span,
            ParseIssueCode::UnexpectedToken,
            "expected a named splat parameter"
          )
          unless current.same_occurrence?(following)
            @session.reject(token.span, ParseIssueCode::UnexpectedToken, "named splat parameter lookahead changed")
          end
          @has_splat_parameter = true
          @positional_default_seen = false
          return parse_parameter(current, token)
        end
        return parse_keyword_separator(token)
      end

      ivar = token.kind.instance_variable?
      @session.unsupported(token.span, "macro parameters cannot bind instance variables") if @policy.macro? && ivar
      unless ivar || ContextualNameGrammar.parameter_name?(token.kind, token.value)
        @session.unsupported(token.span, "definition parameter form is outside the identifier production")
      end
      @has_instance_variable_parameter ||= ivar
      external_name_token : ParseToken? = nil
      internal = token
      following = @session.peek_after_ignored(1).as?(ParseToken)
      if @policy.macro? && token.kind.identifier? && following && parameter_token?(following) &&
         horizontal_gap?(token.span.end_byte, following.span.start_byte)
        @session.unsupported(token.span, "external macro parameter names are outside the macro signature slice")
      end
      if token.kind.identifier? && following && parameter_token?(following) && horizontal_gap?(token.span.end_byte, following.span.start_byte)
        @session.consume_item
        skip_signature_trivia
        internal = @session.current_token || begin
          @session.reject(token.span, ParseIssueCode::UnexpectedToken, "external parameter name requires one internal parameter name")
        end
        unless internal.same_occurrence?(following)
          @session.reject(token.span, ParseIssueCode::UnexpectedToken, "external parameter name requires one internal parameter name")
        end
        external_name_token = token
      end
      if splat_token && external_name_token
        @session.reject(external_name_token.span, ParseIssueCode::UnexpectedToken, "splat parameters cannot use an external name")
      end

      ivar = internal.kind.instance_variable?
      name = ivar ? internal.value.byte_slice(1, internal.value.bytesize - 1) : internal.value
      register_name!(internal, name)
      external_name = external_name_token.try(&.value) || name
      if external_name_token && external_name == name
        @session.reject(external_name_token.span, ParseIssueCode::UnexpectedToken, "external and internal parameter names must differ")
      end
      external_token = external_name_token || internal
      if @external_names.includes?(external_name)
        @session.reject(external_token.span, ParseIssueCode::UnexpectedToken, "duplicate external method parameter name #{external_name}")
      end
      @external_names << external_name

      @session.consume_item
      parameter_name_end = internal.span.end_byte
      skip_signature_trivia
      colon = @session.with_scan_decision(LexScanDecision::TypeColon) do
        current = @session.current_token
        current && current.kind.colon? ? @session.consume_item.as(ParseToken) : nil
      end
      if colon && @policy.macro?
        @session.reject(colon.span, ParseIssueCode::UnexpectedToken, "macro parameters cannot have type restrictions")
      end
      if colon && line_terminator_in?(parameter_name_end, colon.span.start_byte)
        if (parameter_name_end...colon.span.start_byte).any? { |byte| @session.revision.byte_at(byte) == '\\'.ord }
          @session.unsupported(colon.span, "line continuations inside a parameter are outside the parser slice")
        end
        @session.reject(colon.span, ParseIssueCode::UnexpectedToken, "unexpected token: ':'")
      end
      if colon.nil? && !horizontal_gap_only?(parameter_name_end, next_token_start_byte(parameter_name_end)) &&
         (@policy.macro? || !signature_list_gap_supported?(parameter_name_end, next_token_start_byte(parameter_name_end)))
        @session.unsupported(internal.span, "multiline or commented untyped method signatures are outside the SourceSpan slice")
      end
      if colon && @session.language_profile.crystal?
        if colon.span.start_byte == parameter_name_end
          @session.reject(colon.span, ParseIssueCode::UnexpectedToken, "a space is mandatory between a parameter name and ':'")
        end
        @session.reject_compact_crystal_type_symbol!(colon, "a parameter type")
      end
      if external_name_token && colon && !horizontal_gap?(internal.span.end_byte, colon.span.start_byte)
        @session.reject(colon.span, ParseIssueCode::UnexpectedToken, "typed external parameters require space before the type colon")
      end
      restriction, type_binder = colon ? parse_parameter_type(colon) : {nil, nil}
      if colon && restriction
        type_start = type_binder.try(&.span.start_byte) || @session.span_for(restriction).start_byte
        unless signature_list_gap_supported?(colon.span.end_byte, type_start)
          @session.unsupported(@session.source_span(colon.span.end_byte, type_start), "type annotations allow only horizontal space or LF after ':'")
        end
      end
      if external_name_token && (following = @session.current_token) && parameter_token?(following)
        @session.reject(following.span, ParseIssueCode::UnexpectedToken, "external parameter name must be followed by its type, default, or delimiter")
      end
      if external_name_token && restriction.nil?
        @session.unsupported(external_name_token.span, "untyped external parameter aliases are outside the measured slice")
      end
      if restriction.nil?
        following = @session.current_token
        unless following && following.kind.in?(LexTokenKind::Assign, LexTokenKind::Comma, LexTokenKind::RightParen)
          item = @session.current_item
          @session.unsupported(item ? item.span : @session.eof_span, "untyped method parameter header form is outside the SourceSpan slice")
        end
        @has_untyped_parameter = true
      end

      previous_default = @positional_default_seen
      if splat_token && (default_equals = @session.current_token) && default_equals.kind.assign?
        @session.reject(default_equals.span, ParseIssueCode::UnexpectedToken, "splat parameter can't have a default value")
      end
      default_ref, default_equals = parse_default_value(internal, restriction, ivar)
      if previous_default && default_ref.nil? && splat_token.nil?
        @session.reject(internal.span, ParseIssueCode::UnexpectedToken, "method parameter following a default must also have a default")
      end
      @positional_default_seen = true if default_ref && !@has_keyword_separator && !@has_splat_parameter
      @has_default ||= !default_ref.nil?

      DefinitionParameterParts.new(
        name_token: internal,
        name: name,
        external_name_token: external_name_token,
        restriction: restriction,
        type_colon: colon,
        type_binder: type_binder,
        default_value: default_ref,
        default_equals_token: default_equals,
        splat_token: splat_token,
        instance_variable: ivar,
        has_default: !default_ref.nil?
      )
    end

    private def parse_block_parameter(ampersand : ParseToken) : DefinitionParameterParts
      @session.reject(ampersand.span, ParseIssueCode::UnexpectedToken, "method signature has more than one block parameter") if @has_block_parameter
      formal, name, restriction = MethodBlockParameterParser.new(@session, @expressions).parse!(ampersand)
      if name && @names.includes?(name)
        @session.reject(@session.span_for(formal), ParseIssueCode::UnexpectedToken, "duplicate method parameter #{name}")
      end
      if name
        @names << name
        @external_names << name
      end
      @has_block_parameter = true
      @session.skip_horizontal_and_comments
      if following = @session.current_token
        @session.unsupported(following.span, "method block parameter defaults are outside the measured slice") if following.kind.assign?
      end
      DefinitionParameterParts.new(name: name, restriction: restriction, special_node: formal, final_parameter: true)
    end

    private def parse_keyword_separator(star : ParseToken) : DefinitionParameterParts
      following = @session.peek_after_ignored(1).as?(ParseToken)
      if following && following.kind.star? && star.span.end_byte == following.span.start_byte
        @session.unsupported(star.span, "double-splat definition parameters are outside the candidate AST projection")
      end
      @session.unsupported(star.span, "method signature has more than one keyword-only separator") if @has_keyword_separator
      if @policy.macro?
        following = @session.peek_after_ignored(1).as?(ParseToken)
        unless following && following.kind.comma? &&
               SyntaxSourceLayout.new(@session.revision).skip_horizontal_only(star.span.end_byte, following.span.start_byte) == following.span.start_byte
          @session.unsupported(star.span, "macro keyword-only separator must be followed by ','")
        end
        @session.consume_item
        comma = @session.current_token || @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected ',' after macro keyword-only separator")
        unless comma.same_occurrence?(following)
          @session.reject(star.span, ParseIssueCode::UnexpectedToken, "expected ',' after macro keyword-only separator")
        end
        @session.consume_item
        @has_keyword_separator = true
        @positional_default_seen = false
        return DefinitionParameterParts.new(
          consumed_separator: comma,
          requires_following_parameter: true
        )
      end

      @session.reject(star.span, ParseIssueCode::UnexpectedToken, "method signature has more than one splat parameter") if @has_splat_parameter
      separator, comma = BareMethodKeywordSeparatorParser.new(@session).parse!(star)
      @has_splat_parameter = true
      @has_keyword_separator = true
      @positional_default_seen = false
      DefinitionParameterParts.new(
        special_node: separator,
        consumed_separator: comma,
        requires_following_parameter: true
      )
    end

    private def parse_parameter_type(colon : ParseToken) : Tuple(NodeRef, ParseToken?)
      skip_signature_trivia
      binder = nil
      if @adamas_binders && (token = @session.raw_item_at(0).as?(ParseToken)) && token.kind.keyword? && token.value == "type"
        binder = token
        unless horizontal_gap_only?(colon.span.end_byte, binder.span.start_byte)
          @session.reject(binder.span, ParseIssueCode::UnexpectedToken, "type binder must follow ':' on the same line")
        end
        @session.consume_item
        @session.skip_horizontal_space
        name = @session.current_token
        unless name && name.kind.constant? && horizontal_gap?(binder.span.end_byte, name.span.start_byte)
          @session.reject(name.try(&.span) || binder.span, ParseIssueCode::UnexpectedToken, "expected a constant identifier after 'type'")
        end
      end
      restriction = if @adamas_binders
                      @expressions.parse_adamas_definition_input
                    else
                      @expressions.parse_type(
                        "method parameter",
                        StatementContext::MethodBody,
                        root_c_export: @root_c_export
                      )
                    end
      {restriction, binder}
    end

    private def parse_default_value(
      internal : ParseToken,
      restriction : NodeRef?,
      ivar : Bool,
    ) : Tuple(NodeRef?, ParseToken?)
      default_gap_start = restriction.try { |ref| @session.span_for(ref).end_byte } || internal.span.end_byte
      skip_signature_trivia
      equals = @session.current_token
      return {nil, nil} unless equals && equals.kind.assign?

      unless horizontal_gap_only?(default_gap_start, equals.span.start_byte)
        if line_terminator_in?(default_gap_start, equals.span.start_byte)
          @session.reject(equals.span, ParseIssueCode::UnexpectedToken, "a method parameter default '=' must follow its name or type on the same line")
        end
        @session.unsupported(@session.source_span(default_gap_start, equals.span.start_byte), "method parameter default layout is outside the measured signature slice")
      end

      @session.consume_item
      expression = @session.with_empty_typed_hash_preflight do
        item = @session.expression_start_item(StatementContext::MethodBody)
        if item.is_a?(ParseTrivia) && item.kind.newline?
          @session.unsupported(item.span, "multiline method parameter defaults are outside the SourceSpan slice")
        end
        if item
          if rhs_start = item.as?(ParseToken)
            @session.reject(rhs_start.span, ParseIssueCode::ExpectedExpression, "expected one expression after method parameter default '='") if rhs_start.kind.assign?
          end
        else
          @session.reject(@session.eof_span, ParseIssueCode::ExpectedExpression, "expected one expression after method parameter default '='")
        end
        @expressions.parse(
          StatementContext::MethodBody,
          expression_parse_context: @default_expression_context
        )
      end
      expression_span = @session.span_for(expression)
      default_span = @session.source_span(equals.span.start_byte, expression_span.end_byte)
      unless SyntaxSourceLayout.new(@session.revision).valid_parameter_default_layout?(default_span, expression_span)
        @session.unsupported(default_span, "multiline or unsupported method parameter default layout")
      end
      return {expression, equals} if @policy.macro?

      unless SyntaxNodeCallableValidator.parameter_default_expression_kind?(@session.node_for(expression).kind)
        @session.unsupported(expression_span, "expression is outside the method parameter default slice")
      end
      default = @session.append(SyntaxNodeKind::ParameterDefault, default_span, children: [expression])
      {default, equals}
    end

    private def bind_parameter_after_default(parameter : DefinitionParameterParts) : Nil
      @session.bind(parameter.name.not_nil!) if parameter.name
    end

    private def register_name!(token : ParseToken, name : String) : Nil
      if @names.includes?(name)
        @session.reject(token.span, ParseIssueCode::UnexpectedToken, "duplicate method parameter #{name}")
      end
      @names << name
    end

    private def parameter_token?(token : ParseToken) : Bool
      token.kind.instance_variable? || ContextualNameGrammar.parameter_name?(token.kind, token.value)
    end

    private def parameter_end_byte(parameter : DefinitionParameterParts) : Int64
      if parameter.default_value
        default = @session.node_for(parameter.default_value.not_nil!)
        layout = SyntaxSourceLayout.new(@session.revision)
        layout.expression_consumed_end(default) { |ref| @session.node_for(ref) } || default.span.end_byte
      elsif parameter.restriction
        @session.span_for(parameter.restriction.not_nil!).end_byte
      elsif parameter.special_node
        @session.span_for(parameter.special_node.not_nil!).end_byte
      else
        parameter.name_token.not_nil!.span.end_byte
      end
    end

    private def horizontal_gap?(start_byte : Int64, end_byte : Int64) : Bool
      return false if start_byte >= end_byte || end_byte > @session.revision.byte_size
      cursor = start_byte
      while cursor < end_byte
        return false unless @session.revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      true
    end

    private def horizontal_gap_only?(start_byte : Int64, end_byte : Int64) : Bool
      return false if start_byte > end_byte || end_byte > @session.revision.byte_size
      cursor = start_byte
      while cursor < end_byte
        return false unless @session.revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      true
    end

    private def signature_list_gap_supported?(start_byte : Int64, end_byte : Int64) : Bool
      return false if start_byte < 0 || start_byte > end_byte || end_byte > @session.revision.byte_size
      cursor = start_byte
      while cursor < end_byte
        byte = @session.revision.byte_at(cursor)
        return false unless byte.in?(0x20_u8, 0x09_u8, 0x0a_u8)
        cursor += 1
      end
      true
    end

    private def line_terminator_in?(start_byte : Int64, end_byte : Int64) : Bool
      return false if start_byte < 0 || start_byte > end_byte || end_byte > @session.revision.byte_size
      cursor = start_byte
      while cursor < end_byte
        return true if @session.revision.byte_at(cursor).in?(0x0a_u8, 0x0d_u8)
        cursor += 1
      end
      false
    end

    private def next_token_start_byte(fallback : Int64) : Int64
      @session.current_token.try(&.span.start_byte) || fallback
    end

    private def skip_signature_trivia : Nil
      offset = 0
      while item = @session.raw_item_at(offset)
        break unless item.is_a?(ParseTrivia)
        offset += 1
      end
      @session.advance_raw(offset) if offset > 0
    end

    private def next_signature_token : ParseToken?
      skip_signature_trivia
      # The lexer leaves ** as an unsupported suffix outside type syntax.
      # In a method formal list, point to the marker itself in either source profile.
      if @policy.method? &&
         (suffix = @session.raw_item_at(0).as?(ParseUnsupported)) && suffix.kind.syntax?
        start_byte = suffix.span.start_byte
        if start_byte + 2 <= suffix.span.end_byte &&
           @session.revision.byte_at(start_byte) == '*'.ord.to_u8 &&
           @session.revision.byte_at(start_byte + 1) == '*'.ord.to_u8
          marker = @session.source_span(start_byte, start_byte + 2)
          @session.unsupported(marker, "double-splat definition parameters are outside the parser slice")
        end
      end
      @session.current_token
    end
  end
end
