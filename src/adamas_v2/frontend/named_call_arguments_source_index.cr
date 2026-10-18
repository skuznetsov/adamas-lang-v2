require "set"

module AdamasV2
  # Source-authenticated geometry for one parenthesized method call. Calls in
  # method bodies are discovered lexically; bounded Begin/rescue and nominal
  # assignment routes provide narrowly authenticated candidate spans.
  # Candidates only narrow discovery: call and argument facts are rebuilt from
  # source bytes, and owner validators decide whether a fact is admitted.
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

  private struct NamedCallArgumentsMethodRange
    getter start_byte : Int64
    getter end_byte : Int64

    def initialize(@start_byte : Int64, @end_byte : Int64)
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

  # This source scanner indexes NamedArgument occurrences from bytes and tokens.
  # Its candidates include direct BeginRescue calls, nominal-assignment Path
  # calls, and calls in the bounded Proc-body expression family. Candidates
  # only guide discovery; exact call geometry and downstream owner validators
  # remain authoritative. Delimiter and literal nesting use explicit arrays
  # rather than a fixed nesting cutoff.
  private class NamedCallArgumentsSourceIndex
    KEYWORDS = {
      "abstract", "alias", "as", "asm", "begin", "break", "case", "class",
      "def", "do", "else", "elsif", "end", "ensure", "enum", "extend",
      "false", "for", "fun", "if", "in", "include", "lib", "macro", "module",
      "next", "nil", "of", "out", "pointerof", "private", "protected", "public",
      "rescue", "return", "select", "self", "struct", "then", "true", "type",
      "typeof", "unless", "until", "when", "while", "with", "yield",
    }
    OPENERS        = {"begin", "case", "class", "def", "enum", "for", "fun", "if", "lib", "macro", "module", "select", "struct", "unless", "until", "while"}
    ALWAYS_OPENERS = {"begin", "case", "class", "def", "enum", "fun", "lib", "macro", "module", "select", "struct"}
    CLOSING        = {")" => "(", "]" => "[", "}" => "{",
    }
    PAIRS         = {"&&=", "||=", "//=", "<<=", ">>=", "...", "::", "&.", "=>", "==", "!=", ">=", "<=", "&&", "||", "//", "<<", ">>", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", ".."}
    CONTROL_WORDS = {"begin", "break", "case", "def", "do", "else", "elsif", "end", "ensure", "for", "if", "macro", "next", "rescue", "return", "select", "then", "unless", "until", "when", "while", "yield"}
    @revision : SourceRevision
    @protected_call_spans : Set(Tuple(Int64, Int64))
    @protected_call_ends : Set(Int64)
    @nominal_assignment_call_spans : Set(Tuple(Int64, Int64))
    @nominal_assignment_call_ends : Set(Int64)
    @proc_body_call_spans : Set(Tuple(Int64, Int64))
    @proc_body_call_ends : Set(Int64)
    @tokens : Array(NamedCallArgumentsToken)
    @matching_delimiter : Hash(Int32, Int32)
    @calls : Array(NamedCallArgumentsCallFact)
    @occurrences : Array(NamedCallArgumentsOccurrenceFact)
    @calls_by_span : Hash(Tuple(Int64, Int64), NamedCallArgumentsCallFact)
    @occurrences_by_key : Hash(Int64, NamedCallArgumentsOccurrenceFact)
    @do_body_ranges : Array(NamedCallArgumentsDoBodyRange)
    @expression_start_cache : Hash(Int32, Int32?)
    @inline_body_ends : Hash(Int32, Int32)
    @interpolation_ranges : Array(Tuple(Int64, Int64))
    @interpolated_keyword_spans : Hash(String, Array(SourceSpan))
    @interpolation_inventory : NamedCallArgumentsInterpolationInventory
    @literal_keyword_inventory_complete : Bool
    @keyword_inventory_complete : Bool
    @complete : Bool

    def initialize(@revision : SourceRevision, candidate_nodes : Array(SyntaxNode)? = nil)
      @protected_call_spans = Set(Tuple(Int64, Int64)).new
      @protected_call_ends = Set(Int64).new
      @nominal_assignment_call_spans = Set(Tuple(Int64, Int64)).new
      @nominal_assignment_call_ends = Set(Int64).new
      @proc_body_call_spans = Set(Tuple(Int64, Int64)).new
      @proc_body_call_ends = Set(Int64).new
      @tokens = [] of NamedCallArgumentsToken
      @matching_delimiter = {} of Int32 => Int32
      @calls = [] of NamedCallArgumentsCallFact
      @occurrences = [] of NamedCallArgumentsOccurrenceFact
      @calls_by_span = {} of Tuple(Int64, Int64) => NamedCallArgumentsCallFact
      @occurrences_by_key = {} of Int64 => NamedCallArgumentsOccurrenceFact
      @do_body_ranges = [] of NamedCallArgumentsDoBodyRange
      @expression_start_cache = {} of Int32 => Int32?
      @inline_body_ends = {} of Int32 => Int32
      @interpolation_ranges = [] of Tuple(Int64, Int64)
      @interpolated_keyword_spans = {} of String => Array(SourceSpan)
      @interpolation_inventory = NamedCallArgumentsInterpolationInventory.new(@revision)
      @literal_keyword_inventory_complete = @revision.valid_utf8?
      @keyword_inventory_complete = @revision.valid_utf8?
      @complete = @revision.valid_utf8?
      if nodes = candidate_nodes
        collect_protected_call_candidates(nodes)
        collect_owner_call_candidates(nodes)
      end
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

      method_ranges = discover_method_bodies
      return unless @complete

      discover_do_body_ranges

      discover_calls(method_ranges)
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

    # Source provenance for the attached-block named-call route. This remains
    # independent of candidate ancestry so pruning a Block cannot turn a
    # callback-owned call into an ordinary MethodBody expression.
    def inside_do_body?(span : SourceSpan) : Bool
      @do_body_ranges.any? do |range|
        range.contains_body_span?(span)
      end
    end

    def do_block_owns_body_span?(block_span : SourceSpan, body_span : SourceSpan) : Bool
      @do_body_ranges.any? { |range| range.owns_block_and_body?(block_span, body_span) }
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

    private def discover_method_bodies : Array(NamedCallArgumentsMethodRange)
      ranges = [] of NamedCallArgumentsMethodRange
      @tokens.each_with_index do |token, index|
        next unless token.text == "def" && !member_token?(index.to_i32)

        next if index > 0 && @tokens[index - 1].text == "abstract"
        body_start = method_body_start(index.to_i32)
        unless body_start
          @complete = false
          return ranges
        end

        finish_index = method_body_end(body_start.not_nil!)
        unless finish_index
          @complete = false
          return ranges
        end
        if expected_end = @inline_body_ends[body_start.not_nil!]?
          unless finish_index.not_nil! == expected_end
            @complete = false
            return ranges
          end
        end

        first = body_start.not_nil!
        last = finish_index.not_nil!
        if first < last
          ranges << NamedCallArgumentsMethodRange.new(@tokens[first].start_byte, @tokens[last].start_byte)
        end
      end
      ranges
    end

    private def discover_do_body_ranges : Nil
      scopes = [] of Tuple(String, Int32)
      @tokens.each_with_index do |token, index|
        next if member_token?(index.to_i32)

        if token.text == "end"
          scope = scopes.pop?
          next unless scope
          next unless scope[0] == "do"

          opening = @tokens[scope[1]]
          @do_body_ranges << NamedCallArgumentsDoBodyRange.new(
            opening.start_byte,
            opening.end_byte,
            token.start_byte,
            token.end_byte
          )
        elsif token.text == "do" || (token.text.in?(OPENERS) &&
              (ALWAYS_OPENERS.includes?(token.text) || control_opener?(index.to_i32)))
          scopes << {token.text, index.to_i32}
        end
      end
    end

    private def method_body_start(def_index : Int32) : Int32?
      depth = 0_i32
      cursor = def_index + 1
      while cursor < @tokens.size
        token = @tokens[cursor]
        if depth == 0 && token.line_before
          return cursor.to_i32
        end
        if depth == 0 && token.text == ";"
          return (cursor + 1).to_i32
        end
        if depth == 0 && token.text == "end" && !member_token?(cursor.to_i32)
          inline_start = inline_typed_method_body_start(def_index, cursor.to_i32)
          return nil unless inline_start
          return nil if @inline_body_ends.has_key?(inline_start)
          @inline_body_ends[inline_start] = cursor.to_i32
          return inline_start
        end
        if token.text.in?("(", "[", "{")
          depth += 1
        elsif token.text.in?(")", "]", "}")
          depth -= 1 if depth > 0
        elsif depth == 0 && token.text == "="
          return nil
        end
        cursor += 1
      end
      nil
    end

    private def inline_typed_method_body_start(def_index : Int32, closer_index : Int32) : Int32?
      name_index = def_index + 1
      return nil if name_index >= closer_index
      name = @tokens[name_index]
      return nil if name.line_before || KEYWORDS.includes?(name.text) || !ascii_method_name?(name)

      cursor = name_index + 1
      if cursor < closer_index && @tokens[cursor].text == "("
        opening = @tokens[cursor]
        closing_index = @matching_delimiter[cursor]?
        return nil unless closing_index && closing_index < closer_index
        return nil if opening.line_before
        signature_cursor = cursor
        while signature_cursor <= closing_index
          return nil if @tokens[signature_cursor].line_before
          signature_cursor += 1
        end
        cursor = closing_index + 1
      end

      return nil if cursor >= closer_index
      colon = @tokens[cursor]
      return nil if colon.text != ":" || colon.line_before
      cursor += 1
      return nil if cursor >= closer_index || @tokens[cursor].line_before

      segment = @tokens[cursor]
      return nil unless ascii_constant_path_segment?(segment)
      path_end = segment.end_byte
      cursor += 1
      while cursor < closer_index && @tokens[cursor].text == "::"
        separator = @tokens[cursor]
        cursor += 1
        return nil if cursor >= closer_index || path_end != separator.start_byte
        return nil unless separator.end_byte == @tokens[cursor].start_byte
        segment = @tokens[cursor]
        return nil unless ascii_constant_path_segment?(segment)
        path_end = segment.end_byte
        cursor += 1
      end

      return nil if cursor > closer_index
      body_token = @tokens[cursor]
      return nil if body_token.line_before || !horizontal_inline_gap?(path_end, body_token.start_byte)
      if body_token.text == "end"
        return nil unless cursor == closer_index && !member_token?(cursor)
        return cursor
      end
      return nil unless inline_body_starter?(body_token)

      scan = cursor
      while scan < closer_index
        token = @tokens[scan]
        return nil if token.line_before || token.text == ";"
        if token.text.in?("(", "[", "{")
          nested_close = @matching_delimiter[scan]?
          return nil unless nested_close && nested_close < closer_index
          scan = nested_close + 1
          next
        end
        return nil if token.text.in?(OPENERS) || token.text == "do"
        return nil if token.text == "end" && !member_token?(scan)
        scan += 1
      end

      closer = @tokens[closer_index]
      return nil if closer.text != "end" || closer.line_before || member_token?(closer_index)
      cursor
    end

    private def ascii_method_name?(token : NamedCallArgumentsToken) : Bool
      return false unless token.identifier
      bytes = token.text.to_slice
      return false if bytes.empty?
      return false unless bytes[0].in?(0x41_u8..0x5a_u8) || bytes[0].in?(0x61_u8..0x7a_u8) || bytes[0] == 0x5f_u8
      bytes.each_with_index do |byte, index|
        next if index == 0
        return false unless byte.in?(0x41_u8..0x5a_u8) || byte.in?(0x61_u8..0x7a_u8) || byte.in?(0x30_u8..0x39_u8) || byte == 0x5f_u8
      end
      true
    end

    private def ascii_constant_path_segment?(token : NamedCallArgumentsToken) : Bool
      return false unless token.identifier
      bytes = token.text.to_slice
      return false if bytes.empty? || !bytes[0].in?(0x41_u8..0x5a_u8)
      bytes.each_with_index do |byte, index|
        next if index == 0
        return false unless byte.in?(0x41_u8..0x5a_u8) || byte.in?(0x61_u8..0x7a_u8) || byte.in?(0x30_u8..0x39_u8) || byte == 0x5f_u8
      end
      true
    end

    private def inline_body_starter?(token : NamedCallArgumentsToken) : Bool
      return true if token.text == "<literal>" || token.text.in?("true", "false", "nil", "!")
      token.identifier && !KEYWORDS.includes?(token.text)
    end

    private def horizontal_inline_gap?(start_byte : Int64, end_byte : Int64) : Bool
      return false if start_byte >= end_byte
      bytes = @revision.bytes
      cursor = start_byte
      while cursor < end_byte
        return false unless bytes[cursor.to_i32].in?(0x20_u8, 0x09_u8, 0x0c_u8)
        cursor += 1
      end
      true
    end

    private def method_body_end(body_start : Int32) : Int32?
      scopes = ["def"] of String
      cursor = body_start
      while cursor < @tokens.size
        token = @tokens[cursor]
        word = token.text
        unless member_token?(cursor.to_i32)
          if word == "end"
            scopes.pop?
            return cursor.to_i32 if scopes.empty?
          elsif word == "do" || (word.in?(OPENERS) && (word.in?(ALWAYS_OPENERS) || control_opener?(cursor.to_i32)))
            scopes << word
          end
        end
        cursor += 1
      end
      nil
    end

    private def control_opener?(index : Int32) : Bool
      previous = @tokens[index - 1]?.try(&.text)
      return true unless previous
      return true if @tokens[index].line_before || previous.in?(";", "then", "else", "elsif", "begin", "do", "(", "[", "{", ",", "=", "=>", "return", "yield", "&&", "||", "?")
      return false if @tokens[index].text.in?("if", "unless") && previous.in?("break", "next", "true", "false", "nil", "self")
      !token_can_end_expression?(@tokens[index - 1])
    end

    private def discover_calls(method_ranges : Array(NamedCallArgumentsMethodRange)) : Nil
      @tokens.each_with_index do |token, index|
        next unless token.text == "("
        close_index = @matching_delimiter[index.to_i32]?
        next unless close_index
        in_method = method_body_contains?(method_ranges, token.start_byte)
        call_end = @tokens[close_index.not_nil!].end_byte
        next unless in_method || @protected_call_ends.includes?(call_end) ||
                    @nominal_assignment_call_ends.includes?(call_end) ||
                    @proc_body_call_ends.includes?(call_end)
        name_index = index - 1
        next unless name_index >= 0 && call_name_token?(name_index.to_i32)
        next if token.text == "(" && name_index >= 0 && @tokens[name_index].text == "def"

        receiver_dot_index = name_index - 1
        receiver = nil.as(SourceSpan?)
        call_form = CallForm::ParenthesizedDirect
        call_start = @tokens[name_index].start_byte
        if receiver_dot_index >= 0 && @tokens[receiver_dot_index].text.in?(".", "&.")
          receiver_start_index = expression_start_at(receiver_dot_index - 1)
          next unless receiver_start_index
          receiver_start = @tokens[receiver_start_index.not_nil!].start_byte
          receiver_end = @tokens[receiver_dot_index - 1].end_byte
          receiver = SourceSpan.new(@revision, receiver_start, receiver_end)
          call_start = receiver_start
          call_form = CallForm::ReceiverParenthesized
        end

        opening_span = token_span(index.to_i32)
        closing_span = token_span(close_index.not_nil!)
        call_span = SourceSpan.new(@revision, call_start, call_end)
        call_span_key = {call_start, call_end}
        next unless in_method || @protected_call_spans.includes?(call_span_key) ||
                    @nominal_assignment_call_spans.includes?(call_span_key) ||
                    @proc_body_call_spans.includes?(call_span_key)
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
          argument_count
        )
        argument_facts = scan_call_arguments(index.to_i32, close_index.not_nil!, call_span, call_form, receiver.nil? ? 0 : 1)
        @calls << call_fact
        @calls_by_span[{call_start, call_end}] = call_fact
        argument_facts.each { |fact| add_occurrence(fact) }
      end
    end

    # Candidate spans are only discovery hints. They are taken from direct
    # BeginRescue child-0 Call edges, then the token walk independently rebuilds
    # the complete call span before recording source facts. The Begin and Proc
    # owner validators remain responsible for admitting that route.
    private def collect_protected_call_candidates(nodes : Array(SyntaxNode)) : Nil
      nodes.each do |begin_node|
        next unless begin_node.kind.begin_rescue?
        call_ref = begin_node.children.first?
        next unless call_ref && call_ref.owner == begin_node.ref.owner &&
                    call_ref.index >= 0 && call_ref.index < nodes.size.to_i64
        call = nodes[call_ref.index.to_i32]?
        next unless call && call.ref == call_ref && call.kind.call?

        span = call.span
        @protected_call_spans << {span.start_byte, span.end_byte}
        @protected_call_ends << span.end_byte
      end
    end

    # Nominal-assignment and Proc-body candidates only open the byte scanner's
    # discovery corridor. One parent map is shared across both bounded hint
    # passes; exact call spelling, arguments, and ownership still come from
    # byte reconstruction and the downstream validators.
    private def collect_owner_call_candidates(nodes : Array(SyntaxNode)) : Nil
      routes = candidate_parent_routes(nodes)
      return unless routes
      parents, slots = routes.not_nil!

      layout = SyntaxSourceLayout.new(@revision)
      call_shape_cache = {} of Int32 => Bool
      nodes.each_with_index do |node, index|
        next unless node.kind.call?

        span = node.span
        if NominalAssignmentPathCallOwnerFact.authenticate(nodes, layout, index.to_i32, parents)
          @nominal_assignment_call_spans << {span.start_byte, span.end_byte}
          @nominal_assignment_call_ends << span.end_byte
        end
        if ProcBodyNamedCallOwnerFact.authenticate(nodes, layout, index.to_i32, parents, slots, call_shape_cache)
          @proc_body_call_spans << {span.start_byte, span.end_byte}
          @proc_body_call_ends << span.end_byte
        end
      end
    end

    private def candidate_parent_routes(nodes : Array(SyntaxNode)) : Tuple(Array(Int32), Array(Int32))?
      parents = Array(Int32).new(nodes.size, -1)
      slots = Array(Int32).new(nodes.size, -1)
      nodes.each_with_index do |parent, parent_index|
        return nil unless parent.ref.owner == nodes.first?.try(&.ref.owner)

        parent.children.each_with_index do |ref, slot|
          return nil unless ref.owner == parent.ref.owner && ref.index >= 0 && ref.index < nodes.size.to_i64
          child_index = ref.index.to_i32
          child = nodes[child_index]?
          return nil unless child && child.ref == ref && parents[child_index] == -1
          parents[child_index] = parent_index.to_i32
          slots[child_index] = slot.to_i32
        end
      end
      {parents, slots}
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

    private def method_body_contains?(ranges : Array(NamedCallArgumentsMethodRange), byte : Int64) : Bool
      ranges.any? { |range| range.start_byte <= byte && byte < range.end_byte }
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
      return true if token.text == "<literal>" || token.text.in?(")", "]", "}")
      token.identifier && !KEYWORDS.includes?(token.text)
    end

    private def can_end_expression?(token : NamedCallArgumentsToken?) : Bool
      return false unless token
      token_can_end_expression?(token)
    end

    private def skip_comment(bytes : Bytes, start : Int64) : Int64
      cursor = start
      while cursor < bytes.size && !bytes[cursor.to_i32].in?(0x0a_u8, 0x0d_u8)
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
      return false if index > 0 && tokens[index - 1].text == "def"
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
