module AdamasV2
  # Source-origin cache shared by tuple and nonempty-array validators. It scans
  # once per revision in a private lexical superset mode and stops at opaque or
  # crossed delimiter events. It never guesses token boundaries by scanning
  # raw delimiters; child validators remain responsible for grammar and shape.
  private class DelimitedListSourceIndex
    @revision : SourceRevision
    @cursor : LexScanCursor
    @events_by_start : Hash(Int64, LexScanCandidate)
    @matching_delimiters : Hash(Int64, Int64)
    @delimiter_stack : Array(Tuple(Int64, LexTokenKind))
    @stopped : Bool

    def initialize(@revision : SourceRevision)
      @cursor = LexScanCursor.new(@revision)
      @events_by_start = {} of Int64 => LexScanCandidate
      @matching_delimiters = {} of Int64 => Int64
      @delimiter_stack = [] of Tuple(Int64, LexTokenKind)
      @stopped = !@revision.valid_utf8?
    end

    def valid_brace_pair?(open_byte : Int64, close_byte : Int64) : Bool
      valid_delimiter_pair?(open_byte, close_byte, LexTokenKind::LeftBrace, LexTokenKind::RightBrace)
    end

    def valid_bracket_pair?(open_byte : Int64, close_byte : Int64) : Bool
      valid_delimiter_pair?(open_byte, close_byte, LexTokenKind::LeftBracket, LexTokenKind::RightBracket)
    end

    private def valid_delimiter_pair?(
      open_byte : Int64,
      close_byte : Int64,
      opening_kind : LexTokenKind,
      closing_kind : LexTokenKind,
    ) : Bool
      return false if opening_kind.left_brace? && macro_brace_position?(open_byte)
      index_through(close_byte + 1)
      opening = @events_by_start[open_byte]?
      closing = @events_by_start[close_byte]?
      !!(opening && closing && opening.event_kind.token? && closing.event_kind.token? &&
        opening.token_kind == opening_kind && closing.token_kind == closing_kind &&
        @matching_delimiters[open_byte]? == close_byte)
    end

    private def macro_brace_position?(open_byte : Int64) : Bool
      return false if open_byte < 0 || open_byte >= @revision.byte_size
      following_open = open_byte + 1 < @revision.byte_size && @revision.byte_at(open_byte + 1) == '{'.ord.to_u8
      preceding_open = open_byte > 0 && @revision.byte_at(open_byte - 1) == '{'.ord.to_u8
      following_open || preceding_open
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
        context = scanner_context
        candidate = @cursor.consume(context)
        break unless candidate
        @events_by_start[candidate.start_byte.to_i64] = candidate
        if candidate.event_kind.token?
          if token_kind = candidate.token_kind
            if token_kind.left_brace? || token_kind.left_bracket? || token_kind.left_paren?
              @delimiter_stack << {candidate.start_byte.to_i64, token_kind}
              if token_kind.left_brace? && macro_body_opening_follows?(candidate)
                # The scanner exposes both raw brace tokens, but Crystal owns
                # contiguous `{{` as a macro opener. Stop before indexing its
                # body, including tuple-shaped text inside the macro.
                @stopped = true
                break
              end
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

    private def macro_body_opening_follows?(candidate : LexScanCandidate) : Bool
      following = @cursor.peek(scanner_context)
      !!(following && following.start_byte == candidate.finish_byte && following.event_kind.token? &&
        following.token_kind.try(&.left_brace?) == true)
    end

    private def scanner_context : LexScanContext
      LexScanContext.new(
        LexScanDecision::DelimitedListIndex,
        ternary_delimiters_enabled: true,
        brace_call_block_tokens_enabled: true,
        floor_division_tokens_enabled: true,
        exclusive_index_range_delimiter_tokens_enabled: true,
        symbol_literals_enabled: true
      )
    end
  end
end
