module AdamasV2
  struct TypedIntegerLiteralResult
    getter finish_byte : Int32
    getter kind : IntegerLiteralKind
    getter value : Int64 | UInt64
    getter normalized_value : String

    def initialize(
      @finish_byte : Int32,
      @kind : IntegerLiteralKind,
      @value : Int64 | UInt64,
      @normalized_value : String,
    )
    end
  end

  # Decodes the integer spellings that the older decoders leave out: binary and
  # octal prefixes, suffixes without an underscore, the 8-, 16- and 128-bit
  # suffixes and unsuffixed values above the Int64 range. Every spelling has one
  # owner: a spelling that an older decoder accepts is never returned here.
  #
  # A 128-bit literal is admitted only while its value fits in 64 bits.
  module TypedIntegerLiteral
    private SUFFIXES = {
      {"i8", IntegerLiteralKind::TypedInt8, 8},
      {"u8", IntegerLiteralKind::TypedUInt8, 8},
      {"i16", IntegerLiteralKind::TypedInt16, 16},
      {"u16", IntegerLiteralKind::TypedUInt16, 16},
      {"i32", IntegerLiteralKind::TypedInt32, 32},
      {"u32", IntegerLiteralKind::TypedUInt32, 32},
      {"i64", IntegerLiteralKind::TypedInt64, 64},
      {"u64", IntegerLiteralKind::TypedUInt64, 64},
      {"i128", IntegerLiteralKind::TypedInt128, 64},
      {"u128", IntegerLiteralKind::TypedUInt128, 64},
    }

    private struct Digits
      getter finish_byte : Int32
      getter magnitude : UInt64
      getter separated : Bool
      getter trailing_separator : Bool

      def initialize(@finish_byte : Int32, @magnitude : UInt64, @separated : Bool, @trailing_separator : Bool)
      end
    end

    def self.inspect(spelling : String) : TypedIntegerLiteralResult?
      result = scan(spelling.to_slice)
      result if result && result.finish_byte == spelling.bytesize
    end

    def self.scan(bytes : Bytes, start_byte : Int32 = 0) : TypedIntegerLiteralResult?
      return if start_byte < 0 || start_byte >= bytes.size
      sign = bytes[start_byte].in?(0x2b_u8, 0x2d_u8) ? bytes[start_byte] : nil
      cursor = sign ? start_byte + 1 : start_byte
      base = radix(bytes, cursor)
      return unless base
      cursor += 2 unless base == 10
      digits = scan_digits(bytes, cursor, base)
      return unless digits

      negative = sign == 0x2d_u8
      cursor = digits.finish_byte
      suffix = SUFFIXES.find { |candidate| bytes_match?(bytes, cursor, candidate[0]) }
      if suffix
        kind = suffix[1]
        return if older_suffix?(kind, base, sign, digits)
        return unless fits?(digits.magnitude, suffix[2], unsigned?(kind), negative)
        cursor += suffix[0].bytesize
      else
        return if digits.trailing_separator
        kind = unsuffixed_kind(digits.magnitude, base, sign)
        return unless kind
      end

      TypedIntegerLiteralResult.new(cursor, kind, signed_value(digits.magnitude, unsigned?(kind), negative), normalized(digits.magnitude, sign))
    end

    private def self.radix(bytes : Bytes, cursor : Int32) : Int32?
      return unless cursor < bytes.size && decimal_digit?(bytes[cursor])
      return 10 unless bytes[cursor] == 0x30_u8 && cursor + 1 < bytes.size
      case following = bytes[cursor + 1]
      when 0x62_u8 then 2
      when 0x6f_u8 then 8
      when 0x78_u8 then 16
      when 0x5f_u8
        # `0_1` is a misspelled octal number, `0_u8` is a zero.
        10 unless cursor + 2 < bytes.size && decimal_digit?(bytes[cursor + 2])
      else
        10 unless decimal_digit?(following)
      end
    end

    # Requires a digit first and single separators between digits. One separator
    # may also stand directly before the suffix.
    private def self.scan_digits(bytes : Bytes, start_byte : Int32, base : Int32) : Digits?
      cursor = start_byte
      magnitude = 0_u64
      separated = false
      after_separator = true
      while cursor < bytes.size
        byte = bytes[cursor]
        if byte == 0x5f_u8
          return if after_separator
          after_separator = true
        else
          digit = digit_value(byte)
          break unless digit && digit < base
          return if magnitude > (UInt64::MAX - digit) // base
          separated = true if after_separator && cursor > start_byte
          magnitude = magnitude * base + digit
          after_separator = false
        end
        cursor += 1
      end
      return if cursor == start_byte
      Digits.new(cursor, magnitude, separated, after_separator)
    end

    private def self.older_suffix?(kind : IntegerLiteralKind, base : Int32, sign : UInt8?, digits : Digits) : Bool
      return false unless digits.trailing_separator
      case base
      when 10
        kind.typed_int32? || kind.typed_u_int32? || kind.typed_int64? ||
          (sign.nil? && (kind.typed_u_int8? || kind.typed_u_int64?))
      when 16
        return false if sign == 0x2b_u8
        kind.typed_int32? || kind.typed_u_int32? || (sign.nil? && kind.typed_u_int8? && !digits.separated)
      else
        false
      end
    end

    private def self.unsuffixed_kind(magnitude : UInt64, base : Int32, sign : UInt8?) : IntegerLiteralKind?
      return if base == 16 && sign != 0x2b_u8
      negative = sign == 0x2d_u8
      if fits?(magnitude, 32, false, negative)
        IntegerLiteralKind::TypedInt32 unless base == 10
      elsif fits?(magnitude, 64, false, negative)
        IntegerLiteralKind::TypedInt64 unless base == 10
      elsif !negative
        IntegerLiteralKind::TypedUInt64
      end
    end

    private def self.fits?(magnitude : UInt64, bits : Int32, unsigned : Bool, negative : Bool) : Bool
      return !negative && magnitude <= UInt64::MAX >> (64 - bits) if unsigned
      limit = 1_u64 << (bits - 1)
      negative ? magnitude <= limit : magnitude < limit
    end

    private def self.unsigned?(kind : IntegerLiteralKind) : Bool
      kind.typed_u_int8? || kind.typed_u_int16? || kind.typed_u_int32? || kind.typed_u_int64? || kind.typed_u_int128?
    end

    private def self.signed_value(magnitude : UInt64, unsigned : Bool, negative : Bool) : Int64 | UInt64
      return magnitude if unsigned
      return magnitude.to_i64 unless negative
      magnitude == 1_u64 << 63 ? Int64::MIN : -magnitude.to_i64
    end

    private def self.normalized(magnitude : UInt64, sign : UInt8?) : String
      String.build do |io|
        io.write_byte(sign) if sign
        io << magnitude
      end
    end

    private def self.digit_value(byte : UInt8) : UInt8?
      case byte
      when 0x30_u8..0x39_u8 then byte - 0x30_u8
      when 0x41_u8..0x46_u8 then byte - 0x37_u8
      when 0x61_u8..0x66_u8 then byte - 0x57_u8
      end
    end

    private def self.decimal_digit?(byte : UInt8) : Bool
      byte.in?(0x30_u8..0x39_u8)
    end

    private def self.bytes_match?(bytes : Bytes, start_byte : Int32, spelling : String) : Bool
      start_byte + spelling.bytesize <= bytes.size && bytes[start_byte, spelling.bytesize] == spelling.to_slice
    end
  end
end
