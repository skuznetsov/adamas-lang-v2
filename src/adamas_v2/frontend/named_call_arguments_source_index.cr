require "set"

module AdamasV2
  # Source-authenticated geometry for one parenthesized method call. Calls are
  # discovered from source delimiters and local spelling, independently of
  # their enclosing tree owner. Tree validators authenticate the resulting
  # source facts against each immutable edge.
  private struct NamedCallArgumentsCallFact
    getter call_span : SourceSpan
    getter call_form : CallForm
    getter receiver_span : SourceSpan?
    getter name_span : SourceSpan
    getter opening_paren_span : SourceSpan
    getter closing_paren_span : SourceSpan
    getter parentheses_span : SourceSpan
    getter trailing_comma : Bool
    getter argument_count : Int32
    getter final_shorthand_marker_span : SourceSpan?

    def initialize(
      @call_span : SourceSpan,
      @call_form : CallForm,
      @receiver_span : SourceSpan?,
      @name_span : SourceSpan,
      @opening_paren_span : SourceSpan,
      @closing_paren_span : SourceSpan,
      @parentheses_span : SourceSpan,
      @trailing_comma : Bool,
      @argument_count : Int32,
      @final_shorthand_marker_span : SourceSpan?,
    )
    end
  end

  # One identifier-key entry in a parenthesized call. argument_index counts
  # positional and named entries; call_child_index additionally accounts for
  # a receiver child; order_index counts named entries in this call.
  private struct NamedCallArgumentsOccurrenceFact
    getter name : String
    getter call_span : SourceSpan
    getter call_form : CallForm
    getter name_span : SourceSpan
    getter colon_span : SourceSpan
    getter argument_span : SourceSpan
    getter value_span : SourceSpan
    getter argument_index : Int32
    getter call_child_index : Int32
    getter order_index : Int32
    getter trailing_comma_after : Bool

    def initialize(
      @name : String,
      @call_span : SourceSpan,
      @call_form : CallForm,
      @name_span : SourceSpan,
      @colon_span : SourceSpan,
      @argument_span : SourceSpan,
      @value_span : SourceSpan,
      @argument_index : Int32,
      @call_child_index : Int32,
      @order_index : Int32,
      @trailing_comma_after : Bool,
    )
    end
  end

  private struct NamedCallArgumentsToken
    getter text : String
    getter start_byte : Int64
    getter end_byte : Int64
    getter identifier : Bool
    getter line_before : Bool

    def initialize(@text : String, @start_byte : Int64, @end_byte : Int64, @identifier : Bool, @line_before : Bool)
    end
  end

  private struct NamedCallArgumentsDoBodyRange
    getter block_start_byte : Int64
    getter body_start_byte : Int64
    getter body_end_byte : Int64
    getter block_end_byte : Int64

    def initialize(
      @block_start_byte : Int64,
      @body_start_byte : Int64,
      @body_end_byte : Int64,
      @block_end_byte : Int64,
    )
    end

    def contains_body_span?(span : SourceSpan) : Bool
      @body_start_byte <= span.start_byte && span.end_byte <= @body_end_byte
    end

    def owns_block_and_body?(block_span : SourceSpan, body_span : SourceSpan) : Bool
      @block_start_byte == block_span.start_byte && @block_end_byte == block_span.end_byte &&
        contains_body_span?(body_span)
    end
  end

  # This source scanner indexes NamedArgument occurrences from bytes and tokens
  # throughout the source. Declaration parameter-list delimiters are classified
  # by their local `def`/`fun`/`macro` spelling; expression calls are not gated
  # by an enclosing owner kind. Exact call geometry and downstream shape and
  # binding validators remain authoritative. Delimiter and literal nesting use
  # explicit arrays rather than a fixed nesting cutoff.
  private class NamedCallArgumentsSourceIndex
    KEYWORDS = {
      "abstract", "alias", "as", "asm", "begin", "break", "case", "class",
      "def", "do", "else", "elsif", "end", "ensure", "enum", "extend",
      "false", "for", "fun", "if", "in", "include", "lib", "macro", "module",
      "next", "nil", "of", "out", "pointerof", "private", "protected", "public",
      "rescue", "return", "select", "self", "struct", "then", "true", "type",
      "typeof", "unless", "until", "when", "while", "with", "yield",
    }
    OPENERS        = {"begin", "case", "class", "def", "enum", "for", "if", "lib", "macro", "module", "select", "struct", "unless", "until", "while"}
    ALWAYS_OPENERS = {"begin", "case", "class", "def", "enum", "lib", "macro", "module", "select", "struct"}
    CLOSING        = {")" => "(", "]" => "[", "}" => "{",
    }
    PAIRS         = {"&&=", "||=", "//=", "<<=", ">>=", "...", "::", "&.", "=>", "==", "!=", ">=", "<=", "&&", "||", "//", "<<", ">>", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", ".."}
    CONTROL_WORDS = {"begin", "break", "case", "def", "do", "else", "elsif", "end", "ensure", "for", "if", "macro", "next", "rescue", "return", "select", "then", "unless", "until", "when", "while", "yield"}
    @revision : SourceRevision
    @tokens : Array(NamedCallArgumentsToken)
    @matching_delimiter : Hash(Int32, Int32)
    @declaration_parameter_openings : Set(Int32)
    @calls : Array(NamedCallArgumentsCallFact)
    @occurrences : Array(NamedCallArgumentsOccurrenceFact)
    @calls_by_span : Hash(Tuple(Int64, Int64), NamedCallArgumentsCallFact)
    @occurrences_by_key : Hash(Int64, NamedCallArgumentsOccurrenceFact)
    @do_body_ranges : Array(NamedCallArgumentsDoBodyRange)
    @expression_start_cache : Hash(Int32, Int32?)
    @interpolation_ranges : Array(Tuple(Int64, Int64))
    @interpolated_keyword_spans : Hash(String, Array(SourceSpan))
    @interpolation_inventory : NamedCallArgumentsInterpolationInventory
    @literal_keyword_inventory_complete : Bool
    @keyword_inventory_complete : Bool
    @complete : Bool

    def initialize(@revision : SourceRevision, _candidate_nodes : Array(SyntaxNode)? = nil)
      @tokens = [] of NamedCallArgumentsToken
      @matching_delimiter = {} of Int32 => Int32
      @declaration_parameter_openings = Set(Int32).new
      @calls = [] of NamedCallArgumentsCallFact
      @occurrences = [] of NamedCallArgumentsOccurrenceFact
      @calls_by_span = {} of Tuple(Int64, Int64) => NamedCallArgumentsCallFact
      @occurrences_by_key = {} of Int64 => NamedCallArgumentsOccurrenceFact
      @do_body_ranges = [] of NamedCallArgumentsDoBodyRange
      @expression_start_cache = {} of Int32 => Int32?
      @interpolation_ranges = [] of Tuple(Int64, Int64)
      @interpolated_keyword_spans = {} of String => Array(SourceSpan)
      @interpolation_inventory = NamedCallArgumentsInterpolationInventory.new(@revision)
      @literal_keyword_inventory_complete = @revision.valid_utf8?
      @keyword_inventory_complete = @revision.valid_utf8?
      @complete = @revision.valid_utf8?
      return unless @complete

      lex_source
      # Preserve lexical coverage independently from later delimiter pairing,
      # method discovery, and call discovery. Source-closure consumers need
      # complete keyword facts even when those unrelated indexes are partial.
      @keyword_inventory_complete = @complete && @literal_keyword_inventory_complete
      if @keyword_inventory_complete
        fact = @interpolation_inventory.keyword_spans(@interpolation_ranges, ["begin", "ensure", "yield"])
        {"begin", "ensure", "yield"}.each do |spelling|
          @interpolated_keyword_spans[spelling] = fact.spans_for(spelling)
        end
        @keyword_inventory_complete = fact.complete
      end
      pair_delimiters if @complete
      return unless @complete

      discover_do_body_ranges
      return unless @complete
      discover_declaration_parameter_openings
      discover_calls
      @calls.sort_by!(&.call_span.start_byte)
      @occurrences.sort_by!(&.name_span.start_byte)
    end

    def complete? : Bool
      @complete
    end

    # Returns source spans for the requested context keyword from the existing
    # literal/comment-aware token inventory. An incomplete inventory is
    # represented by nil so callers cannot confuse an unfinished scan with an
    # empty keyword set. Completeness here covers the lexical pass only;
    # downstream delimiter and call indexing may remain incomplete without
    # invalidating the observed keyword inventory.
    def keyword_spans(spelling : String) : Array(SourceSpan)?
      return nil unless @keyword_inventory_complete && KEYWORDS.includes?(spelling)

      spans = [] of SourceSpan
      @tokens.each_with_index do |token, index|
        next unless keyword_token?(@tokens, index.to_i32, spelling)

        spans << token_span(index.to_i32)
      end
      if interpolated = @interpolated_keyword_spans[spelling]?
        spans.concat(interpolated)
      end
      spans.sort_by!(&.start_byte)
      spans
    end

    def calls : Array(NamedCallArgumentsCallFact)
      @calls.dup
    end

    def occurrences : Array(NamedCallArgumentsOccurrenceFact)
      @occurrences.dup
    end

    def call_at(call_start_byte : Int64, call_end_byte : Int64) : NamedCallArgumentsCallFact?
      @calls_by_span[{call_start_byte, call_end_byte}]?
    end

    def occurrence_at(name_start_byte : Int64) : NamedCallArgumentsOccurrenceFact?
      @occurrences_by_key[name_start_byte]?
    end

    def do_block_owns_body_span?(block_span : SourceSpan, body_span : SourceSpan) : Bool
      @do_body_ranges.any? { |range| range.owns_block_and_body?(block_span, body_span) }
    end

    # This extent check prevents a source-authentic call subtree from being
    # rerooted while significant source remains outside it. It is deliberately
    # not a completeness proof or a grammar/owner admission rule; individual
    # validators continue to authenticate represented nodes and edges.
    def covers_significant_source_extent?(span : SourceSpan) : Bool
      span.validate_for!(@revision)
      first = @tokens.find { |token| token.text != ";" }
      last = @tokens.reverse_each.find { |token| token.text != ";" }
      return true unless first && last

      first.start_byte >= span.start_byte && last.end_byte <= span.end_byte
    end

    private def lex_source : Nil
      bytes = @revision.bytes
      cursor = 0_i64
      line_before = true

      while cursor < bytes.size
        byte = bytes[cursor.to_i32]
        if byte.in?(0x20_u8, 0x09_u8, 0x0c_u8)
          cursor += 1
          next
        elsif byte.in?(0x0a_u8, 0x0d_u8)
          cursor = consume_newline(bytes, cursor)
          line_before = true
          next
        elsif byte == 0x23_u8
          cursor = skip_comment(bytes, cursor)
          next
        end

        start = cursor
        text = ""
        identifier = false
        if byte == 0x22_u8
          cursor = skip_quoted(bytes, cursor, byte)
          text = "<literal>"
        elsif byte == 0x27_u8
          cursor = skip_character(bytes, cursor)
          text = "<literal>"
        elsif byte == 0x25_u8 && !can_end_expression?(@tokens.last?)
          if literal = skip_percent_literal(bytes, cursor)
            cursor = literal[0]
            @complete = false unless literal[1]
            fact = @interpolation_inventory.scan_percent(start)
            if fact.complete && fact.finish_byte == cursor
              @interpolation_ranges.concat(fact.interpolation_ranges)
            else
              @literal_keyword_inventory_complete = false
            end
            text = "<literal>"
          else
            cursor += 1
            text = "%"
          end
        elsif byte == 0x2f_u8 && !pair_at?(bytes, cursor, "//") && !can_end_expression?(@tokens.last?)
          if ending = skip_regex(bytes, cursor)
            cursor = ending
            fact = @interpolation_inventory.scan_regex(start)
            if fact.complete && fact.finish_byte == cursor
              @interpolation_ranges.concat(fact.interpolation_ranges)
            else
              @literal_keyword_inventory_complete = false
            end
            text = "<literal>"
          else
            @complete = false
            cursor += 1
            text = "/"
          end
        elsif byte == 0x40_u8 || byte == 0x24_u8
          cursor = skip_variable(bytes, cursor)
          text = "<literal>"
        elsif identifier_start_byte?(byte)
          cursor = skip_identifier(bytes, cursor)
          text = String.new(bytes[start.to_i32...cursor.to_i32])
          identifier = true
        elsif byte.in?(0x30_u8..0x39_u8)
          cursor = skip_number(bytes, cursor)
          text = "<literal>"
        else
          if pair = pair_token(bytes, cursor)
            text = pair
            cursor += pair.bytesize
          else
            width = codepoint_width(bytes, cursor.to_i32)
            text = String.new(bytes[cursor.to_i32...(cursor + width).to_i32])
            cursor += width
          end
        end

        @tokens << NamedCallArgumentsToken.new(text, start, cursor, identifier, line_before)
        # A valid UTF-8 source has at least one byte per emitted token.
        raise ArgumentError.new("named-call source token bound exceeded") if @tokens.size.to_i64 > @revision.byte_size
        line_before = false
      end
    end

    private def pair_delimiters : Nil
      stack = [] of Tuple(String, Int32)
      @tokens.each_with_index do |token, index|
        if token.text.in?("(", "[", "{")
          stack << {token.text, index.to_i32}
        elsif expected_open = CLOSING[token.text]?
          opening = stack.pop?
          unless opening && opening[0] == expected_open
            @complete = false
            return
          end
          @matching_delimiter[opening[1]] = index.to_i32
          @matching_delimiter[index.to_i32] = opening[1]
        end
      end
      @complete = false unless stack.empty?
    end

    private def discover_do_body_ranges : Nil
      scopes = [] of Tuple(String, Int32)
      @tokens.each_with_index do |token, index|
        token_index = index.to_i32
        next unless scope_keyword_at?(token_index)

        if token.text == "end"
          scope = scopes.pop?
          unless scope
            @complete = false
            return
          end
          next unless scope[0] == "do"

          opening = @tokens[scope[1]]
          @do_body_ranges << NamedCallArgumentsDoBodyRange.new(
            opening.start_byte,
            opening.end_byte,
            token.start_byte,
            token.end_byte
          )
        elsif token.text == "do"
          scopes << {token.text, token_index}
        elsif token.text == "fun"
          # A top-level `fun` has a body closed by `end`. A `fun` nested in a
          # `lib` is only a declaration and does not add another block scope.
          scopes << {token.text, token_index} unless scopes.any? { |scope| scope[0] == "lib" }
        elsif token.text.in?(OPENERS) && !abstract_method_declaration?(token_index) &&
              (ALWAYS_OPENERS.includes?(token.text) || control_opener?(token_index))
          scopes << {token.text, token_index}
        end
      end
      @complete = false unless scopes.empty?
    end

    private def scope_keyword_at?(index : Int32) : Bool
      token = @tokens[index]?
      return false unless token && token.identifier && KEYWORDS.includes?(token.text)
      return false unless keyword_token?(@tokens, index, token.text)
      following = @tokens[index + 1]?
      !(following && following.text == ":" && token.end_byte == following.start_byte)
    end

    private def abstract_method_declaration?(index : Int32) : Bool
      token = @tokens[index]?
      return false unless token && token.text == "def"
      return false if index == 0

      previous = @tokens[index - 1]?
      return false unless previous

      previous.text == "abstract"
    end

    private def control_opener?(index : Int32) : Bool
      previous = @tokens[index - 1]?.try(&.text)
      return true unless previous
      return true if @tokens[index].line_before || previous.in?(";", "then", "else", "elsif", "begin", "do", "(", "[", "{", ",", "=", "=>", "yield", "&&", "||", "?")
      # A same-line value-less return before `if` or `unless` is a postfix
      # modifier, not a new block opener. A line break or explicit separator
      # still takes the opener path above.
      return false if @tokens[index].text.in?("if", "unless") && previous.in?("break", "next", "true", "false", "nil", "self", "return")
      !token_can_end_expression?(@tokens[index - 1])
    end

    private def discover_declaration_parameter_openings : Nil
      @tokens.each_with_index do |token, index|
        next unless token.text.in?("def", "fun", "macro")
        next if member_token?(index.to_i32)

        name_index = index + 1
        if @tokens[name_index]?.try(&.identifier) && @tokens[name_index + 1]?.try(&.text) == "." &&
           @tokens[name_index + 2]?.try(&.identifier)
          name_index += 2
        end
        name = @tokens[name_index]?
        next unless name && name.identifier
        opening_index = name_index + 1
        opening = @tokens[opening_index]?
        next unless opening && opening.text == "(" &&
                    horizontal_source_gap?(name.end_byte, opening.start_byte)

        @declaration_parameter_openings << opening_index.to_i32
      end
    end

    private def horizontal_source_gap?(start_byte : Int64, end_byte : Int64) : Bool
      return false if start_byte > end_byte
      cursor = start_byte
      while cursor < end_byte
        return false unless @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      true
    end

    private def discover_calls : Nil
      @tokens.each_with_index do |token, index|
        next unless token.text == "("
        next if @declaration_parameter_openings.includes?(index.to_i32)
        close_index = @matching_delimiter[index.to_i32]?
        next unless close_index
        name_index = index - 1
        next unless name_index >= 0 && call_name_token?(name_index.to_i32)

        receiver_dot_index = name_index - 1
        receiver = nil.as(SourceSpan?)
        call_form = CallForm::ParenthesizedDirect
        call_start = @tokens[name_index].start_byte
        if receiver_dot_index >= 0 && @tokens[receiver_dot_index].text.in?(".", "&.")
          if @tokens[receiver_dot_index].text == "&." && !can_be_receiver_expression_end?(@tokens[receiver_dot_index - 1]?)
            dot_start = @tokens[receiver_dot_index].start_byte + 1
            receiver = SourceSpan.new(@revision, dot_start, dot_start)
            call_start = dot_start
          else
            receiver_start_index = expression_start_at(receiver_dot_index - 1)
            next unless receiver_start_index
            receiver_start_token = @tokens[receiver_start_index.not_nil!]
            receiver_start = receiver_start_token.start_byte
            receiver_start += 1 if receiver_start_token.text == "&."
            receiver_end = @tokens[receiver_dot_index - 1].end_byte
            next unless receiver_start <= receiver_end
            receiver = SourceSpan.new(@revision, receiver_start, receiver_end)
            call_start = receiver_start
          end
          call_form = CallForm::ReceiverParenthesized
        end

        opening_span = token_span(index.to_i32)
        closing_span = token_span(close_index.not_nil!)
        call_end = closing_span.end_byte
        call_span = SourceSpan.new(@revision, call_start, call_end)
        name_span = token_span(name_index.to_i32)
        trailing_comma = trailing_comma_before?(close_index.not_nil!, index.to_i32)
        argument_count = count_call_arguments(index.to_i32, close_index.not_nil!)
        next unless @complete
        call_fact = NamedCallArgumentsCallFact.new(
          call_span,
          call_form,
          receiver,
          name_span,
          opening_span,
          closing_span,
          SourceSpan.new(@revision, opening_span.start_byte, closing_span.end_byte),
          trailing_comma,
          argument_count,
          final_shorthand_marker_span(index.to_i32, close_index.not_nil!)
        )
        argument_facts = scan_call_arguments(index.to_i32, close_index.not_nil!, call_span, call_form, receiver.nil? ? 0 : 1)
        @calls << call_fact
        @calls_by_span[{call_start, call_end}] = call_fact
        argument_facts.each { |fact| add_occurrence(fact) }
      end
    end

    private def scan_call_arguments(
      opening_index : Int32,
      closing_index : Int32,
      call_span : SourceSpan,
      call_form : CallForm,
      receiver_child_offset : Int32,
    ) : Array(NamedCallArgumentsOccurrenceFact)
      result = [] of NamedCallArgumentsOccurrenceFact
      return result if opening_index + 1 >= closing_index

      segment_start = opening_index + 1
      argument_index = 0_i32
      named_order = 0_i32
      cursor = segment_start
      while cursor < closing_index
        token = @tokens[cursor]
        if token.text.in?("(", "[", "{")
          nested_close = @matching_delimiter[cursor.to_i32]?
          unless nested_close
            @complete = false
            return result
          end
          cursor = nested_close.not_nil! + 1
          next
        end
        if token.text == ","
          append_named_segment(
            result,
            segment_start,
            cursor.to_i32,
            argument_index,
            named_order,
            call_span,
            call_form,
            receiver_child_offset,
            cursor + 1 == closing_index
          )
          if result.size > named_order
            named_order += 1
          end
          argument_index += 1
          segment_start = cursor + 1
        end
        cursor += 1
      end

      if segment_start < closing_index
        append_named_segment(result, segment_start, closing_index, argument_index, named_order, call_span, call_form, receiver_child_offset, false)
      end
      result
    end

    private def count_call_arguments(opening_index : Int32, closing_index : Int32) : Int32
      return 0 if opening_index + 1 >= closing_index

      count = 0_i32
      segment_start = opening_index + 1
      cursor = segment_start
      last_was_comma = false
      while cursor < closing_index
        token = @tokens[cursor]
        if token.text.in?("(", "[", "{")
          nested_close = @matching_delimiter[cursor.to_i32]?
          unless nested_close
            @complete = false
            return count
          end
          cursor = nested_close.not_nil! + 1
          next
        end
        if token.text == ","
          if segment_start == cursor
            @complete = false
            return count
          end
          count += 1
          segment_start = cursor + 1
          last_was_comma = true
        else
          last_was_comma = false
        end
        cursor += 1
      end

      if segment_start < closing_index
        count += 1
      elsif !last_was_comma
        @complete = false
      end
      count
    end

    # A named-argument call may have one final shorthand block after its
    # contiguous named suffix. Record only a top-level final segment whose
    # first token is the lexed adjacent `&.` pair. The ShorthandBlock owner
    # validator independently checks the block body and placeholder edge.
    private def final_shorthand_marker_span(opening_index : Int32, closing_index : Int32) : SourceSpan?
      return nil if opening_index + 1 >= closing_index

      segment_start = opening_index + 1
      cursor = segment_start
      while cursor < closing_index
        token = @tokens[cursor]
        if token.text.in?("(", "[", "{")
          nested_close = @matching_delimiter[cursor.to_i32]?
          return nil unless nested_close
          cursor = nested_close.not_nil! + 1
          next
        elsif token.text == ","
          return nil if cursor == segment_start
          segment_start = cursor + 1
        end
        cursor += 1
      end

      while segment_start < closing_index && @tokens[segment_start].text == "<newline>"
        segment_start += 1
      end
      return nil unless segment_start + 1 < closing_index
      marker = @tokens[segment_start]?
      return nil unless marker && marker.text == "&."

      token_span(segment_start.to_i32)
    end

    private def append_named_segment(
      result : Array(NamedCallArgumentsOccurrenceFact),
      segment_start : Int32,
      segment_end : Int32,
      argument_index : Int32,
      named_order : Int32,
      call_span : SourceSpan,
      call_form : CallForm,
      receiver_child_offset : Int32,
      trailing_comma_after : Bool,
    ) : Nil
      return if segment_start >= segment_end
      key = @tokens[segment_start]?
      colon = @tokens[segment_start + 1]?
      return unless key && key.identifier && colon && colon.text == ":"

      value_start_index = segment_start + 2
      value_start = value_start_index < segment_end ? @tokens[value_start_index].start_byte : colon.end_byte
      value_end = segment_end > value_start_index ? @tokens[segment_end - 1].end_byte : value_start
      argument_end = segment_end > value_start_index ? value_end : colon.end_byte
      argument_span = SourceSpan.new(@revision, key.start_byte, argument_end)
      result << NamedCallArgumentsOccurrenceFact.new(
        key.text,
        call_span,
        call_form,
        token_span(segment_start),
        token_span(segment_start + 1),
        argument_span,
        SourceSpan.new(@revision, value_start, value_end),
        argument_index,
        argument_index + receiver_child_offset,
        named_order,
        trailing_comma_after
      )
    end

    private def add_occurrence(fact : NamedCallArgumentsOccurrenceFact) : Nil
      @occurrences << fact
      @occurrences_by_key[fact.name_span.start_byte] = fact
    end

    private def trailing_comma_before?(closing_index : Int32, opening_index : Int32) : Bool
      previous = closing_index - 1
      while previous > opening_index && @tokens[previous].text.in?("<newline>")
        previous -= 1
      end
      previous > opening_index && @tokens[previous].text == ","
    end

    private def call_name_token?(index : Int32) : Bool
      token = @tokens[index]
      return false unless token.identifier
      # `::` is a constant/path separator, not an implicit-call boundary.
      # In particular, do not manufacture a direct `run(...)` call from the
      # suffix of `receiver::run(...)` in this source-only index.
      return false if index > 0 && @tokens[index - 1].text == "::"
      return true if index > 0 && @tokens[index - 1].text.in?(".", "&.")
      !CONTROL_WORDS.includes?(token.text)
    end

    private def member_token?(index : Int32) : Bool
      index > 0 && @tokens[index - 1].text.in?(".", "&.", "::")
    end

    private def definition_name_token?(index : Int32) : Bool
      index > 0 && @tokens[index - 1].text == "def"
    end

    private def expression_start_at(index : Int32) : Int32?
      return nil if index < 0 || index >= @tokens.size
      cursor = index
      path = [] of Int32
      loop do
        if @expression_start_cache.has_key?(cursor)
          return remember_expression_start(path, @expression_start_cache[cursor])
        end
        path << cursor

        token = @tokens[cursor]
        if token.text.in?(")", "]", "}")
          opening = @matching_delimiter[cursor]?
          return remember_expression_start(path, nil) unless opening
          opening_index = opening.not_nil!
          if token.text == ")" && opening_index > 0 && @tokens[opening_index - 1].identifier
            cursor = opening_index - 1
            next
          elsif token.text == "]" && opening_index > 0 && expression_atom_or_close?(@tokens[opening_index - 1])
            cursor = opening_index - 1
            next
          end
          return remember_expression_start(path, opening_index)
        end

        return remember_expression_start(path, nil) if token.text.in?(",", ";", "=", "=>", "+", "-", "*", "/", "//", "&&", "||")
        if cursor >= 1 && @tokens[cursor - 1].text == "&." &&
           !can_be_receiver_expression_end?(@tokens[cursor - 2]?)
          return remember_expression_start(path, cursor - 1)
        end
        if cursor >= 2 && @tokens[cursor - 1].text.in?(".", "&.", "::")
          cursor -= 2
          return remember_expression_start(path, nil) if cursor < 0
          next
        end
        return remember_expression_start(path, cursor) if token.identifier || token.text == "<literal>"
        return remember_expression_start(path, cursor) if token.text == "!" || token.text == "?"
        return remember_expression_start(path, nil)
      end
    end

    private def can_be_receiver_expression_end?(token : NamedCallArgumentsToken?) : Bool
      return false unless token
      token.text == "<literal>" || token.text.in?(")", "]", "}", "self", "true", "false", "nil") ||
        (token.identifier && !CONTROL_WORDS.includes?(token.text))
    end

    private def remember_expression_start(path : Array(Int32), result : Int32?) : Int32?
      path.each { |index| @expression_start_cache[index] = result }
      result
    end

    private def expression_atom_or_close?(token : NamedCallArgumentsToken) : Bool
      token.identifier || token.text == "<literal>" || token.text.in?(")", "]", "}")
    end

    private def token_span(index : Int32) : SourceSpan
      token = @tokens[index]
      SourceSpan.new(@revision, token.start_byte, token.end_byte)
    end

    private def token_can_end_expression?(token : NamedCallArgumentsToken) : Bool
      return true if token.text == "<literal>" || token.text.in?(")", "]", "}", "end")
      token.identifier && !KEYWORDS.includes?(token.text)
    end

    private def can_end_expression?(token : NamedCallArgumentsToken?) : Bool
      return false unless token
      token_can_end_expression?(token)
    end

    private def skip_comment(bytes : Bytes, start : Int64) : Int64
      cursor = start
      # Match LexScanEngine: CR is comment content; only LF ends a comment.
      # NUL returns to the token loop so its lexical invalidity is not hidden.
      while cursor < bytes.size && !bytes[cursor.to_i32].in?(0x0a_u8, 0x00_u8)
        cursor += codepoint_width(bytes, cursor.to_i32)
      end
      cursor
    end

    private def skip_quoted(bytes : Bytes, start : Int64, quote : UInt8) : Int64
      fact = @interpolation_inventory.scan_quoted(start, quote)
      if fact.complete
        @interpolation_ranges.concat(fact.interpolation_ranges)
      else
        # Preserve the pre-existing call-index contract for malformed quoted
        # input while separately marking the new lexical keyword inventory
        # incomplete.
        @complete = false
        @literal_keyword_inventory_complete = false
      end
      fact.finish_byte
    end

    private def keyword_token?(tokens : Array(NamedCallArgumentsToken), index : Int32, spelling : String) : Bool
      token = tokens[index]?
      return false unless token && token.identifier && token.text == spelling
      return false if index > 0 && tokens[index - 1].text.in?(".", "&.", "::")
      if index > 0 && tokens[index - 1].text == "def"
        def_index = index - 1
        # The spelling `def` can itself be a contextual receiver member or
        # symbol name. Only suppress the following identifier when this token
        # was a declaration keyword, not when it is selected by `receiver.def`
        # or immediately follows a symbol colon as in `:def`.
        declaration_keyword = def_index == 0
        if def_index > 0
          previous = tokens[def_index - 1]
          symbol_name = previous.text == ":" && previous.end_byte == tokens[def_index].start_byte
          declaration_keyword = !previous.text.in?(".", "&.", "::") && !symbol_name
        end
        return false if declaration_keyword
      end
      return false if index > 0 && tokens[index - 1].text == ":" && tokens[index - 1].end_byte == token.start_byte
      true
    end

    private def skip_character(bytes : Bytes, start : Int64) : Int64
      if start <= Int32::MAX.to_i64
        if CharacterLiteralSourceShape.deferred_escape?(bytes, start.to_i32)
          @complete = false
          return bytes.size.to_i64
        end
        if literal = CharacterLiteralSourceShape.read(bytes, start.to_i32)
          return literal.finish_byte.to_i64
        end
        finish = CharacterLiteralSourceShape.malformed_finish_byte(bytes, start.to_i32).to_i64
        @complete = false if finish <= start + 1 || bytes[(finish - 1).to_i32] != 0x27_u8
        return finish
      end
      @complete = false
      bytes.size.to_i64
    end

    private def skip_percent_literal(bytes : Bytes, start : Int64) : Tuple(Int64, Bool)?
      cursor = start + 1
      has_type = false
      if cursor < bytes.size && bytes[cursor.to_i32].in?(0x71_u8, 0x51_u8, 0x77_u8, 0x57_u8, 0x69_u8, 0x49_u8, 0x78_u8, 0x72_u8)
        cursor += 1
        has_type = true
      end
      return has_type ? {bytes.size.to_i64, false} : nil if cursor >= bytes.size
      opener = bytes[cursor.to_i32]
      return has_type ? {cursor, false} : nil if opener.in?(0x20_u8, 0x09_u8, 0x0a_u8, 0x0d_u8) || identifier_part_byte?(opener)
      closer = case opener
               when 0x28_u8 then 0x29_u8
               when 0x5b_u8 then 0x5d_u8
               when 0x7b_u8 then 0x7d_u8
               when 0x3c_u8 then 0x3e_u8
               else              opener
               end
      depth = 1_i32
      cursor += 1
      while cursor < bytes.size
        byte = bytes[cursor.to_i32]
        if byte == 0x5c_u8
          cursor += 2
          next
        elsif opener != closer && byte == opener
          depth += 1
        elsif byte == closer
          depth -= 1
          return {cursor + 1, true} if depth == 0
        end
        cursor += 1
      end
      {bytes.size.to_i64, false}
    end

    private def skip_regex(bytes : Bytes, start : Int64) : Int64?
      cursor = start + 1
      in_class = false
      while cursor < bytes.size
        byte = bytes[cursor.to_i32]
        if byte == 0x5c_u8
          cursor += 2
          next
        elsif byte == 0x5b_u8
          in_class = true
        elsif byte == 0x5d_u8
          in_class = false
        elsif byte == 0x2f_u8 && !in_class
          cursor += 1
          while cursor < bytes.size && bytes[cursor.to_i32].in?(0x69_u8, 0x6d_u8, 0x78_u8)
            cursor += 1
          end
          return cursor
        end
        cursor += 1
      end
      nil
    end

    private def skip_variable(bytes : Bytes, start : Int64) : Int64
      cursor = start + 1
      cursor += 1 if bytes[start.to_i32] == 0x40_u8 && cursor < bytes.size && bytes[cursor.to_i32] == 0x40_u8
      return cursor unless cursor < bytes.size && identifier_start_byte?(bytes[cursor.to_i32])
      skip_identifier(bytes, cursor)
    end

    private def skip_identifier(bytes : Bytes, start : Int64) : Int64
      cursor = start + codepoint_width(bytes, start.to_i32)
      while cursor < bytes.size && identifier_part_byte?(bytes[cursor.to_i32])
        cursor += codepoint_width(bytes, cursor.to_i32)
      end
      if cursor < bytes.size && bytes[cursor.to_i32].in?(0x3f_u8, 0x21_u8) &&
         !(bytes[cursor.to_i32] == 0x21_u8 && cursor + 1 < bytes.size && bytes[(cursor + 1).to_i32] == 0x3d_u8)
        cursor += 1
      end
      cursor
    end

    private def skip_number(bytes : Bytes, start : Int64) : Int64
      cursor = start
      while cursor < bytes.size
        byte = bytes[cursor.to_i32]
        # Integer suffixes and radix spellings are contiguous identifier-part
        # bytes. A dot starts a member access; consuming it here hides numeric
        # receivers such as `1.configure(key: 1)` from the independent index.
        break unless identifier_part_byte?(byte)
        cursor += byte >= 0x80_u8 ? codepoint_width(bytes, cursor.to_i32) : 1_i64
      end
      cursor
    end

    private def consume_newline(bytes : Bytes, start : Int64) : Int64
      bytes[start.to_i32] == 0x0d_u8 && start + 1 < bytes.size && bytes[(start + 1).to_i32] == 0x0a_u8 ? start + 2 : start + 1
    end

    private def pair_token(bytes : Bytes, start : Int64) : String?
      PAIRS.each do |candidate|
        return candidate if pair_at?(bytes, start, candidate)
      end
      nil
    end

    private def pair_at?(bytes : Bytes, start : Int64, value : String) : Bool
      return false if start + value.bytesize > bytes.size
      value.bytes.each_with_index.all? { |byte, offset| bytes[(start + offset).to_i32] == byte }
    end

    private def identifier_start_byte?(byte : UInt8) : Bool
      byte == 0x5f_u8 || byte.in?(0x41_u8..0x5a_u8) || byte.in?(0x61_u8..0x7a_u8) || byte >= 0x80_u8
    end

    private def identifier_part_byte?(byte : UInt8) : Bool
      identifier_start_byte?(byte) || byte.in?(0x30_u8..0x39_u8)
    end

    private def codepoint_width(bytes : Bytes, offset : Int32) : Int64
      first = bytes[offset]
      first < 0x80_u8 ? 1_i64 : first < 0xe0_u8 ? 2_i64 : first < 0xf0_u8 ? 3_i64 : 4_i64
    end
  end
end
