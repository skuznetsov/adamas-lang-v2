module AdamasV2
  enum DecimalFloatLiteralStatus
    NotCandidate
    Malformed
    Valid
  end

  struct DecimalFloatLiteralResult
    getter status : DecimalFloatLiteralStatus
    getter finish_byte : Int32
    getter normalized_value : String?
    getter kind : FloatLiteralKind?

    def initialize(
      @status : DecimalFloatLiteralStatus,
      @finish_byte : Int32,
      @normalized_value : String? = nil,
      @kind : FloatLiteralKind? = nil,
    )
    end
  end

  private struct DecimalFloatDigitRun
    getter finish_byte : Int32
    getter digits : String
    getter valid : Bool

    def initialize(@finish_byte : Int32, @digits : String, @valid : Bool)
    end
  end

  # Source-only decimal floating-literal grammar. It deliberately does not
  # convert to Float32/Float64 or decide whether a value is semantically
  # usable as an array length.
  module DecimalFloatLiteral
    FLOAT32_SUFFIX = "f32"
    FLOAT64_SUFFIX = "f64"

    def self.scan(bytes : Bytes, start_byte : Int32 = 0) : DecimalFloatLiteralResult
      return DecimalFloatLiteralResult.new(DecimalFloatLiteralStatus::NotCandidate, start_byte) if start_byte < 0 || start_byte >= bytes.size

      cursor = start_byte
      sign_byte : UInt8? = nil
      if bytes[cursor].in?(0x2b_u8, 0x2d_u8)
        sign_byte = bytes[cursor]
        cursor += 1
      end

      integer = digit_run(bytes, cursor)
      return DecimalFloatLiteralResult.new(DecimalFloatLiteralStatus::NotCandidate, start_byte) if integer.digits.empty?

      cursor = integer.finish_byte
      has_fraction = false
      fraction = ""
      if cursor + 1 < bytes.size && bytes[cursor] == 0x2e_u8 && decimal_digit?(bytes[cursor + 1])
        has_fraction = true
        fraction_run = digit_run(bytes, cursor + 1)
        fraction = fraction_run.digits
        cursor = fraction_run.finish_byte
      end

      has_exponent = false
      exponent_marker = ""
      exponent_sign : UInt8? = nil
      exponent = ""
      # Crystal permits one separator immediately before the exponent
      # marker, but separators after the marker/sign remain malformed.
      if cursor + 1 < bytes.size && bytes[cursor] == 0x5f_u8 &&
         bytes[cursor + 1].in?(0x65_u8, 0x45_u8)
        cursor += 1
      end

      if cursor < bytes.size && bytes[cursor].in?(0x65_u8, 0x45_u8)
        has_exponent = true
        exponent_marker = String.new(Bytes[bytes[cursor]])
        cursor += 1
        if cursor < bytes.size && bytes[cursor].in?(0x2b_u8, 0x2d_u8)
          exponent_sign = bytes[cursor]
          cursor += 1
        end
        exponent_run = digit_run(bytes, cursor)
        exponent = exponent_run.digits
        cursor = exponent_run.finish_byte
      end

      kind = FloatLiteralKind::Float64
      has_typed_suffix = false
      # The underscore before the type is optional.
      suffix_start = cursor < bytes.size && bytes[cursor] == 0x5f_u8 ? cursor + 1 : cursor
      if bytes_match?(bytes, suffix_start, FLOAT32_SUFFIX)
        kind = FloatLiteralKind::Float32
        has_typed_suffix = true
        cursor = suffix_start + FLOAT32_SUFFIX.bytesize
      elsif bytes_match?(bytes, suffix_start, FLOAT64_SUFFIX)
        kind = FloatLiteralKind::Float64
        has_typed_suffix = true
        cursor = suffix_start + FLOAT64_SUFFIX.bytesize
      end

      has_float_marker = has_fraction || has_exponent || has_typed_suffix
      return DecimalFloatLiteralResult.new(DecimalFloatLiteralStatus::NotCandidate, start_byte) unless has_float_marker

      # Let the integer scanner retain Crystal's leading-zero diagnostic
      # precedence for float-shaped spellings such as `01.0` and `01e2`.
      return DecimalFloatLiteralResult.new(DecimalFloatLiteralStatus::NotCandidate, start_byte) if leading_zero?(integer.digits)

      malformed = !integer.valid || (has_fraction && fraction.empty?) ||
                  (has_exponent && exponent.empty?)

      # An underscore after the numeric body is either the exact Crystal type
      # suffix (consumed above) or an invalid numeric suffix/separator.
      malformed ||= cursor < bytes.size && bytes[cursor] == 0x5f_u8

      if malformed
        return DecimalFloatLiteralResult.new(DecimalFloatLiteralStatus::Malformed, cursor)
      end

      normalized = String.build do |io|
        io.write_byte(sign_byte) if sign_byte
        io << integer.digits
        if has_fraction
          io.write_byte(0x2e_u8)
          io << fraction
        end
        if has_exponent
          io << exponent_marker
          io.write_byte(exponent_sign) if exponent_sign
          io << exponent
        end
      end
      DecimalFloatLiteralResult.new(DecimalFloatLiteralStatus::Valid, cursor, normalized, kind)
    end

    def self.inspect(spelling : String) : DecimalFloatLiteralResult
      result = scan(spelling.to_slice)
      return result unless result.status.valid?
      return DecimalFloatLiteralResult.new(DecimalFloatLiteralStatus::Malformed, result.finish_byte) unless result.finish_byte == spelling.bytesize

      result
    end

    private def self.digit_run(bytes : Bytes, start_byte : Int32) : DecimalFloatDigitRun
      unless start_byte < bytes.size && decimal_digit?(bytes[start_byte])
        return DecimalFloatDigitRun.new(start_byte, "", false)
      end

      cursor = start_byte
      digits = String.build do |io|
        while cursor < bytes.size
          byte = bytes[cursor]
          if decimal_digit?(byte)
            io.write_byte(byte)
            cursor += 1
          elsif byte == 0x5f_u8 && cursor + 1 < bytes.size && decimal_digit?(bytes[cursor + 1])
            cursor += 1
          else
            break
          end
        end
      end

      valid = !digits.empty?
      # A separator before a run's first digit is never consumed by digit_run;
      # internal separators were consumed only when followed by a digit.
      DecimalFloatDigitRun.new(cursor, digits, valid)
    end

    private def self.leading_zero?(digits : String) : Bool
      digits.bytesize > 1 && digits.byte_at(0) == 0x30_u8
    end

    private def self.decimal_digit?(byte : UInt8) : Bool
      byte >= 0x30_u8 && byte <= 0x39_u8
    end

    private def self.bytes_match?(bytes : Bytes, start_byte : Int32, spelling : String) : Bool
      return false if start_byte < 0 || start_byte + spelling.bytesize > bytes.size

      spelling_bytes = spelling.to_slice
      index = 0
      while index < spelling_bytes.size
        return false unless bytes[start_byte + index] == spelling_bytes[index]
        index += 1
      end
      true
    end
  end
end
