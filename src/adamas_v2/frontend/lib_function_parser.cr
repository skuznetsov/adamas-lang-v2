require "set"

module AdamasV2
  # Parses one bodyless FFI declaration inside an authenticated LibBody. The
  # outer library parser owns member separators and the library's closing end;
  # this parser owns only the `fun` header and its optional signature pieces.
  private class LibFunctionParser
    @session : ParseSession
    @expressions : ExpressionParser

    def initialize(@session : ParseSession, @expressions : ExpressionParser)
    end

    def parse(open : ParseToken, context : StatementContext) : NodeRef
      unless open.kind.keyword? && open.value == "fun"
        @session.reject(open.span, ParseIssueCode::UnexpectedToken, "expected an FFI fun declaration")
      end

      @session.with_nesting(open.span, "FFI function declaration") do
        @session.consume_item
        # Pin skips newlines between `fun` and the required function name.
        skip_parameter_trivia
        name = @session.current_token
        unless name && (name.kind.identifier? || name.kind.constant? || name.kind.keyword?)
          item = @session.current_item
          span = item ? item.span : @session.eof_span
          @session.reject(span, ParseIssueCode::UnexpectedToken, "expected an FFI function name")
        end

        function_name = name.not_nil!
        if function_name.kind.keyword? && function_name.value.in?("def", "fun")
          @session.unsupported(function_name.span, "an FFI function named '#{function_name.value}' is outside the parser slice")
        end
        @session.refuse_suffixed_name!(function_name, "FFI function names")
        @session.consume_item
        children = [] of NodeRef

        if assignment = consume_optional_header_token?(LexScanDecision::TypeSyntax) { |token| token.kind.assign? }
          children << parse_external_name(assignment)
        end

        if opening = consume_optional_header_token?(LexScanDecision::TypeSyntax) { |token| token.kind.left_paren? }
          children << parse_parameters(opening, context)
        end

        @session.with_scan_decision(LexScanDecision::TypeColon) do
          if colon = consume_optional_header_token?(LexScanDecision::TypeColon) { |token| token.kind.colon? }
            children << parse_result(colon, context)
          end
        end

        finish = children.last?.try { |child| @session.span_for(child).end_byte } || function_name.span.end_byte
        @session.append(
          SyntaxNodeKind::LibFunctionDecl,
          @session.source_span(open.span.start_byte, finish),
          name: function_name.value,
          name_span: function_name.span,
          children: children
        )
      end
    end

    private def parse_external_name(assignment : ParseToken) : NodeRef
      @session.consume_item
      # The external name is mandatory after `=`, and Pin permits the
      # measured line break between those tokens.
      skip_parameter_trivia
      item = @session.current_item
      if token = item.as?(ParseToken)
        if token.kind.keyword?
          @session.unsupported(token.span, "keyword FFI external names are outside the parser slice")
        end
        unless token.kind.identifier? || token.kind.constant? || token.kind.string_literal?
          @session.reject(token.span, ParseIssueCode::UnexpectedToken, "expected an FFI external name after '='")
        end
        @session.refuse_suffixed_name!(token, "FFI external names") unless token.kind.string_literal?
        @session.consume_item
        return @session.append(
          SyntaxNodeKind::LibExternalName,
          token.span,
          value: token.value
        )
      end

      if opening = item.as?(ParseStringOpen)
        @session.unsupported(opening.span, "interpolated FFI external names are outside the parser slice")
      end

      span = item ? item.span : @session.eof_span
      @session.reject(span, ParseIssueCode::UnexpectedToken, "expected an FFI external name after '='")
    end

    private def parse_parameters(opening : ParseToken, context : StatementContext) : NodeRef
      @session.with_nesting(opening.span, "FFI parameter list") do
        @session.consume_item
        parameters = [] of NodeRef
        named_names = Set(String).new
        closing = nil.as(ParseToken?)
        skip_parameter_trivia

        if (token = @session.raw_item_at(0).as?(ParseToken)) && token.kind.right_paren?
          closing = @session.consume_item.as(ParseToken)
        end

        unless closing
          loop do
            item = @session.with_scan_decision(LexScanDecision::TypeSyntax) { @session.current_item }
            token = item.as?(ParseToken)
            unless token
              span = item ? item.span : @session.eof_span
              @session.reject(span, ParseIssueCode::UnexpectedToken, "expected an FFI parameter or ')'")
            end

            if parameters.last?.try { |ref| @session.node_for(ref).kind.lib_function_varargs? }
              @session.reject(token.span, ParseIssueCode::UnexpectedToken, "FFI varargs must be the final parameter")
            end

            if token.kind.exclusive_range_delimiter? && token.value == "..."
              @session.consume_item
              parameters << @session.append(SyntaxNodeKind::LibFunctionVarargs, token.span)
            else
              parameter = parse_parameter(token, context)
              parameter_node = @session.node_for(parameter)
              if name = parameter_node.name
                if named_names.includes?(name)
                  @session.reject(
                    parameter_node.name_span.not_nil!,
                    ParseIssueCode::UnexpectedToken,
                    "duplicate FFI parameter name '#{name}'"
                  )
                end
                named_names << name
              end
              parameters << parameter
            end
            skip_parameter_trivia
            delimiter = @session.current_token
            unless delimiter
              item = @session.current_item
              span = item ? item.span : @session.eof_span
              @session.reject(span, ParseIssueCode::UnexpectedToken, "expected ',' or ')' after FFI parameter")
            end

            if delimiter.kind.comma?
              @session.consume_item
              skip_parameter_trivia
              next_item = @session.raw_item_at(0).as?(ParseToken)
              if parameters.last?.try { |ref| @session.node_for(ref).kind.lib_function_varargs? }
                span = next_item ? next_item.span : @session.eof_span
                @session.reject(span, ParseIssueCode::UnexpectedToken, "FFI varargs must be the final parameter")
              end
              if next_item && next_item.kind.right_paren?
                # Pin permits a trailing comma after ordinary parameters, but
                # not after the final `...` marker.
                closing = @session.consume_item.as(ParseToken)
                break
              end
              next
            elsif delimiter.kind.right_paren?
              closing = @session.consume_item.as(ParseToken)
              break
            else
              @session.reject(delimiter.span, ParseIssueCode::UnexpectedToken, "expected ',' or ')' after FFI parameter")
            end
          end
        end

        @session.append(
          SyntaxNodeKind::LibFunctionParameters,
          @session.source_span(opening.span.start_byte, closing.not_nil!.span.end_byte),
          children: parameters
        )
      end
    end

    private def parse_parameter(first : ParseToken, context : StatementContext) : NodeRef
      if ffi_parameter_name_candidate?(first)
        name = first
        @session.refuse_suffixed_name!(name, "FFI parameter names")
        @session.consume_item
        @session.with_scan_decision(LexScanDecision::TypeColon) do
          # This decision must be active while trivia is scanned: a type slot
          # beginning with `typeof(...)` is not necessarily visible to the
          # legacy scanner used by the surrounding expression grammar.
          skip_parameter_trivia
          colon = @session.current_token
          unless colon && colon.kind.colon?
            span = colon ? colon.span : @session.eof_span
            @session.reject(span, ParseIssueCode::UnexpectedToken, "expected ':' after FFI parameter name")
          end
          @session.consume_item
          @session.reject_compact_crystal_type_symbol!(colon, "an FFI parameter type")
        end
        skip_parameter_trivia
        type = parse_type_slot("FFI parameter type", true, true, context, named_parameter_boundary: true)
        type_span = @session.span_for(type)
        return @session.append(
          SyntaxNodeKind::LibFunctionParameter,
          @session.source_span(name.span.start_byte, type_span.end_byte),
          name: name.value,
          name_span: name.span,
          children: [type]
        )
      end

      if invalid_constant_parameter_name?(first)
        colon = @session.with_scan_decision(LexScanDecision::TypeColon) do
          next_header_item(1, allow_newlines: true)[0].as?(ParseToken)
        end
        @session.reject(
          colon.not_nil!.span,
          ParseIssueCode::UnexpectedToken,
          "FFI parameter names must be identifiers"
        )
      end

      type = parse_type_slot("anonymous FFI parameter type", false, true, context, named_parameter_boundary: true)
      @session.append(
        SyntaxNodeKind::LibFunctionParameter,
        @session.span_for(type),
        children: [type]
      )
    end

    private def parse_result(colon : ParseToken, context : StatementContext) : NodeRef
      @session.consume_item
      @session.reject_compact_crystal_type_symbol!(colon, "an FFI result type")
      skip_parameter_trivia
      type = parse_type_slot("FFI result type", true, true, context)
      @session.append(
        SyntaxNodeKind::LibFunctionResult,
        @session.source_span(colon.span.start_byte, @session.span_for(type).end_byte),
        children: [type]
      )
    end

    private def parse_type_slot(
      description : String,
      allow_bare_proc : Bool,
      allow_grouped_proc : Bool,
      context : StatementContext,
      named_parameter_boundary : Bool = false,
    ) : NodeRef
      @expressions.parse_lib_function_type(
        description,
        allow_bare_proc,
        allow_grouped_proc,
        -> { named_parameter_boundary && ffi_parameter_boundary_after_comma? },
        context,
        allow_parenthesized_proc_inputs: true
      )
    end

    # Pin treats keyword-valued identifier tokens as identifiers in this
    # FFI-only slot. Such a token must take the named form and be followed by
    # `:`; other name positions keep their own contextual grammar.
    private def ffi_parameter_name_candidate?(token : ParseToken) : Bool
      token.kind.identifier? || token.kind.keyword?
    end

    private def invalid_constant_parameter_name?(name : ParseToken) : Bool
      return false unless name.kind.constant?
      following = @session.with_scan_decision(LexScanDecision::TypeColon) do
        next_header_item(1, allow_newlines: true)[0].as?(ParseToken)
      end
      following ? following.kind.colon? : false
    end

    # Pin treats a comma as a Proc input separator when another type can
    # follow. Inside an FFI header, named parameters, varargs, and a trailing
    # comma before ')' instead belong to the outer parameter list.
    private def ffi_parameter_boundary_after_comma? : Bool
      first = next_header_item(1, allow_newlines: true)
      name = first[0].as?(ParseToken)
      return false unless name
      return true if name.kind.right_paren?
      return true if name.kind.exclusive_range_delimiter? && name.value == "..."
      return false unless ffi_parameter_name_candidate?(name)

      following = @session.with_scan_decision(LexScanDecision::TypeColon) do
        next_header_item(first[1] + 1, allow_newlines: true)[0].as?(ParseToken)
      end
      return false unless following && following.kind.colon?

      true
    end

    private def consume_optional_header_token?(decision : LexScanDecision, &predicate : ParseToken -> Bool) : ParseToken?
      @session.with_scan_decision(decision) do
        item, offset = next_header_item(0, allow_newlines: true)
        token = item.as?(ParseToken)
        next nil unless token && yield token

        @session.advance_raw(offset) if offset > 0
        @session.current_token
      end
    end

    private def next_header_item(offset : Int32, allow_newlines : Bool = false) : Tuple(ParseEvent?, Int32)
      cursor = offset
      while item = @session.raw_item_at(cursor)
        if trivia = item.as?(ParseTrivia)
          if trivia.kind.horizontal_space? || trivia.kind.comment? || allow_newlines && trivia.kind.newline?
            cursor += 1
            next
          end
        end
        return {item, cursor}
      end
      {nil, cursor}
    end

    private def skip_parameter_trivia : Nil
      while item = @session.raw_item_at(0)
        break unless item.is_a?(ParseTrivia)
        @session.refuse_line_continuation!(item, "an FFI function header")
        @session.advance_raw(1)
      end
    end
  end
end
