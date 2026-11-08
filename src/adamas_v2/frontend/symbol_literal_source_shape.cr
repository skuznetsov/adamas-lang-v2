module AdamasV2
  # The bounded bare-symbol spelling shared by the scanner and immutable
  # syntax validator. The admitted name alphabet is ASCII-only.
  private module SymbolLiteralSourceShape
    # Returns the exact token name and ending byte, or nil when the spelling
    # continues with a deferred identifier suffix. This is shared by scanning
    # and tree validation so a forged prefix cannot become a leaf token.
    def self.read(bytes : Bytes, start_byte : Int32) : Tuple(String, Int32)?
      return nil if start_byte < 0 || start_byte >= bytes.size - 1
      return nil unless bytes[start_byte] == 0x3a_u8 && ascii_start_byte?(bytes[start_byte + 1])

      cursor = start_byte + 2
      while cursor < bytes.size
        byte = bytes[cursor]
        if ascii_continue_byte?(byte)
          cursor += 1
        elsif byte == 0x3f_u8
          # Question-mark is an identifier suffix in Crystal.
          cursor += 1
          break
        elsif byte.in?(0x21_u8, 0x3d_u8)
          # `!` and `=` are suffixes unless this byte begins an operator.
          break if cursor + 1 < bytes.size && bytes[cursor + 1] == 0x3d_u8
          cursor += 1
          break
        elsif byte >= 0x80_u8
          # The revision is already UTF-8 validated. Only U+0080..U+009F are
          # lexer boundaries here; every other non-ASCII codepoint continues
          # the Crystal identifier and is outside this admitted alphabet.
          return nil unless byte == 0xc2_u8 && cursor + 1 < bytes.size &&
                            bytes[cursor + 1] >= 0x80_u8 && bytes[cursor + 1] <= 0x9f_u8
          break
        else
          break
        end
      end

      {String.new(bytes[start_byte + 1...cursor]), cursor}
    end

    def self.ascii_start_byte?(byte : UInt8) : Bool
      (byte >= 0x41_u8 && byte <= 0x5a_u8) ||
        (byte >= 0x61_u8 && byte <= 0x7a_u8) || byte == 0x5f_u8
    end

    def self.ascii_continue_byte?(byte : UInt8) : Bool
      ascii_start_byte?(byte) || (byte >= 0x30_u8 && byte <= 0x39_u8)
    end

    def self.valid_name?(name : String) : Bool
      bytes = name.to_slice
      return false if bytes.empty? || !ascii_start_byte?(bytes[0])

      body_end = bytes.size
      body_end -= 1 if bytes[body_end - 1].in?(0x3f_u8, 0x21_u8, 0x3d_u8)

      index = 1
      while index < body_end
        return false unless ascii_continue_byte?(bytes[index])
        index += 1
      end
      true
    end

    def self.valid_span?(revision : SourceRevision, span : SourceSpan, name : String) : Bool
      return false unless valid_name?(name)
      return false if span.start_byte < 0 || span.end_byte > revision.byte_size || span.start_byte > Int32::MAX

      bytes = revision.bytes
      spelling = read(bytes, span.start_byte.to_i32)
      !!(spelling && spelling[0] == name && spelling[1].to_i64 == span.end_byte)
    end
  end
end
