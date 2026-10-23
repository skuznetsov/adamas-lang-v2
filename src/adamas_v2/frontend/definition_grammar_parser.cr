module AdamasV2
  # Neutral pieces shared by the root-function and nominal-method adapters.
  # They carry tokens and already parsed type/default expressions, but never
  # publish a parallel definition AST.
  private struct DefinitionPrefixParts
    getter keyword : ParseToken
    getter receiver : ParseToken?
    getter name : ParseToken

    def initialize(@keyword : ParseToken, @receiver : ParseToken?, @name : ParseToken)
    end
  end

  private struct DefinitionParameterParts
    getter name_token : ParseToken?
    getter name : String?
    getter external_name_token : ParseToken?
    getter restriction : NodeRef?
    getter type_colon : ParseToken?
    getter default_value : NodeRef?
    getter special_node : NodeRef?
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
      @default_value : NodeRef? = nil,
      @special_node : NodeRef? = nil,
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

  # Owns the syntax productions common to definitions in every host. Host
  # adapters retain only parameter extensions, type-slot policy, binding scope,
  # body parsing, and AST projection.
  private class DefinitionGrammarParser
    @session : ParseSession

    def initialize(@session : ParseSession)
    end

    def parse_prefix(keyword : ParseToken, name_description : String) : DefinitionPrefixParts
      @session.consume_item
      receiver : ParseToken? = nil
      name = @session.current_token
      unless name
        item = @session.current_item
        @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected a #{name_description} after 'def'")
      end

      if name.kind.keyword? && name.value == "self" && @session.peek_after_ignored(1).as?(ParseToken).try(&.kind.dot?) == true
        receiver = name
        @session.consume_item
        dot = @session.current_token
        unless dot && dot.kind.dot?
          item = @session.current_item
          @session.unsupported(item ? item.span : @session.eof_span, "self receiver requires '.' before the #{name_description}")
        end
        @session.consume_item
        name = @session.current_token
        unless name
          item = @session.current_item
          @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected a #{name_description} after 'self.'")
        end
      end

      if name.kind.plus_assign? || name.kind.minus_assign? || name.kind.star_assign?
        @session.reject(name.span, ParseIssueCode::InvalidAssignmentTarget, "compound assignment operator cannot be a method name")
      end

      DefinitionPrefixParts.new(keyword, receiver, name)
    end

    def consume_optional_opening_paren : ParseToken?
      token = @session.with_scan_decision(LexScanDecision::TypeColon) do
        @session.current_token
      end
      return nil unless token && token.kind.left_paren?

      @session.consume_item.as(ParseToken)
    end

    def consume_type_colon? : ParseToken?
      @session.with_scan_decision(LexScanDecision::TypeColon) do
        token = @session.current_token
        if token && token.kind.colon?
          @session.consume_item.as(ParseToken)
        else
          nil
        end
      end
    end

    # This is the shared ordinary parameter production: identifier, optional
    # TypeColon, and the existing type parser supplied by the host. The callback
    # handles only a type-slot capability such as nominal SelfType; it never
    # re-parses the identifier or colon.
    def parse_identifier_parameter(
      names : Set(String),
      duplicate_message_prefix : String,
      after_name_gap : Proc(Nil),
      external_names : Set(String)? = nil,
      &parse_type : ParseToken -> NodeRef
    ) : DefinitionParameterParts
      token = @session.current_token
      unless token
        item = @session.current_item
        @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected a definition parameter")
      end
      unless ContextualNameGrammar.parameter_name?(token.kind, token.value)
        @session.unsupported(token.span, "definition parameter form is outside the identifier production")
      end
      following = @session.peek_after_ignored(1).as?(ParseToken)
      if token.kind.identifier? && following && parameter_token?(following) &&
         horizontal_gap?(token.span.end_byte, following.span.start_byte)
        @session.consume_item
        @session.skip_horizontal_and_comments
        internal = @session.current_token
        unless internal && internal.same_occurrence?(following)
          @session.reject(token.span, ParseIssueCode::UnexpectedToken, "external parameter name requires one internal parameter name")
        end
        internal_name = internal.kind.instance_variable? ? internal.value.byte_slice(1, internal.value.bytesize - 1) : internal.value
        parse_named_parameter(
          internal,
          internal_name,
          names,
          duplicate_message_prefix,
          after_name_gap,
          instance_variable: internal.kind.instance_variable?,
          external_name_token: token,
          external_names: external_names
        ) do |colon|
          yield colon
        end
      else
        parse_named_parameter(
          token,
          token.value,
          names,
          duplicate_message_prefix,
          after_name_gap,
          external_names: external_names
        ) do |colon|
          yield colon
        end
      end
    end

    # Shared name/optional-type portion used by nominal extensions such as
    # instance-variable formals. The caller supplies only name normalization
    # and the host's type-slot policy.
    def parse_named_parameter(
      token : ParseToken,
      name : String,
      names : Set(String),
      duplicate_message_prefix : String,
      after_name_gap : Proc(Nil),
      instance_variable : Bool = false,
      external_name_token : ParseToken? = nil,
      external_names : Set(String)? = nil,
      &parse_type : ParseToken -> NodeRef
    ) : DefinitionParameterParts
      register_parameter_name!(token, name, names, duplicate_message_prefix)
      external_name = external_name_token.try(&.value) || name
      if external_name_token && external_name == name
        @session.reject(external_name_token.span, ParseIssueCode::UnexpectedToken, "external and internal parameter names must differ")
      end
      if external_names
        effective_token = external_name_token || token
        register_parameter_name!(effective_token, external_name, external_names.not_nil!, "duplicate external method parameter name ")
      end
      @session.consume_item
      after_name_gap.call
      colon = consume_type_colon?
      if external_name_token && colon && !horizontal_gap?(token.span.end_byte, colon.span.start_byte)
        @session.reject(colon.span, ParseIssueCode::UnexpectedToken, "typed external parameters require space before the type colon")
      end
      restriction = colon.try { |item| yield item }
      if external_name_token && (following = @session.current_token) && parameter_token?(following)
        @session.reject(following.span, ParseIssueCode::UnexpectedToken, "external parameter name must be followed by its type, default, or delimiter")
      end
      DefinitionParameterParts.new(
        name_token: token,
        name: name,
        external_name_token: external_name_token,
        restriction: restriction,
        type_colon: colon,
        instance_variable: instance_variable
      )
    end

    def register_parameter_name!(token : ParseToken, name : String, names : Set(String), duplicate_message_prefix : String) : Nil
      if names.includes?(name)
        @session.reject(token.span, ParseIssueCode::UnexpectedToken, "#{duplicate_message_prefix}#{name}")
      end
      names << name
    end

    private def parameter_token?(token : ParseToken) : Bool
      token.kind.instance_variable? || ContextualNameGrammar.parameter_name?(token.kind, token.value)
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

    def parse_parenthesized_parameters(
      opening : ParseToken,
      gap : Proc(Int64, ParseToken?),
      before_delimiter : Proc(DefinitionParameterParts, ParseToken?),
      after_parameter : Proc(DefinitionParameterParts, Nil),
      &parse_parameter : -> DefinitionParameterParts
    ) : Tuple(ParseToken, Array(DefinitionParameterParts))
      parameters = [] of DefinitionParameterParts
      token = gap.call(opening.span.end_byte)
      if token && token.kind.right_paren?
        closing = @session.consume_item.as(ParseToken)
        return {closing, parameters}
      end

      loop do
        unless token
          item = @session.current_item
          @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected a definition parameter or ')'")
        end
        if token.kind.comma?
          @session.reject(token.span, ParseIssueCode::UnexpectedToken, "expected a definition parameter after ','")
        end

        parameter = yield
        parameters << parameter

        separator = parameter.consumed_separator
        unless separator
          following = before_delimiter.call(parameter)
          unless following && following.kind.in?(LexTokenKind::Comma, LexTokenKind::RightParen)
            item = @session.current_item
            @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected ',' or ')' after definition parameter")
          end
          separator = following
          @session.consume_item
        end
        after_parameter.call(parameter)

        if separator.kind.right_paren?
          return {separator, parameters}
        end

        token = gap.call(separator.span.end_byte)
        if token && token.kind.right_paren?
          @session.reject(token.span, ParseIssueCode::UnexpectedToken, "keyword-only separator must be followed by a named parameter") if parameter.requires_following_parameter
          closing = @session.consume_item.as(ParseToken)
          return {closing, parameters}
        end

        if parameter.final_parameter
          @session.reject(token ? token.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "method block parameter must be final")
        end
      end
    end

    def consume_body_separator!(construct : String, expression_context : StatementContext? = nil, required : Bool = true) : Nil
      separated = false
      loop do
        item = if separated && expression_context
                 @session.expression_start_item(expression_context.not_nil!)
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
      @session.unsupported(@session.current_item.try(&.span) || @session.eof_span, "#{construct} header requires a statement separator") if required && !separated
    end

    def consume_end!(construct : String) : ParseToken
      token = @session.current_token
      if token && token.kind.keyword? && token.value == "end"
        @session.consume_item.as(ParseToken)
      elsif token
        @session.reject(token.span, ParseIssueCode::UnexpectedToken, "expected 'end' to close #{construct}")
      else
        @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected 'end' to close #{construct}")
      end
    end
  end
end
