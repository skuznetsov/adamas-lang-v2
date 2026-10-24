module AdamasV2
  # Shared recursive annotation syntax. Paths share the expression
  # recognizer; nullable suffixes are iterated so AST depth, rather than host
  # recursion, remains the limiting resource.
  private class TypeParser
    @session : ParseSession
    @paths : PathParser
    @layout : SyntaxSourceLayout

    def initialize(@session : ParseSession, @paths : PathParser)
      @layout = SyntaxSourceLayout.new(@session.revision)
    end

    def parse(description : String) : NodeRef
      @session.with_scan_decision(LexScanDecision::TypeSyntax) do
        parse_scoped(description)
      end
    end

    # Expression-owned type prefixes may end at a logical-or operator and, when
    # the enclosing expression has a live ternary delimiter, at its colon.
    # Nested and annotation types continue to use the strict parse entry above.
    def parse_expression_owned_type(description : String) : NodeRef
      @session.with_scan_decision(LexScanDecision::ExpressionTypeSyntax) do
        parse_scoped(description, allow_expression_or: true)
      end
    end

    # Include accepts one Path or adjacent generic application as its root
    # target. Keep this narrower than annotation parsing: no grouped,
    # nullable, or union root can enter through this shared atom production.
    def parse_path_or_generic_target(description : String) : NodeRef
      @session.with_scan_decision(LexScanDecision::TypeSyntax) do
        item = @session.current_item
        token = item.as?(ParseToken)
        unless token && (token.kind.constant? || token.kind.double_colon?)
          @session.unsupported(item ? item.span : @session.eof_span,
            "#{description} must begin with a constant path")
        end

        target = parse_atom(description)
        unless @session.node_for(target).kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::GenericType)
          @session.unsupported(@session.span_for(target), "#{description} must be a Path or GenericType")
        end
        target
      end
    end

    # Value expressions retain a distinct root kind while sharing recursive
    # type-argument syntax.
    def parse_value_application(base : NodeRef) : NodeRef
      @session.with_scan_decision(LexScanDecision::TypeSyntax) do
        base_node = @session.node_for(base)
        unless base_node.kind.path? && !base_node.path_is_absolute
          @session.unsupported(base_node.span, "generic value applications require a relative constant Path base")
        end

        opener = @session.current_token
        unless opener && opener.kind.left_paren?
          return base
        end

        base_span = @session.span_for(base)
        unless base_span.end_byte == opener.span.start_byte
          @session.reject(
            opener.span,
            ParseIssueCode::UnexpectedToken,
            "generic value opener must be adjacent to its path"
          )
        end

        parse_generic(base, opener, SyntaxNodeKind::GenericApplication)
      end
    end

    # IsAPredicate owns a deliberately narrower type grammar than annotations.
    # Keep this entry point separate from the common recursive type parser.
    def parse_is_a_target(parenthesized : Bool = false) : NodeRef
      skip_is_a_type_trivia(parenthesized)
      first = parse_is_a_primary(parenthesized)
      arms = [first]

      loop do
        skip_is_a_type_trivia(parenthesized)
        separator = @session.current_token
        break unless separator && separator.kind.pipe?
        unless @session.path_node?(arms.last)
          @session.unsupported(separator.span, "IsA unions admit Path operands only")
        end

        @session.consume_item
        skip_is_a_type_trivia(parenthesized)
        arm = parse_is_a_primary(parenthesized)
        unless @session.path_node?(arm)
          @session.unsupported(@session.span_for(arm), "IsA unions admit Path operands only")
        end
        arms << arm
      end

      if arms.size > 1
        skip_is_a_type_trivia(parenthesized)
        if suffix = @session.current_token
          if suffix.kind.question?
            @session.unsupported(suffix.span, "nullable union types are outside the IsA target slice")
          end
        end
        first_span = @session.span_for(arms.first)
        last_span = @session.span_for(arms.last)
        return @session.append(
          SyntaxNodeKind::UnionType,
          @session.source_span(first_span.start_byte, last_span.end_byte),
          children: arms
        )
      end

      target = first
      if question = @session.current_token
        if question.kind.question?
          unless target_kind_path?(target)
            @session.unsupported(question.span, "IsA nullable targets require one Path operand")
          end
          target_span = @session.span_for(target)
          nullable_span = @session.source_span(target_span.start_byte, question.span.end_byte)
          unless @layout.valid_nilable_type_layout?(target_span, nullable_span)
            @session.unsupported(question.span, "IsA nullable target suffix must follow its Path with horizontal spacing only")
          end
          @session.consume_item
          target = @session.append(
            SyntaxNodeKind::NilableType,
            nullable_span,
            children: [target]
          )
          skip_is_a_type_trivia(parenthesized)
          if repeated = @session.current_token
            if repeated.kind.question?
              @session.unsupported(repeated.span, "repeated nullable IsA targets are outside the measured slice")
            end
          end
        end
      end
      target
    end

    private def parse_scoped(description : String, allow_expression_or : Bool = false) : NodeRef
      @session.skip_horizontal_and_comments
      first = parse_suffixed(description)
      arms = [first]

      loop do
        @session.skip_horizontal_and_comments
        separator = @session.current_token
        break unless separator && separator.kind.pipe?

        @session.consume_item
        skip_union_continuation_trivia
        arms << parse_suffixed(description)
      end

      if suffix = @session.current_token
        if suffix.kind.or? && !allow_expression_or
          @session.reject(suffix.span, ParseIssueCode::UnexpectedToken, "expected a single '|' in a type union")
        elsif suffix.kind.left_paren?
          @session.unsupported(suffix.span, "generic type syntax is outside the parser slice")
        end
      end

      return first if arms.size == 1

      children = arms
      first_span = @session.span_for(children.first)
      last_span = @session.span_for(children.last)
      @session.append(
        SyntaxNodeKind::UnionType,
        @session.source_span(first_span.start_byte, last_span.end_byte),
        children: children
      )
    end

    # A union arm may continue after its pipe. Newlines are admitted only on
    # this side of the separator; the required next type still owns any
    # missing-arm or non-trivia token error.
    private def skip_union_continuation_trivia : Nil
      while item = @session.current_item
        trivia = item.as?(ParseTrivia)
        break unless trivia && trivia.kind.newline?
        @session.consume_item
      end
    end

    private def parse_suffixed(description : String) : NodeRef
      node = parse_atom(description)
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

      node
    end

    private def parse_atom(description : String) : NodeRef
      reject_special_type_atom!
      atom = @session.current_token
      if atom && atom.kind.left_paren?
        return @session.with_scan_decision(LexScanDecision::TypeSyntax) do
          parse_group(atom)
        end
      end

      base = @paths.parse(description)
      opener = @session.current_token
      return base unless opener && opener.kind.left_paren?

      base_span = @session.span_for(base)
      unless base_span.end_byte == opener.span.start_byte
        @session.reject(
          opener.span,
          ParseIssueCode::UnexpectedToken,
          "generic type opener must be adjacent to its path"
        )
      end

      @session.with_scan_decision(LexScanDecision::TypeSyntax) do
        parse_generic(base, opener)
      end
    end

    private def reject_special_type_atom! : Nil
      first = @session.current_token
      return unless first

      if first.kind.left_brace?
        @session.unsupported(first.span, "tuple type syntax is outside the parser slice")
      end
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
    end

    private def parse_group(opener : ParseToken) : NodeRef
      @session.with_nesting(opener.span, "grouped type") do
        @session.consume_item
        child = parse_scoped("grouped type")
        closing = @session.current_token
        unless closing && closing.kind.right_paren?
          item = @session.current_item
          @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected ')' to close grouped type")
        end
        @session.consume_item

        @session.append(
          SyntaxNodeKind::GroupedType,
          @session.source_span(opener.span.start_byte, closing.span.end_byte),
          children: [child]
        )
      end
    end

    private def parse_generic(
      base : NodeRef,
      opener : ParseToken,
      root_kind : SyntaxNodeKind = SyntaxNodeKind::GenericType,
    ) : NodeRef
      @session.with_nesting(opener.span, "generic type") do
        @session.consume_item
        children = [base]
        skip_generic_trivia
        reject_nonplain_string_generic_argument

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
        named_arguments = named_type_argument_ahead?
        if named_arguments && root_kind.generic_application?
          key = @session.current_token.not_nil!
          @session.unsupported(key.span, "named GenericApplication arguments are outside this parser slice")
        end
        named_names = [] of String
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
          if named_arguments
            unless named_type_argument_ahead?
              item = @session.current_item
              span = item ? item.span : @session.eof_span
              @session.reject(span, ParseIssueCode::UnexpectedToken, "cannot mix named and positional generic type arguments")
            end
            argument, argument_name = parse_named_type_argument
            if named_names.includes?(argument_name)
              @session.reject(@session.span_for(argument), ParseIssueCode::UnexpectedToken, "duplicate named generic type argument")
            end
            named_names << argument_name
          else
            if named_type_argument_ahead?
              key = @session.current_token.not_nil!
              @session.reject(key.span, ParseIssueCode::UnexpectedToken, "cannot mix positional and named generic type arguments")
            end
            argument = parse_scoped("generic type argument")
          end
          children << argument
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
            reject_nonplain_string_generic_argument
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
            @session.reject(delimiter.span, ParseIssueCode::UnexpectedToken, "named generic argument key must immediately precede ':'")
          else
            @session.reject(delimiter.span, ParseIssueCode::UnexpectedToken, "expected ',' or ')' after generic type argument")
          end
        end

        close = closing.not_nil!
        base_span = @session.span_for(base)
        ref = @session.append(
          root_kind,
          @session.source_span(base_span.start_byte, close.span.end_byte),
          children: children
        )
        ref
      end
    end

    private def skip_generic_trivia : Nil
      while item = @session.current_item
        break unless item.is_a?(ParseTrivia)
        @session.consume_item
      end
    end

    private def reject_nonplain_string_generic_argument : Nil
      if string_open = @session.current_item.as?(ParseStringOpen)
        @session.unsupported(
          string_open.span,
          "non-plain string generic arguments are outside the supported type grammar"
        )
      end
    end

    private def named_type_argument_ahead? : Bool
      key = @session.current_token
      return false unless key &&
                          key.kind.in?(LexTokenKind::Identifier, LexTokenKind::Constant, LexTokenKind::StringLiteral)

      colon_candidate = @session.peek_after_ignored(1)
      colon_start = case colon_candidate
                    when ParseUnsupported
                      colon_candidate.span.start_byte
                    when ParseToken
                      return false unless colon_candidate.kind.colon?
                      colon_candidate.span.start_byte
                    else
                      return false
                    end

      return false if colon_start >= @session.revision.byte_size
      return false unless @session.revision.byte_at(colon_start) == ':'.ord.to_u8
      return false if colon_start + 1 < @session.revision.byte_size &&
                      @session.revision.byte_at(colon_start + 1) == ':'.ord.to_u8

      true
    end

    private def parse_named_type_argument : Tuple(NodeRef, String)
      key = @session.current_token
      unless key && key.kind.in?(LexTokenKind::Identifier, LexTokenKind::Constant, LexTokenKind::StringLiteral)
        item = @session.current_item
        span = item ? item.span : @session.eof_span
        @session.reject(span, ParseIssueCode::UnexpectedToken, "expected a named generic type argument key")
      end

      key = key.not_nil!
      name = key.value
      if name.empty?
        @session.reject(key.span, ParseIssueCode::UnexpectedToken, "named generic type argument key cannot be empty")
      end

      colon_token = @session.with_scan_decision(LexScanDecision::TypeColon) do
        rescanned_key = @session.current_token
        unless rescanned_key && rescanned_key.kind == key.kind && rescanned_key.same_occurrence?(key)
          @session.reject(key.span, ParseIssueCode::UnexpectedToken, "named generic type argument key changed while selecting its colon")
        end
        @session.consume_item

        colon_item = @session.current_token
        unless colon_item && colon_item.kind.colon? &&
               colon_item.span.start_byte < @session.revision.byte_size &&
               @session.revision.byte_at(colon_item.span.start_byte) == ':'.ord.to_u8 &&
               (colon_item.span.start_byte + 1 >= @session.revision.byte_size ||
               @session.revision.byte_at(colon_item.span.start_byte + 1) != ':'.ord.to_u8)
          item = @session.current_item
          span = item ? item.span : key.span
          @session.reject(span, ParseIssueCode::UnexpectedToken, "expected ':' after named generic type argument key")
        end
        @session.consume_item
        colon_item
      end

      unless key.span.end_byte == colon_token.span.start_byte
        @session.reject(colon_token.span, ParseIssueCode::UnexpectedToken, "named generic type argument key must immediately precede ':'")
      end
      skip_generic_trivia

      value = parse_scoped("named generic type argument value")
      value_span = @session.span_for(value)
      wrapper = @session.append(
        SyntaxNodeKind::NamedTypeArgument,
        @session.source_span(key.span.start_byte, value_span.end_byte),
        name: name,
        children: [value],
        name_span: key.span
      )
      {wrapper, name}
    end

    private def parse_is_a_primary(parenthesized : Bool) : NodeRef
      skip_is_a_type_trivia(parenthesized)
      item = @session.current_item
      token = item.as?(ParseToken)
      unless token
        if item
          @session.unsupported(item.span, "IsA target must be a measured constant type")
        end
        @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected an IsA target type")
      end
      if token.kind.left_paren?
        @session.unsupported(token.span, "grouped IsA target types are outside the measured slice")
      end

      base = parse_is_a_path
      opener = @session.current_token
      return base unless opener && opener.kind.left_paren?

      base_span = @session.span_for(base)
      unless base_span.end_byte == opener.span.start_byte
        @session.unsupported(opener.span, "IsA generic opener must be adjacent to its Path")
      end

      generic : NodeRef? = nil
      @session.with_nesting(opener.span, "IsA generic type") do
        @session.consume_item
        children = [base]
        skip_is_a_type_trivia(parenthesized)
        if closing = @session.current_token
          if closing.kind.right_paren?
            @session.unsupported(closing.span, "empty IsA generic argument lists are outside the measured slice")
          end
        end

        loop do
          argument = parse_is_a_path
          children << argument
          skip_is_a_type_trivia(parenthesized)
          delimiter = @session.current_token
          unless delimiter
            item = @session.current_item
            @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::ExpectedRightParen, "expected ')' after IsA generic arguments")
          end
          if delimiter.kind.comma?
            @session.consume_item
            skip_is_a_type_trivia(parenthesized)
            next_item = @session.current_token
            unless next_item
              item = @session.current_item
              @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::ExpectedRightParen, "expected an IsA generic argument")
            end
            if next_item.kind.right_paren?
              @session.unsupported(next_item.span, "trailing IsA generic commas are outside the measured slice")
            end
            next
          elsif delimiter.kind.right_paren?
            @session.consume_item
            generic = @session.append(
              SyntaxNodeKind::GenericType,
              @session.source_span(base_span.start_byte, delimiter.span.end_byte),
              children: children
            )
            break
          else
            @session.unsupported(delimiter.span, "IsA generic arguments must be Paths separated by commas")
          end
        end
      end

      # The generic parser returns the node it appended through this captured
      # local so the IsA-specific type grammar does not recurse through the
      # ordinary annotation-position permissions.
      generic.not_nil!
    end

    private def parse_is_a_path : NodeRef
      @session.skip_horizontal_and_comments
      item = @session.current_item
      if token = item.as?(ParseToken)
        unless token.kind.constant? || token.kind.double_colon?
          @session.unsupported(token.span, "IsA type children must be constant Paths")
        end
      elsif item
        @session.unsupported(item.span, "IsA type children must be constant Paths")
      else
        @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected an IsA constant Path")
      end
      @paths.parse("IsA target")
    end

    private def skip_is_a_type_trivia(parenthesized : Bool) : Nil
      while item = @session.current_item
        trivia = item.as?(ParseTrivia)
        break unless trivia && parenthesized && trivia.kind.newline?
        @session.consume_item
      end
    end

    private def target_kind_path?(ref : NodeRef) : Bool
      @session.path_node?(ref)
    end
  end
end
