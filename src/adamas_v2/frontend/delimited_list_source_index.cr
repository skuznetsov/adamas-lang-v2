require "set"

module AdamasV2
  # Source-origin cache shared by tuple and nonempty-array validators. It scans
  # once per revision in parser-demand mode and stops at opaque or crossed
  # delimiter events. It never guesses token boundaries by scanning raw
  # delimiters; child validators remain responsible for grammar and shape.
  private class DelimitedListSourceIndex
    @revision : SourceRevision
    @cursor : LexScanCursor
    @events_by_start : Hash(Int64, LexScanCandidate)
    @matching_delimiters : Hash(Int64, Int64)
    @delimiter_stack : Array(Tuple(Int64, LexTokenKind))
    @multiplicative_operator_starts : Set(Int64)
    @pointer_type_suffix_offsets : Set(Int64)
    @regex_operand_starts : Set(Int64)
    @macro_texts : Array(SourceSpan)
    @next_macro_text = 0
    @stopped : Bool

    def initialize(@revision : SourceRevision, nodes : Array(SyntaxNode))
      @cursor = LexScanCursor.new(@revision, LexScanUse::ParserDemand)
      @events_by_start = {} of Int64 => LexScanCandidate
      @matching_delimiters = {} of Int64 => Int64
      @delimiter_stack = [] of Tuple(Int64, LexTokenKind)
      # These provisional spans only narrow scanner demand; declaring Calls
      # must independently pass source spelling/layout validation before the
      # tree is published.
      @multiplicative_operator_starts = nodes.each_with_object(Set(Int64).new) do |node, starts|
        name = node.name
        next unless node.kind.call? && node.call_form.try(&.operator?) == true && name && name.in?("/", "%")
        next unless span = node.name_span
        next unless span.end_byte - span.start_byte == name.bytesize.to_i64
        starts << span.start_byte
      end
      @pointer_type_suffix_offsets = nodes.each_with_object(Set(Int64).new) do |node, offsets|
        next unless node.kind.pointer_type?
        span = node.span
        next unless span.end_byte > span.start_byte
        suffix = span.end_byte - 1
        next unless suffix < @revision.byte_size && @revision.bytes[suffix.to_i32] == 0x2a_u8
        offsets << suffix
      end
      # This span is only a scanner-demand hint. RegexLiteral source ownership
      # and complete delimiter/options framing are authenticated separately by
      # the syntax validators before the tree is published.
      @regex_operand_starts = nodes.each_with_object(Set(Int64).new) do |node, starts|
        next unless node.kind.regex_literal?
        span = node.span
        next unless span.start_byte >= 0 && span.end_byte > span.start_byte && span.end_byte <= @revision.byte_size
        next unless @revision.bytes[span.start_byte.to_i32] == 0x2f_u8
        starts << span.start_byte
      end
      # Macro text may hold a lone quote or bracket. The macro validators prove
      # its bounds; a span that covered real code would leave the brackets
      # there without events, and their literal would be refused.
      @macro_texts = nodes.compact_map { |node| node.span if node.kind.macro_template_text? }
      @macro_texts.sort_by!(&.start_byte)
      @stopped = !@revision.valid_utf8?
    end

    def valid_brace_pair?(open_byte : Int64, close_byte : Int64) : Bool
      valid_delimiter_pair?(open_byte, close_byte, LexTokenKind::LeftBrace, LexTokenKind::RightBrace)
    end

    def valid_bracket_pair?(open_byte : Int64, close_byte : Int64) : Bool
      valid_delimiter_pair?(open_byte, close_byte, LexTokenKind::LeftBracket, LexTokenKind::RightBracket)
    end

    def valid_parenthesis_pair?(open_byte : Int64, close_byte : Int64) : Bool
      valid_delimiter_pair?(open_byte, close_byte, LexTokenKind::LeftParen, LexTokenKind::RightParen)
    end

    def matching_parenthesis_close_before?(open_byte : Int64, limit_byte : Int64) : Int64?
      return nil if open_byte < 0 || limit_byte <= open_byte
      index_through(limit_byte)
      close_byte = @matching_delimiters[open_byte]?
      return nil unless close_byte && close_byte < limit_byte
      closing = @events_by_start[close_byte]?
      return nil unless closing && closing.event_kind.token? && closing.token_kind.try(&.right_paren?)
      close_byte
    end

    def matching_bracket_close_before?(open_byte : Int64, limit_byte : Int64) : Int64?
      return nil if open_byte < 0 || limit_byte <= open_byte
      index_through(limit_byte)
      close_byte = @matching_delimiters[open_byte]?
      return nil unless close_byte && close_byte < limit_byte
      closing = @events_by_start[close_byte]?
      return nil unless closing && closing.event_kind.token? && closing.token_kind.try(&.right_bracket?)
      close_byte
    end

    def keyword_at?(offset : Int64, spelling : String) : Bool
      return false if offset < 0 || spelling.empty?
      finish = offset + spelling.bytesize.to_i64
      index_through(finish)
      token = @events_by_start[offset]?
      !!(token && token.event_kind.token? && token.token_kind.try(&.keyword?) == true &&
        token.token_value == spelling && token.finish_byte.to_i64 == finish)
    end

    private def valid_delimiter_pair?(
      open_byte : Int64,
      close_byte : Int64,
      opening_kind : LexTokenKind,
      closing_kind : LexTokenKind,
    ) : Bool
      index_through(close_byte + 1)
      opening = @events_by_start[open_byte]?
      closing = @events_by_start[close_byte]?
      !!(opening && closing && opening.event_kind.token? && closing.event_kind.token? &&
        opening.token_kind == opening_kind && closing.token_kind == closing_kind &&
        @matching_delimiters[open_byte]? == close_byte)
    end

    def trivia_corridor?(start_byte : Int64, finish_byte : Int64) : Bool
      return false if start_byte > finish_byte
      return true if start_byte == finish_byte
      index_through(finish_byte)
      corridor_events(start_byte, finish_byte).try do |events|
        events.all?(&.event_kind.trivia?)
      end || false
    end

    # For child gaps, admit horizontal/comment trivia before a comma but no
    # newline. After the comma, accept the pinned newline/trailing-comma form.
    # For the final child, a trailing comma is optional.
    def comma_gap?(start_byte : Int64, finish_byte : Int64, trailing : Bool) : Bool
      return false if start_byte > finish_byte
      index_through(finish_byte)
      events = corridor_events(start_byte, finish_byte)
      return false unless events
      comma_count = 0
      comma_index = -1
      events.each_with_index do |candidate, index|
        if candidate.event_kind.token? && candidate.token_kind.try(&.comma?) == true
          comma_count += 1
          comma_index = index
        end
      end
      if comma_count == 0
        return trailing && events.all?(&.event_kind.trivia?)
      end
      return false unless comma_count == 1

      events.each_with_index.all? do |candidate, index|
        if index < comma_index
          candidate.event_kind.trivia? && candidate.trivia_kind.try(&.newline?) != true
        elsif index > comma_index
          candidate.event_kind.trivia?
        else
          true
        end
      end
    end

    # A hash pair separator must be one scanner-authenticated FatArrow token
    # surrounded only by source trivia. Raw `=>` text in a string/comment, or
    # a nested arrow borrowed from a child span, cannot satisfy this gap.
    def fat_arrow_gap?(start_byte : Int64, finish_byte : Int64, allow_newline_before_arrow : Bool) : Bool
      return false if start_byte > finish_byte
      index_through(finish_byte)
      events = corridor_events(start_byte, finish_byte)
      return false unless events

      arrow_index = -1
      events.each_with_index do |candidate, index|
        if candidate.event_kind.token? && candidate.token_kind.try(&.fat_arrow?) == true
          return false unless arrow_index == -1
          arrow_index = index
        end
      end
      return false if arrow_index == -1

      events.each_with_index.all? do |candidate, index|
        if index == arrow_index
          candidate.event_kind.token? && candidate.token_kind.try(&.fat_arrow?) == true
        elsif candidate.event_kind.trivia?
          allow_newline_before_arrow || index >= arrow_index || candidate.trivia_kind.try(&.newline?) != true
        else
          false
        end
      end
    end

    private def corridor_events(start_byte : Int64, finish_byte : Int64) : Array(LexScanCandidate)?
      return [] of LexScanCandidate if start_byte == finish_byte
      selected = [] of LexScanCandidate
      cursor = start_byte
      while cursor < finish_byte
        candidate = @events_by_start[cursor]?
        return nil unless candidate
        candidate_finish = candidate.finish_byte.to_i64
        return nil unless candidate_finish > cursor && candidate_finish <= finish_byte
        selected << candidate
        cursor = candidate_finish
      end
      cursor == finish_byte ? selected : nil
    end

    private def index_through(finish_byte : Int64) : Nil
      return if @stopped || finish_byte <= 0
      while @cursor.checkpoint.position.to_i64 < finish_byte && @cursor.checkpoint.position < @revision.byte_size
        position = @cursor.checkpoint.position.to_i64
        if text_end = macro_text_end(position)
          @cursor.skip_to(text_end.to_i32)
          next
        end
        context = scanner_context(position)
        candidate = @cursor.consume(context)
        break unless candidate
        @events_by_start[candidate.start_byte.to_i64] = candidate
        if candidate.event_kind.token?
          if token_kind = candidate.token_kind
            if token_kind.left_brace? || token_kind.left_bracket? || token_kind.left_paren? || token_kind.annotation_open?
              opening_kind = token_kind.annotation_open? ? LexTokenKind::LeftBracket : token_kind
              @delimiter_stack << {candidate.start_byte.to_i64, opening_kind}
            elsif token_kind.right_brace? || token_kind.right_bracket? || token_kind.right_paren?
              expected_opening = if token_kind.right_brace?
                                   LexTokenKind::LeftBrace
                                 elsif token_kind.right_bracket?
                                   LexTokenKind::LeftBracket
                                 else
                                   LexTokenKind::LeftParen
                                 end
              opening = @delimiter_stack.last?
              unless opening && opening[1] == expected_opening
                @stopped = true
                break
              end
              @delimiter_stack.pop
              @matching_delimiters[opening[0]] = candidate.start_byte.to_i64
            end
          else
            @stopped = true
          end
        elsif candidate.event_kind.unsupported? || candidate.event_kind.error?
          @stopped = true
          # LexScanCursor commits the opaque event. Do not continue consuming
          # later source from a prefix whose lexical ownership is unknown.
          break
        end
      end
    end

    private def macro_text_end(position : Int64) : Int64?
      return nil unless @cursor.checkpoint.string_frames.empty?
      while text = @macro_texts[@next_macro_text]?
        if text.end_byte <= position
          @next_macro_text += 1
        else
          return text.start_byte <= position && text.end_byte <= @revision.byte_size ? text.end_byte.to_i64 : nil
        end
      end
    end

    private def scanner_context(position : Int64) : LexScanContext
      decision = if @pointer_type_suffix_offsets.includes?(position)
                   LexScanDecision::TypeSyntax
                 else
                   LexScanDecision::DelimitedListIndex
                 end
      LexScanContext.new(
        decision,
        ternary_delimiters_enabled: true,
        brace_call_block_tokens_enabled: true,
        floor_division_tokens_enabled: true,
        multiplicative_tokens_enabled: @multiplicative_operator_starts.includes?(position),
        symbol_literals_enabled: true,
        common_brace_fat_arrow_tokens_enabled: true,
        regex_operand_enabled: @regex_operand_starts.includes?(position),
      )
    end
  end
end
