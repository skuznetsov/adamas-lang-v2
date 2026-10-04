module AdamasV2
  # Generic applications are admitted only at explicit caller-owned slots.
  # Stored fields/getters and nominal method annotations own their root slots;
  # GenericArgument is used only while descending from an admitted root.
  private enum TypeParsePosition
    Default
    NominalStoredField
    NominalGetter
    NominalProperty
    NominalMethodParameter
    NominalMethodResult
    GenericArgument

    def generic_application_allowed? : Bool
      self.nominal_stored_field? || self.nominal_getter? || self.nominal_property? || self.nominal_method_parameter? ||
        self.nominal_method_result? || self.generic_argument?
    end
  end

  private struct ParsedType
    getter ref : NodeRef
    getter contains_generic : Bool

    def initialize(@ref : NodeRef, @contains_generic : Bool)
    end
  end

  # Caller-owned annotation syntax. Paths share the expression recognizer;
  # nullable suffixes are iterated so AST depth, rather than host recursion,
  # remains the limiting resource.
  private class TypeParser
    @session : ParseSession
    @paths : PathParser

    def initialize(@session : ParseSession, @paths : PathParser)
    end

    def parse(description : String, position : TypeParsePosition = TypeParsePosition::Default) : NodeRef
      parse_with_details(description, position).ref
    end

    def parse_with_details(description : String, position : TypeParsePosition) : ParsedType
      @session.with_scan_decision(LexScanDecision::TypeSyntax) do
        parse_scoped(description, position)
      end
    end

    private def parse_scoped(description : String, position : TypeParsePosition) : ParsedType
      # Grouped types and the special roots below are valid Crystal syntax but
      # remain outside this bounded grammar. Classify them before PathParser
      # can turn them into a malformed constant path.
      @session.skip_horizontal_and_comments
      if first = @session.current_token
        if first.kind.identifier? && first.value == "self?"
          @session.unsupported(first.span, "self? type syntax is outside the parser slice")
        end
        if first.kind.keyword? && first.value == "self"
          @session.unsupported(first.span, "self type syntax is governed by its existing caller policy")
        end
        if first.kind.keyword? && first.value == "typeof"
          following = @session.peek_after_ignored(1).as?(ParseToken)
          if following && following.kind.left_paren?
            @session.unsupported(first.span, "typeof type syntax is outside the parser slice")
          end
        end
        if first.kind.underscore?
          @session.unsupported(first.span, "underscore type syntax is outside the parser slice")
        end
        @session.unsupported(first.span, "grouped type syntax is outside the parser slice") if first.kind.left_paren?
      end

      parsed = parse_atom(description, position)
      node = parsed.ref
      contains_generic = parsed.contains_generic

      loop do
        question = @session.current_token
        break unless question && question.kind.question?

        @session.consume_item
        child_span = @session.span_for(node)
        node = @session.append(
          SyntaxNodeKind::NilableType,
          @session.source_span(child_span.start_byte, question.span.end_byte),
          children: [node]
        )
      end

      # Keep other pin-valid type productions outside this slice with a
      # tree-free Unsupported result. The opener check in parse_atom runs
      # before recursively demanding any generic argument in default slots.
      if suffix = @session.current_token
        if suffix.kind.left_paren?
          @session.unsupported(suffix.span, "generic type syntax is outside the parser slice")
        elsif suffix.kind.or?
          @session.unsupported(suffix.span, "union type syntax is outside the parser slice")
        end
      end

      ParsedType.new(node, contains_generic)
    end

    private def parse_atom(description : String, position : TypeParsePosition) : ParsedType
      base = @paths.parse(description)
      opener = @session.current_token
      return ParsedType.new(base, false) unless opener && opener.kind.left_paren?

      unless position.generic_application_allowed?
        @session.unsupported(opener.span, "generic type syntax is outside the parser slice")
      end

      base_span = @session.span_for(base)
      unless base_span.end_byte == opener.span.start_byte
        @session.reject(
          opener.span,
          ParseIssueCode::UnexpectedToken,
          "generic type opener must be adjacent to its path"
        )
      end

      parse_generic(base, opener)
    end

    private def parse_generic(base : NodeRef, opener : ParseToken) : ParsedType
      @session.with_nesting(opener.span, "generic type") do
        @session.consume_item
        children = [base]
        skip_generic_trivia

        if first_argument = @session.current_token
          if first_argument.kind.right_paren?
            @session.unsupported(first_argument.span, "empty generic argument lists are outside the parser slice")
          elsif first_argument.kind.comma?
            @session.reject(first_argument.span, ParseIssueCode::UnexpectedToken, "expected a generic type argument")
          elsif first_argument.kind.star?
            @session.unsupported(first_argument.span, "splat generic arguments are outside the parser slice")
          end
        else
          item = @session.current_item
          span = item ? item.span : @session.eof_span
          @session.reject(span, ParseIssueCode::UnexpectedToken, "expected a generic type argument")
        end

        closing : ParseToken? = nil
        loop do
          if argument_start = @session.current_token
            if argument_start.kind.integer_literal?
              @session.unsupported(argument_start.span, "numeric generic arguments are outside the parser slice")
            elsif argument_start.kind.star?
              # Only the measured trailing bare-splat form is rejected here.
              # Keep other splat forms outside this slice until pin behavior is
              # captured rather than extrapolating from one malformed row.
              following = @session.peek_after_ignored(1).as?(ParseToken)
              if children.size > 1 && following && following.kind.right_paren?
                @session.reject(argument_start.span, ParseIssueCode::UnexpectedToken, "expected a generic type argument")
              else
                @session.unsupported(argument_start.span, "splat generic arguments are outside the parser slice")
              end
            end
          end
          argument = parse_scoped("generic type argument", TypeParsePosition::GenericArgument)
          children << argument.ref
          skip_generic_trivia

          delimiter = @session.current_token
          unless delimiter
            item = @session.current_item
            span = item ? item.span : @session.eof_span
            @session.reject(span, ParseIssueCode::UnexpectedToken, "expected ',' or ')' after generic type argument")
          end

          if delimiter.kind.comma?
            @session.consume_item
            skip_generic_trivia
            next_item = @session.current_token
            unless next_item
              item = @session.current_item
              span = item ? item.span : @session.eof_span
              @session.reject(span, ParseIssueCode::UnexpectedToken, "expected a generic type argument or ')'")
            end
            if next_item.kind.comma?
              @session.reject(next_item.span, ParseIssueCode::UnexpectedToken, "expected a generic type argument")
            end
            if next_item.kind.right_paren?
              closing = next_item
              @session.consume_item
              break
            end
            next
          elsif delimiter.kind.right_paren?
            closing = delimiter
            @session.consume_item
            break
          elsif delimiter.kind.colon?
            @session.unsupported(delimiter.span, "named generic arguments are outside the parser slice")
          else
            @session.reject(delimiter.span, ParseIssueCode::UnexpectedToken, "expected ',' or ')' after generic type argument")
          end
        end

        close = closing.not_nil!
        base_span = @session.span_for(base)
        ref = @session.append(
          SyntaxNodeKind::GenericType,
          @session.source_span(base_span.start_byte, close.span.end_byte),
          children: children
        )
        ParsedType.new(ref, true)
      end
    end

    private def skip_generic_trivia : Nil
      while item = @session.current_item
        break unless item.is_a?(ParseTrivia)
        @session.consume_item
      end
    end
  end
end
