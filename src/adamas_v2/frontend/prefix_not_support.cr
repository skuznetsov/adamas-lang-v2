require "set"

module AdamasV2
  # A byte-only, demand-driven index of authored prefix bang tokens. It is not
  # a second parser: callers still decide whether a token is syntactically
  # consumed as Not. This index only prevents a source-owned node from
  # borrowing a bang from an identifier suffix, comment, string, or member
  # access outside the admitted prefix context.
  private class PrefixNotSourceIndex
    private enum PreviousToken
      Start
      Identifier
      PrefixKeyword
      Dot
      PrefixOperator
      OpeningDelimiter
      Comma
      Bang
      Other
      StatementBoundary
    end

    PREFIX_KEYWORDS = {"if", "unless", "while", "return", "when", "elsif"}

    @revision : SourceRevision
    @prefix_bang_offsets : Set(Int64)
    @cursor : Int64
    @previous : PreviousToken
    @line_boundary : Bool
    @stopped : Bool
    @character_source_bytes : Bytes?

    def initialize(@revision : SourceRevision)
      @prefix_bang_offsets = Set(Int64).new
      @cursor = 0_i64
      @previous = PreviousToken::Start
      @line_boundary = true
      @stopped = !@revision.valid_utf8?
      @character_source_bytes = nil
    end

    def prefix_token_at?(offset : Int64) : Bool
      return false if offset < 0 || offset >= @revision.byte_size

      index_through(offset) unless @stopped
      @prefix_bang_offsets.includes?(offset)
    end

    private def index_through(offset : Int64) : Nil
      while !@stopped && @cursor <= offset && @cursor < @revision.byte_size
        byte = @revision.byte_at(@cursor)
        case byte
        when 0x20_u8, 0x09_u8
          @cursor += 1
        when 0x0a_u8
          @line_boundary = true
          @cursor += 1
        when 0x0d_u8
          if @cursor + 1 < @revision.byte_size && @revision.byte_at(@cursor + 1) == 0x0a_u8
            @line_boundary = true
            @cursor += 2
          else
            @stopped = true
          end
        when 0x23_u8
          if ascii_at?(@cursor, "#<loc:")
            @stopped = true
          else
            skip_comment
          end
        when 0x22_u8
          skip_plain_string
        when 0x27_u8
          skip_character_literal
        when 0x25_u8
          # Percent literal forms are outside this scanner slice.
          @stopped = true
        when 0x21_u8
          scan_bang
        when 0x3b_u8
          @previous = PreviousToken::StatementBoundary
          @line_boundary = false
          @cursor += 1
        when 0x2e_u8
          @previous = PreviousToken::Dot
          @line_boundary = false
          @cursor += 1
        when 0x2c_u8
          @previous = PreviousToken::Comma
          @line_boundary = false
          @cursor += 1
        when 0x28_u8, 0x5b_u8, 0x7b_u8
          @previous = PreviousToken::OpeningDelimiter
          @line_boundary = false
          @cursor += 1
        when 0x29_u8, 0x5d_u8, 0x7d_u8
          @previous = PreviousToken::Other
          @line_boundary = false
          @cursor += 1
        when 0x40_u8
          scan_instance_or_class_variable
        when 0x30_u8..0x39_u8
          scan_number
        else
          if identifier_start_at?(@cursor)
            scan_identifier
          elsif prefix_operator_byte?(byte)
            @previous = PreviousToken::PrefixOperator
            @line_boundary = false
            @cursor += operator_width
          else
            # Unknown syntax before the target is not proof that a later bang
            # begins an expression. The parser may have a more precise mode.
            @stopped = true
          end
        end
      end
    end

    private def scan_bang : Nil
      if @cursor + 1 < @revision.byte_size && @revision.byte_at(@cursor + 1).in?(0x3d_u8, 0x7e_u8)
        @previous = PreviousToken::PrefixOperator
        @line_boundary = false
        @cursor += if @revision.byte_at(@cursor + 1) == 0x3d_u8 &&
                      @cursor + 2 < @revision.byte_size && @revision.byte_at(@cursor + 2) == 0x3d_u8
                     3
                   else
                     2
                   end
        return
      end

      prefix = prefix_position?
      if prefix
        @prefix_bang_offsets << @cursor
      end
      # A rejected bang is an opaque token. It cannot authenticate the next
      # bang in an invalid member/suffix chain as a nested prefix operator.
      @previous = prefix ? PreviousToken::Bang : PreviousToken::Other
      @line_boundary = false
      @cursor += 1
    end

    private def prefix_position? : Bool
      return false if @previous.dot?
      return true if @line_boundary

      @previous.in?(PreviousToken::Start, PreviousToken::PrefixKeyword,
        PreviousToken::PrefixOperator, PreviousToken::OpeningDelimiter,
        PreviousToken::Comma, PreviousToken::Bang, PreviousToken::StatementBoundary)
    end

    private def skip_comment : Nil
      while @cursor < @revision.byte_size && !@revision.byte_at(@cursor).in?(0x00_u8, 0x0a_u8)
        if @revision.byte_at(@cursor) == 0x0d_u8 &&
           (@cursor + 1 >= @revision.byte_size || @revision.byte_at(@cursor + 1) != 0x0a_u8)
          @stopped = true
          return
        end
        @cursor += codepoint_width_at(@cursor)
      end
    end

    private def skip_plain_string : Nil
      cursor = @cursor + 1
      while cursor < @revision.byte_size
        byte = @revision.byte_at(cursor)
        if byte == 0x22_u8
          @cursor = cursor + 1
          @previous = PreviousToken::Other
          @line_boundary = false
          return
        end

        if byte.in?(0x00_u8, 0x0a_u8, 0x0d_u8, 0x5c_u8) ||
           (byte == 0x23_u8 && cursor + 1 < @revision.byte_size && @revision.byte_at(cursor + 1) == 0x7b_u8)
          @stopped = true
          return
        end
        cursor += codepoint_width_at(cursor)
      end
      @stopped = true
    end

    private def skip_character_literal : Nil
      if @cursor > Int32::MAX.to_i64
        @stopped = true
        return
      end

      start_byte = @cursor.to_i32
      bytes = character_source_bytes
      if CharacterLiteralSourceShape.deferred_escape?(bytes, start_byte)
        @stopped = true
        return
      end

      if literal = CharacterLiteralSourceShape.read(bytes, start_byte)
        @cursor = literal.finish_byte.to_i64
        @previous = PreviousToken::Other
        @line_boundary = false
      else
        @stopped = true
      end
    end

    private def character_source_bytes : Bytes
      @character_source_bytes ||= @revision.bytes
    end

    private def scan_instance_or_class_variable : Nil
      start = @cursor
      cursor = start + 1
      cursor += 1 if cursor < @revision.byte_size && @revision.byte_at(cursor) == 0x40_u8
      unless cursor < @revision.byte_size && identifier_start_at?(cursor) && @revision.byte_at(cursor) != 0x5f_u8
        @stopped = true
        return
      end

      cursor += codepoint_width_at(cursor)
      while cursor < @revision.byte_size && identifier_part_at?(cursor)
        cursor += codepoint_width_at(cursor)
      end
      @cursor = cursor
      @previous = PreviousToken::Identifier
      @line_boundary = false
    end

    private def scan_number : Nil
      while @cursor < @revision.byte_size && ascii_digit?(@revision.byte_at(@cursor))
        @cursor += 1
      end
      @previous = PreviousToken::Other
      @line_boundary = false
    end

    private def scan_identifier : Nil
      start = @cursor
      after_member_dot = @previous.dot?
      @cursor += codepoint_width_at(@cursor)
      while @cursor < @revision.byte_size && identifier_part_at?(@cursor)
        @cursor += codepoint_width_at(@cursor)
      end

      if @cursor < @revision.byte_size && @revision.byte_at(@cursor).in?(0x3f_u8, 0x21_u8) &&
         !(@cursor + 1 < @revision.byte_size && @revision.byte_at(@cursor + 1) == 0x3d_u8)
        @cursor += 1
      end

      @previous = if !after_member_dot && prefix_keyword_at?(start, @cursor)
                    PreviousToken::PrefixKeyword
                  else
                    PreviousToken::Identifier
                  end
      @line_boundary = false
    end

    private def identifier_start_at?(offset : Int64) : Bool
      codepoint = codepoint_at(offset)[0]
      ascii_letter?(codepoint) || codepoint == 0x5f || codepoint > 0x9f
    end

    private def identifier_part_at?(offset : Int64) : Bool
      codepoint = codepoint_at(offset)[0]
      ascii_letter?(codepoint) || codepoint == 0x5f || codepoint > 0x9f || (codepoint >= 0x30 && codepoint <= 0x39)
    end

    private def codepoint_at(offset : Int64) : Tuple(Int32, Int32)
      first = @revision.byte_at(offset).to_i32
      if first < 0x80
        {first, 1}
      elsif first < 0xe0
        second = @revision.byte_at(offset + 1).to_i32
        {((first & 0x1f) << 6) | (second & 0x3f), 2}
      elsif first < 0xf0
        second = @revision.byte_at(offset + 1).to_i32
        third = @revision.byte_at(offset + 2).to_i32
        {((first & 0x0f) << 12) | ((second & 0x3f) << 6) | (third & 0x3f), 3}
      else
        second = @revision.byte_at(offset + 1).to_i32
        third = @revision.byte_at(offset + 2).to_i32
        fourth = @revision.byte_at(offset + 3).to_i32
        {((first & 0x07) << 18) | ((second & 0x3f) << 12) | ((third & 0x3f) << 6) | (fourth & 0x3f), 4}
      end
    end

    private def codepoint_width_at(offset : Int64) : Int64
      first = @revision.byte_at(offset)
      if first < 0x80_u8
        1_i64
      elsif first < 0xe0_u8
        2_i64
      elsif first < 0xf0_u8
        3_i64
      else
        4_i64
      end
    end

    private def ascii_at?(offset : Int64, spelling : String) : Bool
      return false if offset < 0 || offset + spelling.bytesize.to_i64 > @revision.byte_size
      spelling.to_slice.each_with_index.all? { |byte, index| @revision.byte_at(offset + index.to_i64) == byte }
    end

    private def prefix_keyword_at?(start : Int64, finish : Int64) : Bool
      PREFIX_KEYWORDS.each do |keyword|
        next unless finish - start == keyword.bytesize.to_i64
        return true if ascii_at?(start, keyword)
      end
      false
    end

    private def prefix_operator_byte?(byte : UInt8) : Bool
      byte.in?(0x3d_u8, 0x3a_u8, 0x2b_u8, 0x2d_u8, 0x2a_u8, 0x2f_u8,
        0x25_u8, 0x26_u8, 0x7c_u8, 0x5e_u8, 0x7e_u8, 0x3c_u8,
        0x3e_u8, 0x3f_u8)
    end

    private def operator_width : Int64
      start = @cursor
      first = @revision.byte_at(start)
      if first.in?(0x3d_u8, 0x3c_u8, 0x3e_u8, 0x26_u8, 0x7c_u8) &&
         start + 1 < @revision.byte_size && @revision.byte_at(start + 1) == first
        2_i64
      elsif first.in?(0x3d_u8, 0x3c_u8, 0x3e_u8) &&
            start + 1 < @revision.byte_size && @revision.byte_at(start + 1) == 0x3d_u8
        2_i64
      else
        1_i64
      end
    end

    private def ascii_digit?(byte : UInt8) : Bool
      byte.in?(0x30_u8..0x39_u8)
    end

    private def ascii_letter?(codepoint : Int32) : Bool
      (codepoint >= 0x41 && codepoint <= 0x5a) || (codepoint >= 0x61 && codepoint <= 0x7a)
    end
  end
end
