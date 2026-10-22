module AdamasV2
  private class SyntaxSourceLayout
    @prefix_not_source_index : PrefixNotSourceIndex?
    @range_lexical_facts : RevisionLexicalFacts?

    def initialize(@revision : SourceRevision)
      @prefix_not_source_index = nil
      @range_lexical_facts = nil
    end

    # Authenticates the byte at +bang_start+ as an authored prefix token.
    # This is only a source-origin check; parser cursors establish syntax and
    # precedence. The byte index is created on first demand and reused for all
    # Not nodes validated against this layout instance.
    def valid_prefix_not_token?(bang_start : Int64) : Bool
      index = @prefix_not_source_index ||= PrefixNotSourceIndex.new(@revision)
      index.prefix_token_at?(bang_start)
    end

    # Authenticates a range delimiter as one code token in a completely
    # framed source revision. Literal text and comments are opaque in these
    # facts, and nested interpolation scopes are admitted only after their
    # enclosing literal has been authenticated.
    def range_operator_token_at?(start_byte : Int64, end_byte : Int64, expected_kind : LexTokenKind) : Bool
      expected_text = case expected_kind
                      when .inclusive_range_delimiter?
                        ".."
                      when .exclusive_range_delimiter?
                        "..."
                      else
                        return false
                      end
      return false unless end_byte > start_byte && end_byte - start_byte == expected_text.bytesize.to_i64

      facts = @range_lexical_facts ||= RevisionLexicalFacts.new(@revision, include_code_tokens: true)
      token = facts.code_token_at(start_byte, end_byte)
      token.try(&.text) == expected_text
    end

    def valid_instance_variable_spelling?(name : String) : Bool
      return false unless name.starts_with?('@') && name.bytesize > 1
      valid_identifier_spelling?(name.byte_slice(1, name.bytesize - 1), allow_suffix: false)
    end

    def valid_class_variable_spelling?(name : String) : Bool
      return false unless name.starts_with?("@@") && name.bytesize > 2

      characters = name.byte_slice(2, name.bytesize - 2).chars
      return false if characters.empty? || !valid_identifier_start?(characters.first.ord)

      characters[1...characters.size].all? { |character| valid_identifier_part?(character.ord) }
    end

    def valid_identifier_spelling?(name : String, allow_suffix : Bool = true) : Bool
      chars = name.chars
      return false if chars.empty?
      suffix = allow_suffix && chars.last.in?('?', '!')
      content = suffix ? chars[0...-1] : chars
      return false if content.empty?
      first = content.first
      return false unless first.lowercase? || first == '_' || first.ord > 0x9f
      content[1..].all? { |char| valid_identifier_part?(char.ord) }
    end

    def valid_identifier_start?(codepoint : Int32) : Bool
      (codepoint >= 0x41 && codepoint <= 0x5a) || (codepoint >= 0x61 && codepoint <= 0x7a) || codepoint == 0x5f || codepoint > 0x9f
    end

    def valid_identifier_part?(codepoint : Int32) : Bool
      valid_identifier_start?(codepoint) || (codepoint >= 0x30 && codepoint <= 0x39)
    end

    def skip_horizontal_only(start : Int64, finish : Int64) : Int64?
      return nil if start > finish
      cursor = start
      while cursor < finish && @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      cursor
    end

    def valid_horizontal_operator_gap?(left_end : Int64, right_start : Int64, operator : Char) : Bool
      return false if left_end < 0 || left_end >= right_start || right_start > @revision.byte_size
      cursor = skip_horizontal_only(left_end, right_start)
      return false unless cursor && cursor < right_start && @revision.byte_at(cursor) == operator.ord.to_u8
      after_operator = skip_horizontal_only(cursor + 1, right_start)
      after_operator == right_start
    end

    def valid_typed_local_post_colon_space?(colon_start : Int64) : Bool
      return false if colon_start < 0 || colon_start + 1 >= @revision.byte_size
      return false unless @revision.byte_at(colon_start) == ':'.ord.to_u8

      @revision.byte_at(colon_start + 1).in?(0x20_u8, 0x09_u8)
    end

    def valid_typed_local_colon_gap?(left_end : Int64, right_start : Int64) : Bool
      return false if left_end < 0 || left_end >= right_start || right_start > @revision.byte_size

      colon = skip_horizontal_only(left_end, right_start)
      return false unless colon && colon < right_start && @revision.byte_at(colon) == ':'.ord.to_u8
      return false unless valid_typed_local_post_colon_space?(colon)

      skip_horizontal_only(colon + 1, right_start) == right_start
    end

    # Shared source geometry for Path nodes. The parser can use this before it
    # publishes a Path into a larger construct, while tree validation uses the
    # same rule for every completed Path.
    def valid_constant_path_layout?(node : SyntaxNode, children : Array(SyntaxNode)) : Bool
      return false if children.empty?

      cursor = node.span.start_byte
      if node.path_is_absolute
        return false unless span_matches_at?(cursor, "::")
        cursor += 2
        first_start = skip_horizontal_only(cursor, children.first.span.start_byte)
        return false unless first_start == children.first.span.start_byte
        cursor = first_start
      else
        return false unless cursor == children.first.span.start_byte
      end

      children.each_with_index do |segment, index|
        name = segment.name
        return false unless name && valid_constant_segment_spelling?(name) && segment.span.start_byte == cursor
        cursor = segment.span.end_byte
        if index < children.size - 1
          return false unless span_matches_at?(cursor, "::")
          cursor += 2
          next_start = skip_horizontal_only(cursor, children[index + 1].span.start_byte)
          return false unless next_start == children[index + 1].span.start_byte
          cursor = next_start
        end
      end
      cursor == node.span.end_byte
    end

    # TypeAlias is intentionally narrower than Crystal Alias syntax: one
    # unqualified name Path, a Path/flat-Union value, and exact source roles.
    def valid_type_alias_layout?(node : SyntaxNode, children : Array(SyntaxNode)) : Bool
      return false unless children.size == 2
      name, value = children
      return false unless node.span.start_byte < name.span.start_byte &&
                          name.span.end_byte < value.span.start_byte &&
                          node.span.end_byte == value.span.end_byte &&
                          keyword_matches_at?(node.span.start_byte, "alias")
      return false unless name.kind.path? && !name.path_is_absolute && name.children.size == 1
      return false unless value.kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::GenericType, SyntaxNodeKind::NilableType,
                            SyntaxNodeKind::GroupedType, SyntaxNodeKind::UnionType)

      keyword_end = node.span.start_byte + "alias".bytesize
      name_start = skip_horizontal_only(keyword_end, name.span.start_byte)
      return false unless name_start == name.span.start_byte && name.span.start_byte > keyword_end

      equals = skip_horizontal_only(name.span.end_byte, value.span.start_byte)
      return false unless equals && equals < value.span.start_byte && @revision.byte_at(equals) == '='.ord.to_u8
      return false if equals + 1 < @revision.byte_size && @revision.byte_at(equals + 1).in?('='.ord.to_u8, '>'.ord.to_u8)
      skip_horizontal_only(equals + 1, value.span.start_byte) == value.span.start_byte
    end

    def valid_horizontal_assignment_layout?(span : SourceSpan, target : SourceSpan, value : SourceSpan) : Bool
      return false unless span.start_byte == target.start_byte && span.end_byte == value.end_byte

      equals = skip_horizontal_only(target.end_byte, value.start_byte)
      return false unless equals && equals < value.start_byte && @revision.byte_at(equals) == '='.ord.to_u8

      skip_horizontal_only(equals + 1, value.start_byte) == value.start_byte
    end

    private def valid_constant_segment_spelling?(spelling : String) : Bool
      chars = spelling.chars
      return false if chars.empty?
      first = chars.first
      return false unless first.uppercase? || first.titlecase?
      chars[1..].all? { |char| valid_identifier_part?(char.ord) }
    end

    def valid_receiver_instance_variable_layout?(receiver_span : SourceSpan, name_span : SourceSpan) : Bool
      return false unless receiver_span.end_byte < name_span.start_byte

      dot = skip_horizontal_only(receiver_span.end_byte, name_span.start_byte)
      return false unless dot && dot < name_span.start_byte && @revision.byte_at(dot) == '.'.ord.to_u8
      skip_horizontal_only(dot + 1, name_span.start_byte) == name_span.start_byte
    end

    def valid_nil_predicate_layout?(receiver_span : SourceSpan, node_span : SourceSpan) : Bool
      return false unless node_span.start_byte == receiver_span.start_byte &&
                          receiver_span.end_byte < node_span.end_byte

      dot = skip_complete_syntax_trivia(receiver_span.end_byte, node_span.end_byte)
      return false unless dot && dot < node_span.end_byte && @revision.byte_at(dot) == '.'.ord.to_u8

      keyword = skip_complete_syntax_trivia(dot + 1, node_span.end_byte)
      return false unless keyword && keyword + 4 <= node_span.end_byte && keyword_matches_at?(keyword, "nil?")

      suffix_end = keyword + 4
      if suffix_end == node_span.end_byte
        return false if horizontal_call_opener_after?(suffix_end)
        return true
      end
      return false unless suffix_end < node_span.end_byte && @revision.byte_at(suffix_end) == '('.ord.to_u8 &&
                          @revision.byte_at(node_span.end_byte - 1) == ')'.ord.to_u8

      close = skip_complete_syntax_trivia(suffix_end + 1, node_span.end_byte - 1)
      close == node_span.end_byte - 1
    end

    def valid_type_cast_layout?(receiver_span : SourceSpan, target_span : SourceSpan, node_span : SourceSpan, keyword_spelling : String) : Bool
      return false unless keyword_spelling.in?("as", "as?")
      return false unless node_span.start_byte == receiver_span.start_byte &&
                          receiver_span.end_byte < target_span.start_byte &&
                          target_span.end_byte < node_span.end_byte &&
                          @revision.byte_at(node_span.end_byte - 1) == ')'.ord.to_u8

      dot = skip_complete_syntax_trivia(receiver_span.end_byte, node_span.end_byte)
      return false unless dot && dot < node_span.end_byte && @revision.byte_at(dot) == '.'.ord.to_u8

      keyword = skip_complete_syntax_trivia(dot + 1, node_span.end_byte)
      return false unless keyword && keyword + keyword_spelling.bytesize.to_i64 < node_span.end_byte &&
                          keyword_matches_at?(keyword, keyword_spelling)

      opening = skip_horizontal_only(keyword + keyword_spelling.bytesize.to_i64, target_span.start_byte)
      return false unless opening && opening < target_span.start_byte && @revision.byte_at(opening) == '('.ord.to_u8

      closing = node_span.end_byte - 1
      target_start = skip_complete_syntax_trivia(opening + 1, target_span.start_byte)
      target_end = skip_complete_syntax_trivia(target_span.end_byte, closing)
      target_start == target_span.start_byte && target_end == closing
    end

    def valid_index_read_layout?(
      receiver_span : SourceSpan,
      argument_spans : Array(SourceSpan),
      name_span : SourceSpan?,
      node_span : SourceSpan,
      safe : Bool,
    ) : Bool
      return false unless name_span

      name_span.validate_for!(@revision)
      return false unless name_span.start_byte == name_span.end_byte &&
                          receiver_span.start_byte == node_span.start_byte &&
                          receiver_span.end_byte == name_span.start_byte &&
                          span_matches_at?(name_span.start_byte, "[") &&
                          node_span.end_byte <= @revision.byte_size

      closing = node_span.end_byte - (safe ? 2 : 1)
      return false unless closing >= name_span.start_byte + 1 &&
                          node_span.end_byte > closing &&
                          @revision.byte_at(closing) == ']'.ord.to_u8

      cursor = name_span.end_byte + 1
      if argument_spans.empty?
        # Fused `[]?` is a distinct operator token, not empty `[]` plus `?`.
        return false if safe && cursor == closing
        return false unless skip_complete_syntax_trivia(cursor, closing) == closing
      else
        argument_spans.each_with_index do |argument_span, index|
          argument_span.validate_for!(@revision)
          return false unless argument_span.start_byte < argument_span.end_byte &&
                              argument_span.start_byte >= cursor &&
                              argument_span.end_byte <= closing

          if index == 0
            return false unless skip_complete_syntax_trivia(cursor, argument_span.start_byte) == argument_span.start_byte
          else
            comma_start = skip_horizontal_only(cursor, argument_span.start_byte)
            return false unless comma_start && comma_start < argument_span.start_byte &&
                                @revision.byte_at(comma_start) == ','.ord.to_u8 &&
                                skip_complete_syntax_trivia(comma_start + 1, argument_span.start_byte) == argument_span.start_byte
          end
          cursor = argument_span.end_byte
        end

        trailing_marker = skip_horizontal_only(cursor, closing)
        return false unless trailing_marker
        trailing_marker_byte = trailing_marker.not_nil!
        unless trailing_marker_byte == closing
          if @revision.byte_at(trailing_marker_byte) == ','.ord.to_u8
            return false unless skip_complete_syntax_trivia(trailing_marker_byte + 1, closing) == closing
          else
            return false unless skip_complete_syntax_trivia(cursor, closing) == closing
          end
        end
      end

      if safe
        @revision.byte_at(closing + 1) == '?'.ord.to_u8 && node_span.end_byte == closing + 2
      else
        node_span.end_byte == closing + 1 &&
          (closing + 1 >= @revision.byte_size || @revision.byte_at(closing + 1) != '?'.ord.to_u8)
      end
    end

    # The range node owns two parse_or endpoint slots and one contiguous
    # delimiter token. Pin admits horizontal whitespace around that token;
    # comments and line separators terminate the endpoint expression instead.
    def valid_range_literal_layout?(node : SyntaxNode, lower : SyntaxNode, upper : SyntaxNode, operator : String) : Bool
      return false unless operator.in?("..", "...")

      lower_missing = lower.kind.nop?
      upper_missing = upper.kind.nop?
      return false unless (lower_missing || lower.span.start_byte < lower.span.end_byte) &&
                          (upper_missing || upper.span.start_byte < upper.span.end_byte)

      expected_kind = operator == ".." ? LexTokenKind::InclusiveRangeDelimiter : LexTokenKind::ExclusiveRangeDelimiter

      operator_start = if lower_missing
                         lower.span.start_byte
                       elsif upper_missing
                         upper.span.start_byte - operator.bytesize.to_i64
                       else
                         skip_horizontal_only(lower.span.end_byte, upper.span.start_byte)
                       end
      return false unless operator_start && operator_start >= 0
      operator_start_value = operator_start.not_nil!
      operator_end = operator_start_value + operator.bytesize.to_i64

      lower_gap_valid = if lower_missing
                          lower.span.start_byte == operator_start_value && lower.span.end_byte == operator_start_value
                        else
                          skip_horizontal_only(lower.span.end_byte, operator_start_value) == operator_start_value
                        end
      upper_gap_valid = if upper_missing
                          upper.span.start_byte == operator_end && upper.span.end_byte == operator_end
                        else
                          skip_horizontal_only(operator_end, upper.span.start_byte) == upper.span.start_byte
                        end

      return false unless node.span.start_byte == lower.span.start_byte && node.span.end_byte == upper.span.end_byte &&
                          lower_gap_valid && upper_gap_valid &&
                          range_operator_token_at?(operator_start_value, operator_end, expected_kind)

      true
    end

    def valid_index_write_layout?(
      receiver_span : SourceSpan,
      index_span : SourceSpan,
      name_span : SourceSpan?,
      node_span : SourceSpan,
      value_span : SourceSpan,
    ) : Bool
      return false unless name_span

      name_span.validate_for!(@revision)
      return false unless name_span.start_byte == name_span.end_byte &&
                          node_span.start_byte == receiver_span.start_byte &&
                          receiver_span.end_byte == name_span.start_byte &&
                          span_matches_at?(name_span.start_byte, "[") &&
                          index_span.start_byte < index_span.end_byte &&
                          value_span.start_byte < value_span.end_byte &&
                          node_span.end_byte == value_span.end_byte

      close = skip_complete_syntax_trivia(index_span.end_byte, node_span.end_byte)
      return false unless close && close < node_span.end_byte && @revision.byte_at(close) == ']'.ord.to_u8

      equals = skip_horizontal_only(close + 1, node_span.end_byte)
      return false unless equals && equals < value_span.start_byte && @revision.byte_at(equals) == '='.ord.to_u8
      return false if equals + 1 < @revision.byte_size && @revision.byte_at(equals + 1) == '='.ord.to_u8

      index_span.start_byte > name_span.start_byte &&
        skip_complete_syntax_trivia(name_span.end_byte + 1, index_span.start_byte) == index_span.start_byte &&
        skip_complete_syntax_trivia(index_span.end_byte, close) == close &&
        skip_horizontal_only(close + 1, equals) == equals &&
        skip_horizontal_only(equals + 1, value_span.start_byte) == value_span.start_byte
    end

    private def horizontal_call_opener_after?(offset : Int64) : Bool
      cursor = offset
      while cursor < @revision.byte_size && @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      cursor < @revision.byte_size && @revision.byte_at(cursor) == '('.ord.to_u8
    end

    def valid_nilable_type_layout?(child_span : SourceSpan, node_span : SourceSpan) : Bool
      return false unless node_span.start_byte == child_span.start_byte && node_span.end_byte > child_span.end_byte
      question = node_span.end_byte - 1
      return false unless @revision.byte_at(question) == '?'.ord.to_u8

      cursor = child_span.end_byte
      while cursor < question
        return false unless @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      cursor == question
    end

    def valid_generic_type_layout?(base_span : SourceSpan, argument_spans : Array(SourceSpan), node_span : SourceSpan) : Bool
      return false if argument_spans.empty? || node_span.start_byte != base_span.start_byte ||
                      base_span.end_byte >= node_span.end_byte - 1 ||
                      @revision.byte_at(base_span.end_byte) != '('.ord.to_u8 ||
                      @revision.byte_at(node_span.end_byte - 1) != ')'.ord.to_u8

      closing = node_span.end_byte - 1
      cursor = base_span.end_byte + 1
      argument_spans.each_with_index do |argument, index|
        start = skip_complete_syntax_trivia(cursor, argument.start_byte)
        return false unless start == argument.start_byte && argument.start_byte < argument.end_byte &&
                            argument.end_byte <= closing

        cursor = argument.end_byte
        next if index == argument_spans.size - 1

        comma = skip_complete_syntax_trivia(cursor, closing)
        return false unless comma && comma < closing && @revision.byte_at(comma) == ','.ord.to_u8
        cursor = comma + 1
      end

      separator = skip_complete_syntax_trivia(cursor, closing)
      return true if separator == closing
      return false unless separator && separator < closing && @revision.byte_at(separator) == ','.ord.to_u8

      trailing_end = skip_complete_syntax_trivia(separator + 1, closing)
      trailing_end == closing
    end

    # A union is one flat ordered chain. Each arm is source-owned and exactly
    # one single-pipe token separates adjacent arms; `||` and reassociated
    # nested UnionType nodes are rejected by the caller's shape check.
    def valid_union_type_layout?(children : Array(SyntaxNode), node_span : SourceSpan) : Bool
      return false if children.size < 2 || node_span.start_byte != children.first.span.start_byte ||
                      node_span.end_byte != children.last.span.end_byte

      children.each_with_index do |child, index|
        return false if child.span.start_byte >= child.span.end_byte
        next if index == children.size - 1

        following = children[index + 1]
        return false if child.span.end_byte > following.span.start_byte
        pipe = skip_complete_syntax_trivia(child.span.end_byte, following.span.start_byte)
        return false unless pipe && pipe < following.span.start_byte && @revision.byte_at(pipe) == '|'.ord.to_u8
        return false if pipe + 1 < following.span.start_byte && @revision.byte_at(pipe + 1) == '|'.ord.to_u8
        return false unless skip_complete_syntax_trivia(pipe + 1, following.span.start_byte) == following.span.start_byte
      end

      true
    end

    # Common type unions use horizontal trivia around each separator. Check
    # only the gaps between arms so multiline syntax contained within an arm
    # remains independent of the separator grammar.
    def valid_common_type_union_separator_gaps?(children : Array(SyntaxNode)) : Bool
      return false if children.size < 2

      children.each_with_index do |child, index|
        next if index == children.size - 1

        following = children[index + 1]
        return false unless line_terminator_free?(child.span.end_byte, following.span.start_byte)
      end

      true
    end

    # Preserve every source group, including singleton groups around an
    # already-parenthesized Union. The child span excludes both delimiters.
    def valid_grouped_type_layout?(child_span : SourceSpan, node_span : SourceSpan) : Bool
      return false unless node_span.start_byte < child_span.start_byte && child_span.start_byte < child_span.end_byte &&
                          child_span.end_byte < node_span.end_byte &&
                          @revision.byte_at(node_span.start_byte) == '('.ord.to_u8 &&
                          @revision.byte_at(node_span.end_byte - 1) == ')'.ord.to_u8

      skip_complete_syntax_trivia(node_span.start_byte + 1, child_span.start_byte) == child_span.start_byte &&
        skip_complete_syntax_trivia(child_span.end_byte, node_span.end_byte - 1) == node_span.end_byte - 1
    end

    def valid_parameter_default_layout?(wrapper_span : SourceSpan, expression_span : SourceSpan) : Bool
      return false unless wrapper_span.start_byte < expression_span.start_byte &&
                          wrapper_span.end_byte == expression_span.end_byte &&
                          @revision.byte_at(wrapper_span.start_byte) == '='.ord.to_u8 &&
                          horizontal_gap_only?(wrapper_span.start_byte + 1, expression_span.start_byte) &&
                          line_terminator_free?(wrapper_span.start_byte, wrapper_span.end_byte)

      expression_span.start_byte < expression_span.end_byte
    end

    def line_terminator_free?(start : Int64, finish : Int64) : Bool
      return false if start < 0 || start > finish || finish > @revision.byte_size
      cursor = start
      while cursor < finish
        return false if @revision.byte_at(cursor).in?(0x0a_u8, 0x0d_u8)
        cursor += 1
      end
      true
    end

    private def horizontal_gap_only?(start : Int64, finish : Int64) : Bool
      return false if start > finish
      cursor = start
      while cursor < finish
        return false unless @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      true
    end

    def skip_syntax_trivia(start : Int64, finish : Int64) : Int64?
      skip_bounded_trivia(start, finish, allow_semicolon: false, require_complete_comments: false)
    end

    def skip_complete_syntax_trivia(start : Int64, finish : Int64) : Int64?
      skip_bounded_trivia(start, finish, allow_semicolon: false, require_complete_comments: true)
    end

    def skip_control_separators(start : Int64, finish : Int64) : Int64?
      skip_bounded_trivia(start, finish, allow_semicolon: true, require_complete_comments: false)
    end

    def skip_complete_control_separators(start : Int64, finish : Int64) : Int64?
      skip_bounded_trivia(start, finish, allow_semicolon: true, require_complete_comments: true)
    end

    def complete_statement_separator_gap?(start : Int64, finish : Int64) : Bool
      return false unless skip_complete_control_separators(start, finish) == finish

      cursor = start
      while cursor < finish
        return true if @revision.byte_at(cursor).in?(0x0a_u8, ';'.ord.to_u8)
        cursor += 1
      end
      false
    end

    private def skip_bounded_trivia(
      start : Int64,
      finish : Int64,
      allow_semicolon : Bool,
      require_complete_comments : Bool,
    ) : Int64?
      return nil if start > finish
      cursor = start
      while cursor < finish
        byte = @revision.byte_at(cursor)
        case byte
        when 0x20_u8, 0x09_u8, 0x0a_u8
          cursor += 1
        when ';'.ord.to_u8
          return cursor unless allow_semicolon
          cursor += 1
        when 0x0d_u8
          return nil if cursor + 1 >= finish || @revision.byte_at(cursor + 1) != 0x0a_u8
          cursor += 2
        when 0x23_u8
          cursor += 1
          while cursor < finish && @revision.byte_at(cursor) != 0x0a_u8
            cursor += 1
          end
          return nil if require_complete_comments && cursor == finish
        else
          return cursor
        end
      end
      cursor
    end

    def span_matches?(span : SourceSpan, spelling : String) : Bool
      span.end_byte - span.start_byte == spelling.bytesize && span_matches_at?(span.start_byte, spelling)
    end

    def keyword_span_matches?(span : SourceSpan, spelling : String) : Bool
      span.end_byte - span.start_byte == spelling.bytesize && keyword_matches_at?(span.start_byte, spelling)
    end

    def bare_decimal_span_matches?(span : SourceSpan, spelling : String) : Bool
      return false unless span_matches?(span, spelling)

      start = span.start_byte
      finish = span.end_byte
      signed_spelling = !spelling.empty? && spelling.byte_at(0).in?(0x2b_u8, 0x2d_u8)
      if start > 0
        before = @revision.byte_at(start - 1)
        if identifier_boundary_byte?(before)
          # An adjacent signed token may follow a prefix-only keyword such as
          # `else`; reject it after an identifier/keyword that can end an
          # expression, where the sign belongs to binary subtraction.
          return false unless signed_spelling
          return false if expression_ending_before_sign?(start)
        end

        if before == 0x2e_u8
          return false unless start > 1 && @revision.byte_at(start - 2) == 0x2e_u8
        elsif before.in?(0x2b_u8, 0x2d_u8)
          # A signed token owns its sign inside the literal span. Only inspect
          # the preceding operator when the span begins at unsigned digits.
          return false unless signed_spelling || expression_ending_before_sign?(start - 1)
        end
      end

      if finish < @revision.byte_size
        after = @revision.byte_at(finish)
        if after == 0x21_u8 && finish + 1 < @revision.byte_size && @revision.byte_at(finish + 1) == 0x3d_u8
          # `!=` is an operator following the integer, not an integer suffix.
        else
          return false if identifier_part_or_suffix_byte?(after)
        end

        if after == 0x2e_u8
          return false unless finish + 1 < @revision.byte_size
          following = @revision.byte_at(finish + 1)
          return false unless following == 0x2e_u8 || identifier_start_at?(finish + 1)
        end
      end

      true
    end

    def nil_predicate_identifier_extension?(span : SourceSpan) : Bool
      continuation = span.start_byte + "nil?".bytesize
      return false unless span.end_byte >= continuation && span_matches_at?(span.start_byte, "nil?")
      continuation < @revision.byte_size && identifier_boundary_byte?(@revision.byte_at(continuation))
    end

    def keyword_matches_at?(offset : Int64, spelling : String) : Bool
      return false unless span_matches_at?(offset, spelling)

      finish = offset + spelling.bytesize.to_i64
      before_is_identifier_part = offset > 0 && identifier_boundary_byte?(@revision.byte_at(offset - 1))
      after_is_identifier_continuation = finish < @revision.byte_size && identifier_part_or_suffix_byte?(@revision.byte_at(finish))
      !before_is_identifier_part && !after_is_identifier_continuation
    end

    def valid_plain_string_span?(span : SourceSpan, value : String) : Bool
      return false if span.end_byte - span.start_byte != value.bytesize.to_i64 + 2
      return false unless @revision.byte_at(span.start_byte) == '"'.ord.to_u8 &&
                          @revision.byte_at(span.end_byte - 1) == '"'.ord.to_u8

      cursor = span.start_byte + 1
      value.to_slice.each do |byte|
        return false if cursor >= span.end_byte - 1 || @revision.byte_at(cursor) != byte
        return false if byte.in?(0x00_u8, 0x0a_u8, 0x0d_u8, 0x22_u8, 0x5c_u8)
        return false if byte == 0x23_u8 && cursor + 1 < span.end_byte - 1 && @revision.byte_at(cursor + 1) == 0x7b_u8

        cursor += 1
      end
      cursor == span.end_byte - 1
    end

    # Ordinary expression strings use the shared string kernel so escaped
    # delimiters and decoded values are authenticated without widening the
    # stricter require/type-key source rule above.
    def valid_expression_string_span?(span : SourceSpan, value : String) : Bool
      return false if span.start_byte < 0 || span.end_byte - span.start_byte < 2 || span.end_byte > @revision.byte_size
      return false unless @revision.byte_at(span.start_byte) == '"'.ord.to_u8 &&
                          @revision.byte_at(span.end_byte - 1) == '"'.ord.to_u8

      run = LexStringInterpolationKernel.scan_text_run(@revision, (span.start_byte + 1).to_i32)
      return false unless run.boundary.string_close? && run.finish_byte.to_i64 == span.end_byte - 1

      raw = SourceSpan.new(@revision, span.start_byte + 1, span.end_byte - 1)
      decoded = LexStringInterpolationKernel.decode_string_text(@revision, raw)
      decoded.complete? && decoded.value == value
    end

    def valid_interpolated_string_layout?(span : SourceSpan, children : Array(SyntaxNode)) : Bool
      return false if children.empty? || span.end_byte - span.start_byte < 2 ||
                      @revision.byte_at(span.start_byte) != '"'.ord.to_u8 ||
                      @revision.byte_at(span.end_byte - 1) != '"'.ord.to_u8

      cursor = span.start_byte + 1
      close_quote = span.end_byte - 1
      has_expression = false
      children.each_with_index do |piece, index|
        return false unless piece.span.start_byte == cursor && piece.span.end_byte > cursor && piece.span.end_byte <= close_quote

        case piece.kind
        when .string_interpolation_text?
          value = piece.value
          return false unless value && piece.name.nil? && piece.children.empty? &&
                              piece.call_form.nil? && piece.name_span.nil? && !piece.path_is_absolute &&
                              !piece.is_struct && !piece.is_abstract && piece.visibility.nil? &&
                              piece.end_span.nil? && piece.header_span.nil? && piece.integer_literal.nil?

          boundary = if index + 1 < children.size && children[index + 1].kind.string_interpolation_expression?
                       LexStringTextBoundaryKind::InterpolationOpen
                     elsif index + 1 == children.size
                       LexStringTextBoundaryKind::StringClose
                     else
                       return false
                     end
          return false unless valid_string_text_run?(piece.span, value, boundary)
        when .string_interpolation_expression?
          has_expression = true
          return false unless valid_string_interpolation_piece_layout?(piece)
        else
          return false
        end
        cursor = piece.span.end_byte
      end

      has_expression && cursor == close_quote
    end

    def valid_string_interpolation_expression_layout?(node : SyntaxNode, children : Array(SyntaxNode)) : Bool
      opening = node.header_span
      closing = node.end_span
      return false unless children.size == 1 && opening && closing &&
                          node.name.nil? && node.value.nil? && node.integer_literal.nil? &&
                          node.call_form.nil? && node.name_span.nil? && !node.path_is_absolute &&
                          !node.is_struct && !node.is_abstract && node.visibility.nil? &&
                          node.span.start_byte == opening.start_byte && node.span.end_byte == closing.end_byte &&
                          opening.start_byte < opening.end_byte && opening.end_byte <= children.first.span.start_byte &&
                          children.first.span.start_byte < children.first.span.end_byte &&
                          children.first.span.end_byte <= closing.start_byte && closing.start_byte < closing.end_byte &&
                          span_matches?(opening, "#" + "{") && span_matches?(closing, "}") &&
                          skip_complete_syntax_trivia(opening.end_byte, children.first.span.start_byte) == children.first.span.start_byte &&
                          skip_complete_syntax_trivia(children.first.span.end_byte, closing.start_byte) == closing.start_byte

      true
    end

    private def valid_string_interpolation_piece_layout?(node : SyntaxNode) : Bool
      opening = node.header_span
      return false unless opening
      closing = node.end_span
      return false unless closing

      node.span.start_byte == opening.start_byte && node.span.end_byte == closing.end_byte &&
        span_matches?(opening, "#" + "{") && span_matches?(closing, "}")
    end

    private def valid_string_text_run?(
      span : SourceSpan,
      value : String,
      expected_boundary : LexStringTextBoundaryKind,
    ) : Bool
      return false if span.start_byte >= span.end_byte

      run = LexStringInterpolationKernel.scan_text_run(@revision, span.start_byte.to_i32)
      return false unless run.finish_byte.to_i64 == span.end_byte && run.boundary == expected_boundary

      decoded = LexStringInterpolationKernel.decode_string_text(@revision, span)
      decoded.complete? && decoded.value == value
    end

    def valid_string_interpolation_text_source?(span : SourceSpan, value : String) : Bool
      return false if span.start_byte >= span.end_byte

      run = LexStringInterpolationKernel.scan_text_run(@revision, span.start_byte.to_i32)
      return false unless run.finish_byte.to_i64 == span.end_byte &&
                          run.boundary.in?(LexStringTextBoundaryKind::InterpolationOpen, LexStringTextBoundaryKind::StringClose)

      decoded = LexStringInterpolationKernel.decode_string_text(@revision, span)
      decoded.complete? && decoded.value == value
    end

    def valid_named_type_argument_key?(span : SourceSpan, name : String) : Bool
      return false if name.empty? || span.start_byte >= span.end_byte || span.end_byte > @revision.byte_size
      if @revision.byte_at(span.start_byte) == '"'.ord.to_u8
        valid_plain_string_span?(span, name)
      else
        name != "_" && !Lexer::KEYWORDS.includes?(name) && span_matches?(span, name) &&
          (valid_identifier_spelling?(name, allow_suffix: false) || valid_constant_segment_spelling?(name))
      end
    end

    def valid_named_type_argument_layout?(key_span : SourceSpan, value_span : SourceSpan,
                                          node_span : SourceSpan) : Bool
      return false unless node_span.start_byte == key_span.start_byte && node_span.end_byte == value_span.end_byte &&
                          key_span.start_byte < key_span.end_byte && key_span.end_byte < value_span.start_byte

      colon = key_span.end_byte
      return false if colon >= @revision.byte_size
      return false unless @revision.byte_at(colon) == ':'.ord.to_u8
      return false if colon + 1 < @revision.byte_size && @revision.byte_at(colon + 1) == ':'.ord.to_u8

      skip_complete_syntax_trivia(colon + 1, value_span.start_byte) == value_span.start_byte
    end

    def valid_require_span?(span : SourceSpan, value : String) : Bool
      return false unless span_matches_at?(span.start_byte, "require")

      cursor = span.start_byte + "require".bytesize
      while cursor < span.end_byte && @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      string_span = SourceSpan.new(@revision, cursor, span.end_byte)
      valid_plain_string_span?(string_span, value)
    end

    def span_matches_at?(offset : Int64, spelling : String) : Bool
      return false if offset < 0 || offset + spelling.bytesize.to_i64 > @revision.byte_size
      spelling.to_slice.each_with_index.all? do |byte, index|
        @revision.byte_at(offset + index.to_i64) == byte
      end
    end

    private def identifier_boundary_byte?(byte : UInt8) : Bool
      byte >= 0x80_u8 || byte == 0x5f_u8 ||
        (byte >= 0x41_u8 && byte <= 0x5a_u8) ||
        (byte >= 0x61_u8 && byte <= 0x7a_u8) ||
        (byte >= 0x30_u8 && byte <= 0x39_u8)
    end

    private def identifier_part_or_suffix_byte?(byte : UInt8) : Bool
      identifier_boundary_byte?(byte) || byte.in?(0x3f_u8, 0x21_u8)
    end

    private def identifier_start_at?(offset : Int64) : Bool
      return false if offset < 0 || offset >= @revision.byte_size

      first = @revision.byte_at(offset).to_i32
      codepoint = if first < 0x80
                    first
                  elsif first < 0xe0
                    return false if offset + 1 >= @revision.byte_size
                    second = @revision.byte_at(offset + 1).to_i32
                    ((first & 0x1f) << 6) | (second & 0x3f)
                  elsif first < 0xf0
                    return false if offset + 2 >= @revision.byte_size
                    second = @revision.byte_at(offset + 1).to_i32
                    third = @revision.byte_at(offset + 2).to_i32
                    ((first & 0x0f) << 12) | ((second & 0x3f) << 6) | (third & 0x3f)
                  else
                    return false if offset + 3 >= @revision.byte_size
                    second = @revision.byte_at(offset + 1).to_i32
                    third = @revision.byte_at(offset + 2).to_i32
                    fourth = @revision.byte_at(offset + 3).to_i32
                    ((first & 0x07) << 18) | ((second & 0x3f) << 12) | ((third & 0x3f) << 6) | (fourth & 0x3f)
                  end
      (codepoint >= 0x41 && codepoint <= 0x5a) || (codepoint >= 0x61 && codepoint <= 0x7a) || codepoint == 0x5f || codepoint > 0x9f
    end

    private def expression_ending_before_sign?(sign_start : Int64) : Bool
      cursor = sign_start - 1
      while cursor >= 0 && @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor -= 1
      end
      return false if cursor < 0

      byte = @revision.byte_at(cursor)
      if identifier_boundary_byte?(byte)
        token_end = cursor + 1
        token_start = cursor
        while token_start > 0 && identifier_boundary_byte?(@revision.byte_at(token_start - 1))
          token_start -= 1
        end
        token = String.new(@revision.bytes[token_start.to_i32...token_end.to_i32])
        return token.in?("true", "false", "nil", "self", "end") if Lexer::KEYWORDS.includes?(token)
        return true
      end

      byte.in?(0x29_u8, 0x5d_u8, 0x7d_u8, 0x22_u8, 0x27_u8)
    end

    def valid_int64_literal?(value : String?) : Bool
      return false unless value
      return false if value.empty?
      start = value.byte_at(0).in?(0x2b_u8, 0x2d_u8) ? 1 : 0
      return false if start == value.bytesize
      return false if value.byte_at(start) == 0x30_u8 && value.bytesize - start > 1
      return false unless value.byte_slice(start, value.bytesize - start).each_byte.all? { |byte| byte >= 0x30_u8 && byte <= 0x39_u8 }

      !value.to_i64?.nil?
    end

    def hex_uint8_value(spelling : String) : Int64?
      return nil unless spelling.starts_with?("0x") || spelling.starts_with?("0X")
      return nil unless spelling.ends_with?("_u8")

      digits = spelling.byte_slice(2, spelling.bytesize - 5)
      return nil if digits.empty?
      return nil unless digits.each_byte.all? do |byte|
                          (byte >= 0x30_u8 && byte <= 0x39_u8) ||
                          (byte >= 0x41_u8 && byte <= 0x46_u8) ||
                          (byte >= 0x61_u8 && byte <= 0x66_u8)
                        end

      normalized = digits.lstrip('0')
      normalized = "0" if normalized.empty?
      normalized.to_i64?(16)
    end

    def valid_colon_gap?(target : SourceSpan, type : SourceSpan) : Bool
      colon = skip_syntax_trivia(target.end_byte, type.start_byte)
      return false unless colon && colon < type.start_byte && @revision.byte_at(colon) == ':'.ord.to_u8

      skip_syntax_trivia(colon + 1, type.start_byte) == type.start_byte
    end
  end
end
