module AdamasV2
  private struct MacroMarkerSourceInterval
    getter open_kind : LexTokenKind
    getter open_start : Int64
    getter open_end : Int64
    getter close_kind : LexTokenKind
    getter close_start : Int64
    getter close_end : Int64

    def initialize(
      @open_kind : LexTokenKind,
      @open_start : Int64,
      @open_end : Int64,
      @close_kind : LexTokenKind,
      @close_start : Int64,
      @close_end : Int64,
    )
    end
  end

  # A revision-bound index of macro delimiters emitted by the shared scanner.
  # Raw marker-looking bytes in strings/comments are deliberately absent. When
  # the revision has no macro opener byte pair, the macro-marker inventory is
  # complete even if unrelated source syntax is not understood.
  private class MacroMarkerSourceIndex
    @marker_kinds : Hash(Tuple(Int32, Int32), LexTokenKind)
    @matching_closes : Hash(Tuple(Int32, Int32), Tuple(Int32, Int32))
    @marker_spans : Array(Tuple(Int32, Int32))
    @opening_spans : Array(Tuple(Int32, Int32))
    @opening_parent_indices : Array(Int32)
    @opening_ancestor_jumps : Array(Array(Int32))
    @complete : Bool

    def initialize(revision : SourceRevision)
      @marker_kinds = {} of Tuple(Int32, Int32) => LexTokenKind
      @matching_closes = {} of Tuple(Int32, Int32) => Tuple(Int32, Int32)
      @marker_spans = [] of Tuple(Int32, Int32)
      @opening_spans = [] of Tuple(Int32, Int32)
      @opening_parent_indices = [] of Int32
      @opening_ancestor_jumps = [] of Array(Int32)
      @complete = false
      return unless revision.valid_utf8?
      if macro_opener_bytes_absent?(revision.bytes)
        @complete = true
        return
      end

      open_markers = [] of Int32

      cursor = LexScanCursor.new(revision, LexScanUse::ParserDemand)
      context = LexScanContext.new(
        LexScanDecision::DelimitedListIndex,
        ternary_delimiters_enabled: true,
        brace_call_block_tokens_enabled: true,
        floor_division_tokens_enabled: true,
        symbol_literals_enabled: true,
        common_brace_fat_arrow_tokens_enabled: true,
      )

      while candidate = cursor.consume(context)
        next unless candidate.event_kind.token?
        kind = candidate.token_kind
        next unless kind && macro_marker_kind?(kind)
        next unless candidate.finish_byte - candidate.start_byte == 2

        key = {candidate.start_byte, candidate.finish_byte}
        if previous = @marker_kinds[key]?
          unless previous == kind
            @marker_kinds.clear
            @marker_spans.clear
            @opening_spans.clear
            @opening_parent_indices.clear
            @matching_closes.clear
            return
          end
        else
          @marker_kinds[key] = kind
          @marker_spans << key
        end

        case kind
        when .macro_control_open?, .macro_output_open?
          opening_index = @opening_spans.size.to_i32
          @opening_spans << key
          @opening_parent_indices << (open_markers.last? || -1)
          open_markers << opening_index
        when .macro_control_close?, .macro_output_close?
          opening_index = open_markers.pop?
          opening_span = opening_index.try { |index| @opening_spans[index]? }
          opening_kind = opening_span.try { |span| @marker_kinds[span]? }
          unless opening_index && opening_span && opening_kind && matching_macro_marker_kinds?(opening_kind, kind)
            @marker_kinds.clear
            @matching_closes.clear
            @marker_spans.clear
            @opening_spans.clear
            @opening_parent_indices.clear
            return
          end
          @matching_closes[opening_span] = key
        end
      end

      checkpoint = cursor.checkpoint
      @complete = checkpoint.position == revision.byte_size && checkpoint.status.complete? &&
                  checkpoint.string_frames.empty? && checkpoint.macro_frames.empty? &&
                  !checkpoint.terminal_string_error? && open_markers.empty?
      build_opening_ancestor_jumps if @complete
    end

    def complete? : Bool
      @complete
    end

    def token_at(start_byte : Int64, end_byte : Int64) : LexTokenKind?
      return nil unless @complete && start_byte >= 0 && end_byte > start_byte
      return nil if start_byte > Int32::MAX || end_byte > Int32::MAX

      @marker_kinds[{start_byte.to_i32, end_byte.to_i32}]?
    end

    def matching_macro_pair?(
      open_start : Int64,
      open_end : Int64,
      close_start : Int64,
      close_end : Int64,
      open_kind : LexTokenKind,
      close_kind : LexTokenKind,
    ) : Bool
      return false unless @complete && open_start >= 0 && close_start >= 0 &&
                          open_start <= Int32::MAX && open_end <= Int32::MAX &&
                          close_start <= Int32::MAX && close_end <= Int32::MAX

      open_key = {open_start.to_i32, open_end.to_i32}
      close_key = {close_start.to_i32, close_end.to_i32}
      @marker_kinds[open_key]? == open_kind && @marker_kinds[close_key]? == close_kind &&
        @matching_closes[open_key]? == close_key
    end

    # Returns the innermost scanner-authenticated macro pair whose body fully
    # contains the requested span. Incomplete scans authorize no enclosure
    # result; callers must inspect complete? before treating nil as "outside".
    def enclosing_macro_interval(start_byte : Int64, end_byte : Int64) : MacroMarkerSourceInterval?
      return nil unless @complete && start_byte >= 0 && end_byte >= start_byte &&
                        start_byte <= Int32::MAX && end_byte <= Int32::MAX

      low = 0
      high = @opening_spans.size
      while low < high
        middle = low + (high - low) // 2
        if @opening_spans[middle][0] < start_byte
          low = middle + 1
        else
          high = middle
        end
      end

      opening_index = low - 1
      return nil if opening_index < 0

      # A span beginning inside an opener token is not part of that macro's
      # body. A containing outer macro may still own it.
      if @opening_spans[opening_index][1].to_i64 > start_byte
        opening_index = @opening_parent_indices[opening_index]
      end
      return nil if opening_index < 0

      if closing_start = close_start_at(opening_index)
        return macro_interval_at(opening_index) if closing_start.to_i64 >= end_byte
      end

      # Ancestors close in strictly increasing source order. Binary lifting
      # skips completed sibling/inner intervals without a per-node scan of all
      # marker pairs or a depth-proportional parent walk.
      (@opening_ancestor_jumps.size - 1).downto(0) do |level|
        ancestor_index = @opening_ancestor_jumps[level][opening_index]
        next if ancestor_index < 0
        ancestor_close_start = close_start_at(ancestor_index)
        next unless ancestor_close_start && ancestor_close_start.to_i64 < end_byte

        opening_index = ancestor_index
      end

      enclosing_index = @opening_parent_indices[opening_index]
      return nil if enclosing_index < 0
      enclosing_close_start = close_start_at(enclosing_index)
      return nil unless enclosing_close_start && enclosing_close_start.to_i64 >= end_byte

      macro_interval_at(enclosing_index)
    end

    def contains_marker?(start_byte : Int64, end_byte : Int64) : Bool
      return true unless @complete
      return false unless start_byte < end_byte

      low = 0
      high = @marker_spans.size
      while low < high
        middle = low + (high - low) // 2
        if @marker_spans[middle][0] < start_byte
          low = middle + 1
        else
          high = middle
        end
      end

      low < @marker_spans.size && @marker_spans[low][0] < end_byte
    end

    private def macro_marker_kind?(kind : LexTokenKind) : Bool
      kind.in?(LexTokenKind::MacroControlOpen, LexTokenKind::MacroControlClose,
        LexTokenKind::MacroOutputOpen, LexTokenKind::MacroOutputClose)
    end

    # Exact raw absence is a necessary-condition proof only: a typed macro
    # opener cannot exist unless one of these byte pairs occurs in the source.
    # Presence never authenticates a token; it falls through to the typed
    # scanner pass below.
    private def macro_opener_bytes_absent?(bytes : Bytes) : Bool
      cursor = 0
      while cursor + 1 < bytes.size
        next_byte = bytes[cursor + 1]
        return false if bytes[cursor] == 0x7b_u8 &&
                        (next_byte == 0x7b_u8 || next_byte == 0x25_u8)

        cursor += 1
      end
      true
    end

    private def matching_macro_marker_kinds?(open_kind : LexTokenKind, close_kind : LexTokenKind) : Bool
      (open_kind.macro_control_open? && close_kind.macro_control_close?) ||
        (open_kind.macro_output_open? && close_kind.macro_output_close?)
    end

    private def close_start_at(opening_index : Int32) : Int32?
      opening_span = @opening_spans[opening_index]?
      close_span = opening_span.try { |span| @matching_closes[span]? }
      close_span.try { |span| span[0] }
    end

    private def macro_interval_at(opening_index : Int32) : MacroMarkerSourceInterval?
      opening_span = @opening_spans[opening_index]?
      close_span = opening_span.try { |span| @matching_closes[span]? }
      open_kind = opening_span.try { |span| @marker_kinds[span]? }
      close_kind = close_span.try { |span| @marker_kinds[span]? }
      return nil unless opening_span && close_span && open_kind && close_kind

      MacroMarkerSourceInterval.new(
        open_kind,
        opening_span[0].to_i64,
        opening_span[1].to_i64,
        close_kind,
        close_span[0].to_i64,
        close_span[1].to_i64,
      )
    end

    private def build_opening_ancestor_jumps : Nil
      count = @opening_spans.size
      return if count == 0

      @opening_ancestor_jumps << @opening_parent_indices.dup
      distance = 2_i64
      while distance <= count.to_i64
        previous = @opening_ancestor_jumps.last
        current = Array(Int32).new(count, -1)
        count.times do |index|
          parent = previous[index]
          current[index] = previous[parent] if parent >= 0
        end
        @opening_ancestor_jumps << current
        distance *= 2
      end
    end
  end
end
