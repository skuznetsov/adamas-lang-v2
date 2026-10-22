module AdamasV2
  # Historical eager facade over the shared scan cursor.
  class Lexer
    KEYWORDS = LexerKeywords::KEYWORDS

    @revision : SourceRevision

    def initialize(@revision : SourceRevision)
    end

    def lex : LexedRevision
      return invalid_encoding_result unless @revision.valid_utf8?

      cursor = LexScanCursor.new(@revision, LexScanUse::LegacyProjection)
      while cursor.consume(LexScanContext.new(LexScanDecision::Legacy))
      end
      cursor.publish
    end

    private def invalid_encoding_result : LexedRevision
      bytes = @revision.bytes
      start_byte, end_byte = first_invalid_utf8_range(bytes)
      covered = RawByteRange.new(@revision, 0, @revision.byte_size)
      offending = RawByteRange.new(@revision, start_byte.to_i64, end_byte.to_i64)
      diagnostic = LexDiagnostic.new(LexDiagnosticCode::InvalidEncoding, "invalid UTF-8 byte sequence", offending)
      invalid = LexInvalidEncoding.new(covered, diagnostic)
      eof = RawByteRange.new(@revision, @revision.byte_size, @revision.byte_size)
      LexedRevision.new(@revision, LexStatus::InvalidEncoding, nil, [] of LexItem, [covered], eof, invalid)
    end

    private def first_invalid_utf8_range(bytes : Bytes) : Tuple(Int32, Int32)
      index = 0
      while index < bytes.size
        first = bytes[index].to_i32
        if first < 0x80
          index += 1
        elsif first >= 0xc2 && first <= 0xdf
          return {index, bytes.size} if index + 1 >= bytes.size
          return {index, index + 1} unless continuation_at?(bytes, index + 1)
          index += 2
        elsif first >= 0xe0 && first <= 0xef
          return {index, bytes.size} if index + 1 >= bytes.size
          second = bytes[index + 1].to_i32
          unless continuation?(second)
            return {index, index + 1}
          end
          if (first == 0xe0 && second < 0xa0) || (first == 0xed && second > 0x9f)
            return {index, index + 2}
          end
          return {index, bytes.size} if index + 2 >= bytes.size
          return {index, index + 2} unless continuation_at?(bytes, index + 2)
          index += 3
        elsif first >= 0xf0 && first <= 0xf4
          return {index, bytes.size} if index + 1 >= bytes.size
          second = bytes[index + 1].to_i32
          unless continuation?(second)
            return {index, index + 1}
          end
          if (first == 0xf0 && second < 0x90) || (first == 0xf4 && second > 0x8f)
            return {index, index + 2}
          end
          return {index, bytes.size} if index + 2 >= bytes.size
          return {index, index + 2} unless continuation_at?(bytes, index + 2)
          return {index, bytes.size} if index + 3 >= bytes.size
          return {index, index + 3} unless continuation_at?(bytes, index + 3)
          index += 4
        else
          return {index, index + 1}
        end
      end
      {0, 1}
    end

    private def continuation_at?(bytes : Bytes, index : Int32) : Bool
      index < bytes.size && continuation?(bytes[index].to_i32)
    end

    private def continuation?(byte : Int32) : Bool
      byte >= 0x80 && byte <= 0xbf
    end
  end
end
