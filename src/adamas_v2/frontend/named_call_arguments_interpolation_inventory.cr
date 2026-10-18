require "set"

module AdamasV2
  private struct NamedCallArgumentsLiteralScanFact
    getter finish_byte : Int64
    getter complete : Bool

    @interpolation_ranges : Array(Tuple(Int64, Int64))

    def initialize(@finish_byte : Int64, interpolation_ranges : Array(Tuple(Int64, Int64)), @complete : Bool)
      @interpolation_ranges = interpolation_ranges.dup
    end

    def interpolation_ranges : Array(Tuple(Int64, Int64))
      @interpolation_ranges.dup
    end
  end

  private struct NamedCallArgumentsInterpolationKeywordFact
    getter complete : Bool

    @spans_by_keyword : Hash(String, Array(SourceSpan))

    def initialize(spans_by_keyword : Hash(String, Array(SourceSpan)), @complete : Bool)
      @spans_by_keyword = {} of String => Array(SourceSpan)
      spans_by_keyword.each do |keyword, spans|
        @spans_by_keyword[keyword] = spans.dup
      end
    end

    def spans_for(keyword : String) : Array(SourceSpan)
      (@spans_by_keyword[keyword]? || [] of SourceSpan).dup
    end
  end

  private struct NamedCallArgumentsInterpolationToken
    getter text : String
    getter start_byte : Int64
    getter end_byte : Int64
    getter identifier : Bool
    getter line_before : Bool

    def initialize(@text : String, @start_byte : Int64, @end_byte : Int64, @identifier : Bool, @line_before : Bool)
    end
  end

  private class NamedCallArgumentsInterpolationFrame
    property kind : Int32
    property opener : UInt8
    property closer : UInt8
    property paired : Bool
    property triple : Bool
    property depth : Int32
    property interpolation_start : Int64
    property last_can_end : Bool
    property interpolates : Bool

    def initialize(
      @kind : Int32,
      @opener : UInt8,
      @closer : UInt8,
      @paired : Bool,
      @triple : Bool,
      @depth : Int32,
      @interpolation_start : Int64,
      @last_can_end : Bool,
      @interpolates : Bool,
    )
    end
  end

  # Handles only interpolation metadata reached from literal tokens or already
  # bounded interpolation bodies. It does not discover ordinary calls or alter
  # the source index's primary token stream.
  private class NamedCallArgumentsInterpolationInventory
    QUOTED_FRAME  = 0
    CODE_FRAME    = 1
    PERCENT_FRAME = 2
    REGEX_FRAME   = 3

    KEYWORDS = {
      "abstract", "alias", "as", "asm", "begin", "break", "case", "class",
      "def", "do", "else", "elsif", "end", "ensure", "enum", "extend",
      "false", "for", "fun", "if", "in", "include", "lib", "macro", "module",
      "next", "nil", "of", "out", "pointerof", "private", "protected", "public",
      "rescue", "return", "select", "self", "struct", "then", "true", "type",
      "typeof", "unless", "until", "when", "while", "with", "yield",
    }
    PAIRS = {"&&=", "||=", "//=", "<<=", ">>=", "...", "::", "&.", "=>", "==", "!=", ">=", "<=", "&&", "||", "//", "<<", ">>", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", ".."}

    @revision : SourceRevision

    def initialize(@revision : SourceRevision)
    end

    def scan_quoted(start : Int64, quote : UInt8) : NamedCallArgumentsLiteralScanFact
      bytes = @revision.bytes
      triple = quote == 0x22_u8 && triple_quote_at?(bytes, start, quote)
      frames = [] of NamedCallArgumentsInterpolationFrame
      frames << NamedCallArgumentsInterpolationFrame.new(
        QUOTED_FRAME, quote, quote, false, triple, 0, -1_i64, false, quote == 0x22_u8
      )
      finish, ranges, complete = scan_frames(frames, start + (triple ? 3 : 1))
      NamedCallArgumentsLiteralScanFact.new(finish, ranges, complete)
    end

    def scan_percent(start : Int64) : NamedCallArgumentsLiteralScanFact
      bytes = @revision.bytes
      opening = percent_literal_opening(bytes, start)
      unless opening
        return NamedCallArgumentsLiteralScanFact.new(start + 1, [] of Tuple(Int64, Int64), false)
      end
      content_start, opener, closer, paired, interpolates = opening
      frames = [] of NamedCallArgumentsInterpolationFrame
      frames << NamedCallArgumentsInterpolationFrame.new(
        PERCENT_FRAME, opener, closer, paired, false, 1, -1_i64, false, interpolates
      )
      finish, ranges, complete = scan_frames(frames, content_start)
      NamedCallArgumentsLiteralScanFact.new(finish, ranges, complete)
    end

    def scan_regex(start : Int64) : NamedCallArgumentsLiteralScanFact
      frames = [] of NamedCallArgumentsInterpolationFrame
      frames << NamedCallArgumentsInterpolationFrame.new(
        REGEX_FRAME, 0x2f_u8, 0x2f_u8, false, false, 0, -1_i64, false, true
      )
      finish, ranges, complete = scan_frames(frames, start + 1)
      NamedCallArgumentsLiteralScanFact.new(finish, ranges, complete)
    end

    # Consumes only source ranges authenticated by the literal frame scanner.
    # Nested interpolation literals extend the worklist iteratively.
    def keyword_spans(
      initial_ranges : Array(Tuple(Int64, Int64)),
      spellings : Array(String),
    ) : NamedCallArgumentsInterpolationKeywordFact
      pending = initial_ranges.dup
      seen = Set(Tuple(Int64, Int64)).new
      spans_by_keyword = {} of String => Array(SourceSpan)
      spellings.each { |spelling| spans_by_keyword[spelling] = [] of SourceSpan }
      cursor = 0
      while cursor < pending.size
        range = pending[cursor]
        return NamedCallArgumentsInterpolationKeywordFact.new(spans_by_keyword, false) unless seen.add?(range)
        start_byte, end_byte = range
        unless start_byte >= 0 && start_byte <= end_byte && end_byte <= @revision.byte_size
          return NamedCallArgumentsInterpolationKeywordFact.new(spans_by_keyword, false)
        end
        tokens, nested_ranges, complete = interpolation_tokens(start_byte, end_byte)
        return NamedCallArgumentsInterpolationKeywordFact.new(spans_by_keyword, false) unless complete
        tokens.each_with_index do |token, index|
          spellings.each do |spelling|
            next unless token.text == spelling && keyword_token?(tokens, index.to_i32, spelling)
            spans_by_keyword[spelling] << SourceSpan.new(@revision, token.start_byte, token.end_byte)
          end
        end
        nested_ranges.each do |nested|
          pending << nested unless seen.includes?(nested) || pending.includes?(nested)
        end
        cursor += 1
      end
      spans_by_keyword.each_value { |spans| spans.sort_by!(&.start_byte) }
      NamedCallArgumentsInterpolationKeywordFact.new(spans_by_keyword, true)
    end

    private def scan_frames(
      frames : Array(NamedCallArgumentsInterpolationFrame),
      start_cursor : Int64,
    ) : Tuple(Int64, Array(Tuple(Int64, Int64)), Bool)
      bytes = @revision.bytes
      ranges = [] of Tuple(Int64, Int64)
      cursor = start_cursor
      while cursor < bytes.size && !frames.empty?
        frame = frames.last
        byte = bytes[cursor.to_i32]
        if frame.kind == QUOTED_FRAME
          if byte == 0x5c_u8
            cursor += 1
            cursor += codepoint_width(bytes, cursor.to_i32) if cursor < bytes.size
          elsif frame.triple && triple_quote_at?(bytes, cursor, frame.closer)
            frames.pop
            cursor += 3
            mark_literal_closed(frames)
          elsif !frame.triple && byte == frame.closer
            frames.pop
            cursor += 1
            mark_literal_closed(frames)
          elsif frame.interpolates && byte == 0x23_u8 && interpolation_opener_at?(bytes, cursor)
            frames << code_frame(cursor + 2)
            cursor += 2
          else
            cursor += codepoint_width(bytes, cursor.to_i32)
          end
        elsif frame.kind == PERCENT_FRAME
          if byte == 0x5c_u8
            cursor += 1
            cursor += codepoint_width(bytes, cursor.to_i32) if cursor < bytes.size
          elsif frame.interpolates && byte == 0x23_u8 && interpolation_opener_at?(bytes, cursor)
            frames << code_frame(cursor + 2)
            cursor += 2
          elsif frame.paired && byte == frame.opener
            frame.depth += 1
            cursor += 1
          elsif byte == frame.closer
            frame.depth -= 1
            cursor += 1
            if frame.depth <= 0
              frames.pop
              mark_literal_closed(frames)
            end
          else
            cursor += codepoint_width(bytes, cursor.to_i32)
          end
        elsif frame.kind == REGEX_FRAME
          if byte == 0x5c_u8
            cursor += 1
            cursor += codepoint_width(bytes, cursor.to_i32) if cursor < bytes.size
          elsif byte == 0x5b_u8
            frame.paired = true
            cursor += 1
          elsif byte == 0x5d_u8
            frame.paired = false
            cursor += 1
            # Pinned Crystal's string-mode lexer recognizes interpolation even
            # while a regex character class is open (for example `/[#{...}]/`).
          elsif frame.interpolates && byte == 0x23_u8 && interpolation_opener_at?(bytes, cursor)
            frames << code_frame(cursor + 2)
            cursor += 2
          elsif !frame.paired && byte == 0x2f_u8
            cursor += 1
            while cursor < bytes.size && bytes[cursor.to_i32].in?(0x69_u8, 0x6d_u8, 0x78_u8)
              cursor += 1
            end
            frames.pop
            mark_literal_closed(frames)
          else
            cursor += codepoint_width(bytes, cursor.to_i32)
          end
        else
          if byte.in?(0x20_u8, 0x09_u8, 0x0c_u8, 0x0a_u8, 0x0d_u8)
            cursor = consume_newline(bytes, cursor) if byte.in?(0x0a_u8, 0x0d_u8)
            cursor += 1 if byte.in?(0x20_u8, 0x09_u8, 0x0c_u8)
          elsif byte == 0x23_u8
            cursor = skip_comment(bytes, cursor)
          elsif byte == 0x22_u8
            nested_triple = triple_quote_at?(bytes, cursor, byte)
            frames << NamedCallArgumentsInterpolationFrame.new(
              QUOTED_FRAME, byte, byte, false, nested_triple, 0, -1_i64, false, true
            )
            cursor += nested_triple ? 3 : 1
          elsif byte == 0x27_u8
            next_cursor = skip_character(bytes, cursor)
            return {bytes.size.to_i64, ranges, false} if next_cursor <= cursor || next_cursor > bytes.size
            cursor = next_cursor
            frame.last_can_end = true
          elsif byte == 0x25_u8 && !frame.last_can_end
            if opening = percent_literal_opening(bytes, cursor)
              content_start, opener, closer, paired, interpolates = opening
              frames << NamedCallArgumentsInterpolationFrame.new(
                PERCENT_FRAME, opener, closer, paired, false, 1, -1_i64, false, interpolates
              )
              cursor = content_start
            else
              cursor += 1
              frame.last_can_end = false
            end
          elsif byte == 0x2f_u8 && !pair_at?(bytes, cursor, "//") && !frame.last_can_end
            frames << NamedCallArgumentsInterpolationFrame.new(
              REGEX_FRAME, 0x2f_u8, 0x2f_u8, false, false, 0, -1_i64, false, true
            )
            cursor += 1
          elsif byte == 0x40_u8 || byte == 0x24_u8
            cursor = skip_variable(bytes, cursor)
            frame.last_can_end = true
          elsif identifier_start_byte?(byte)
            token_start = cursor
            cursor = skip_identifier(bytes, cursor)
            token = NamedCallArgumentsInterpolationToken.new(
              String.new(bytes[token_start.to_i32...cursor.to_i32]), token_start, cursor, true, false
            )
            frame.last_can_end = token_can_end_expression?(token)
          elsif byte.in?(0x30_u8..0x39_u8)
            cursor = skip_number(bytes, cursor)
            frame.last_can_end = true
          elsif byte == 0x7b_u8
            frame.depth += 1
            frame.last_can_end = false
            cursor += 1
          elsif byte == 0x7d_u8
            frame.depth -= 1
            cursor += 1
            if frame.depth <= 0
              ranges << {frame.interpolation_start, cursor - 1} if frame.interpolation_start >= 0
              frames.pop
              mark_literal_closed(frames)
            else
              frame.last_can_end = true
            end
          else
            if pair = pair_token(bytes, cursor)
              cursor += pair.bytesize
              frame.last_can_end = pair.in?(")", "]", "}")
            else
              frame.last_can_end = byte.in?(0x29_u8, 0x5d_u8)
              cursor += codepoint_width(bytes, cursor.to_i32)
            end
          end
        end
      end
      {cursor, ranges, frames.empty?}
    end

    private def interpolation_tokens(
      start_byte : Int64,
      end_byte : Int64,
    ) : Tuple(Array(NamedCallArgumentsInterpolationToken), Array(Tuple(Int64, Int64)), Bool)
      bytes = @revision.bytes
      tokens = [] of NamedCallArgumentsInterpolationToken
      nested_ranges = [] of Tuple(Int64, Int64)
      cursor = start_byte
      line_before = false
      while cursor < end_byte
        byte = bytes[cursor.to_i32]
        if byte.in?(0x20_u8, 0x09_u8, 0x0c_u8)
          cursor += 1
          next
        elsif byte.in?(0x0a_u8, 0x0d_u8)
          cursor = consume_newline(bytes, cursor)
          return {tokens, nested_ranges, false} if cursor > end_byte
          line_before = true
          next
        elsif byte == 0x23_u8
          cursor = skip_comment(bytes, cursor)
          return {tokens, nested_ranges, false} if cursor > end_byte
          next
        end

        token_start = cursor
        text = ""
        identifier = false
        if byte == 0x22_u8
          fact = scan_quoted(cursor, byte)
          return {tokens, nested_ranges, false} unless fact.complete && fact.finish_byte <= end_byte
          nested_ranges.concat(fact.interpolation_ranges)
          cursor = fact.finish_byte
          text = "<literal>"
        elsif byte == 0x27_u8
          cursor = skip_character(bytes, cursor)
          return {tokens, nested_ranges, false} if cursor <= token_start || cursor > end_byte
          text = "<literal>"
        elsif byte == 0x25_u8 && !can_end_expression?(tokens.last?)
          fact = scan_percent(cursor)
          return {tokens, nested_ranges, false} unless fact.complete && fact.finish_byte <= end_byte
          nested_ranges.concat(fact.interpolation_ranges)
          cursor = fact.finish_byte
          text = "<literal>"
        elsif byte == 0x2f_u8 && !pair_at?(bytes, cursor, "//") && !can_end_expression?(tokens.last?)
          fact = scan_regex(cursor)
          return {tokens, nested_ranges, false} unless fact.complete && fact.finish_byte <= end_byte
          nested_ranges.concat(fact.interpolation_ranges)
          cursor = fact.finish_byte
          text = "<literal>"
        elsif byte == 0x40_u8 || byte == 0x24_u8
          cursor = skip_variable(bytes, cursor)
          return {tokens, nested_ranges, false} if cursor > end_byte
          text = "<literal>"
        elsif identifier_start_byte?(byte)
          cursor = skip_identifier(bytes, cursor)
          return {tokens, nested_ranges, false} if cursor > end_byte
          text = String.new(bytes[token_start.to_i32...cursor.to_i32])
          identifier = true
        elsif byte.in?(0x30_u8..0x39_u8)
          cursor = skip_number(bytes, cursor)
          return {tokens, nested_ranges, false} if cursor > end_byte
          text = "<literal>"
        else
          if pair = pair_token(bytes, cursor)
            text = pair
            cursor += pair.bytesize
          else
            width = codepoint_width(bytes, cursor.to_i32)
            cursor += width
            text = String.new(bytes[token_start.to_i32...cursor.to_i32])
          end
          return {tokens, nested_ranges, false} if cursor > end_byte
        end
        tokens << NamedCallArgumentsInterpolationToken.new(text, token_start, cursor, identifier, line_before)
        return {tokens, nested_ranges, false} if tokens.size.to_i64 > end_byte - start_byte
        line_before = false
      end
      {tokens, nested_ranges, true}
    end

    private def keyword_token?(tokens : Array(NamedCallArgumentsInterpolationToken), index : Int32, spelling : String) : Bool
      token = tokens[index]?
      return false unless token && token.identifier && token.text == spelling
      return false if index > 0 && tokens[index - 1].text.in?(".", "&.", "::")
      return false if index > 0 && tokens[index - 1].text == "def"
      return false if index > 0 && tokens[index - 1].text == ":" && tokens[index - 1].end_byte == token.start_byte
      true
    end

    private def can_end_expression?(token : NamedCallArgumentsInterpolationToken?) : Bool
      !!(token && token_can_end_expression?(token))
    end

    private def token_can_end_expression?(token : NamedCallArgumentsInterpolationToken) : Bool
      return true if token.text == "<literal>" || token.text.in?(")", "]", "}")
      token.identifier && !KEYWORDS.includes?(token.text)
    end

    private def code_frame(start : Int64) : NamedCallArgumentsInterpolationFrame
      NamedCallArgumentsInterpolationFrame.new(CODE_FRAME, 0_u8, 0_u8, false, false, 1, start, false, false)
    end

    private def mark_literal_closed(frames : Array(NamedCallArgumentsInterpolationFrame)) : Nil
      if parent = frames.last?
        parent.last_can_end = true if parent.kind == CODE_FRAME
      end
    end

    private def percent_literal_opening(bytes : Bytes, start : Int64) : Tuple(Int64, UInt8, UInt8, Bool, Bool)?
      cursor = start + 1
      kind = 0_u8
      if cursor < bytes.size && bytes[cursor.to_i32].in?(0x71_u8, 0x51_u8, 0x77_u8, 0x57_u8, 0x69_u8, 0x49_u8, 0x78_u8, 0x72_u8)
        kind = bytes[cursor.to_i32]
        cursor += 1
      end
      return nil if cursor >= bytes.size
      opener = bytes[cursor.to_i32]
      return nil if opener.in?(0x20_u8, 0x09_u8, 0x0a_u8, 0x0d_u8) || identifier_part_byte?(opener)
      closer = case opener
               when 0x28_u8 then 0x29_u8
               when 0x5b_u8 then 0x5d_u8
               when 0x7b_u8 then 0x7d_u8
               when 0x3c_u8 then 0x3e_u8
               else              opener
               end
      interpolates = kind == 0_u8 || kind.in?(0x51_u8, 0x57_u8, 0x49_u8, 0x78_u8, 0x72_u8)
      {cursor + 1, opener, closer, opener != closer, interpolates}
    end

    private def skip_character(bytes : Bytes, start : Int64) : Int64
      return bytes.size.to_i64 if start > Int32::MAX.to_i64
      if CharacterLiteralSourceShape.deferred_escape?(bytes, start.to_i32)
        return bytes.size.to_i64
      end
      if literal = CharacterLiteralSourceShape.read(bytes, start.to_i32)
        return literal.finish_byte.to_i64
      end
      CharacterLiteralSourceShape.malformed_finish_byte(bytes, start.to_i32).to_i64
    end

    private def skip_comment(bytes : Bytes, start : Int64) : Int64
      cursor = start
      while cursor < bytes.size && !bytes[cursor.to_i32].in?(0x0a_u8, 0x0d_u8)
        cursor += codepoint_width(bytes, cursor.to_i32)
      end
      cursor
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
      while cursor < bytes.size && identifier_part_byte?(bytes[cursor.to_i32])
        byte = bytes[cursor.to_i32]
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

    private def triple_quote_at?(bytes : Bytes, start : Int64, quote : UInt8) : Bool
      start + 2 < bytes.size && bytes[start.to_i32] == quote && bytes[(start + 1).to_i32] == quote && bytes[(start + 2).to_i32] == quote
    end

    private def interpolation_opener_at?(bytes : Bytes, start : Int64) : Bool
      start + 1 < bytes.size && bytes[start.to_i32] == 0x23_u8 && bytes[(start + 1).to_i32] == 0x7b_u8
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
