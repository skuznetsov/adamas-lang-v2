module AdamasV2
  # Adapts the shared definition header to the established typed FunctionDef
  # contract or the ordinary untyped root MethodDef route. Header grammar and
  # closing-end ownership are shared with MethodParser.
  private class FunctionDefinitionParser
    @session : ParseSession
    @expressions : ExpressionParser
    @methods : MethodParser
    @method_statements : StatementContinuation
    @definitions : DefinitionGrammarParser
    @parse_body : Proc(NodeRef?)

    def initialize(
      @session : ParseSession,
      @expressions : ExpressionParser,
      @methods : MethodParser,
      @method_statements : StatementContinuation,
      @parse_body : Proc(NodeRef?),
    )
      @definitions = DefinitionGrammarParser.new(@session)
    end

    def parse(open : ParseToken, context : StatementContext) : NodeRef
      unless context.top_level?
        @session.unsupported(open.span, "nested function definition is outside the parser slice")
      end
      @session.with_definition_scope do
        parse_definition(open)
      end
    end

    private def parse_definition(open : ParseToken) : NodeRef
      prefix = @definitions.parse_prefix(open, "function name")
      if receiver = prefix.receiver
        @session.unsupported(receiver.span, "root receiver-qualified definitions are outside the parser slice")
      end
      name = prefix.name
      unless ContextualNameGrammar.function_name?(name.kind, name.value)
        @session.unsupported(name.span, "function name form is outside the parser slice")
      end
      @session.consume_item
      @session.skip_horizontal_and_comments

      opening = @definitions.consume_optional_opening_paren
      parameter_parts = [] of DefinitionParameterParts
      parameter_names = Set(String).new
      closing : ParseToken? = nil
      if opening
        @session.with_nesting(opening.not_nil!.span, "function signature") do
          gap = ->(_start_byte : Int64) {
            skip_signature_trivia
            @session.current_token
          }
          before_delimiter = ->(parameter : DefinitionParameterParts) {
            skip_signature_trivia
            if token = @session.current_token
              @session.unsupported(token.span, "root parameter defaults are outside the parser slice") if token.kind.assign?
              token
            else
              nil
            end
          }
          after_parameter = ->(_parameter : DefinitionParameterParts) { nil }
          close, parsed_parameters = @definitions.parse_parenthesized_parameters(
            opening.not_nil!,
            gap,
            before_delimiter,
            after_parameter
          ) do
            after_name_gap = -> { skip_signature_trivia; nil }
            parameter_part = @definitions.parse_identifier_parameter(
              parameter_names,
              "duplicate function parameter name ",
              after_name_gap,
              external_names: Set(String).new
            ) do |_colon|
              skip_signature_trivia
              @expressions.parse_type("parameter")
            end
            if external_name = parameter_part.external_name_token
              @session.unsupported(external_name.span, "external parameter names are outside the root definition profile")
            end
            if token = parameter_part.name_token
              if (token.value.ends_with?('?') || token.value.ends_with?('!')) &&
                 !ContextualNameGrammar.internal_parameter_keyword?(token.kind, token.value)
                @session.unsupported(token.span, "function parameter form is outside the parser slice")
              end
            end
            parameter_part
          end
          closing = close
          parameter_parts = parsed_parameters
        end
      end

      @session.skip_horizontal_and_comments
      result_colon = @definitions.consume_type_colon?
      result_type : NodeRef? = nil
      if result_colon
        skip_signature_trivia
        result_type = @expressions.parse_type("result")
      end
      @session.skip_horizontal_and_comments

      typed_profile = !opening.nil? && !result_type.nil? && parameter_parts.all? { |parameter| !parameter.restriction.nil? && parameter.default_value.nil? && parameter.special_node.nil? }
      untyped_profile = result_type.nil? && parameter_parts.all? { |parameter| parameter.untyped? && parameter.default_value.nil? && parameter.special_node.nil? }

      if typed_profile
        build_typed_function(open, name, opening.not_nil!, closing.not_nil!, parameter_parts, result_type.not_nil!)
      elsif untyped_profile
        build_untyped_root_method(open, name, opening, closing, parameter_parts)
      else
        evidence = result_colon.try(&.span) || parameter_parts.find { |parameter| !parameter.untyped? }.try(&.type_colon).try(&.span) ||
                   @session.current_item.try(&.span) || @session.eof_span
        @session.unsupported(evidence, "definition header is outside the typed-function and ordinary untyped-method profiles")
      end
    end

    private def build_typed_function(
      open : ParseToken,
      name : ParseToken,
      opening : ParseToken,
      closing : ParseToken,
      parameters : Array(DefinitionParameterParts),
      return_type : NodeRef,
    ) : NodeRef
      parameter_nodes = parameters.map do |parameter|
        name_token = parameter.name_token.not_nil!
        type = parameter.restriction.not_nil!
        parameter_span = @session.source_span(name_token.span.start_byte, @session.span_for(type).end_byte)
        @session.append(
          SyntaxNodeKind::Parameter,
          parameter_span,
          name: name_token.value,
          children: [type],
          name_span: name_token.span
        )
      end
      signature_span = @session.source_span(opening.span.start_byte, @session.span_for(return_type).end_byte)
      signature = @session.append(
        SyntaxNodeKind::FunctionSignature,
        signature_span,
        children: parameter_nodes + [return_type]
      )
      parameter_names = parameters.each_with_object(Set(String).new) do |parameter, names|
        names << parameter.name.not_nil! if parameter.name
      end

      @session.with_bindings(parameter_names) do
        @definitions.consume_body_separator!("function", StatementContext::FunctionBody, required: false)
        body_expression = @parse_body.call
        ending = @definitions.consume_end!("def")
        body_span = if body_ref = body_expression
                      @session.span_for(body_ref)
                    else
                      @session.source_span(ending.span.start_byte, ending.span.start_byte)
                    end
        function_body = @session.append(
          SyntaxNodeKind::FunctionBody,
          body_span,
          children: body_expression ? [body_expression.not_nil!] : [] of NodeRef
        )
        @session.append(
          SyntaxNodeKind::FunctionDef,
          @session.source_span(open.span.start_byte, ending.span.end_byte),
          name: name.value,
          children: [signature, function_body],
          name_span: name.span
        )
      end
    end

    private def build_untyped_root_method(
      open : ParseToken,
      name : ParseToken,
      opening : ParseToken?,
      closing : ParseToken?,
      parameters : Array(DefinitionParameterParts),
    ) : NodeRef
      parameter_nodes = parameters.map do |parameter|
        name_token = parameter.name_token.not_nil!
        @session.append(
          SyntaxNodeKind::MethodParameter,
          name_token.span,
          name: name_token.value,
          name_span: name_token.span
        )
      end
      signature_start = opening.try(&.span.start_byte) || name.span.end_byte
      signature_end = closing.try(&.span.end_byte) || name.span.end_byte
      signature = @session.append(
        SyntaxNodeKind::MethodSignature,
        @session.source_span(signature_start, signature_end),
        children: parameter_nodes
      )
      parameter_names = parameters.each_with_object(Set(String).new) do |parameter, names|
        names << parameter.name.not_nil! if parameter.name
      end
      @methods.parse_root_untyped(open, name, signature, parameter_names, @method_statements)
    end

    private def skip_signature_trivia : Nil
      loop do
        item = @session.raw_item_at(0)
        if item.is_a?(ParseTrivia) && (item.kind.horizontal_space? || item.kind.comment? || item.kind.newline?)
          @session.advance_raw(1)
        else
          break
        end
      end
    end
  end
end
