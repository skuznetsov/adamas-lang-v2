module AdamasV2
  enum BaseAwareIntegerLiteralStatus
    NotCandidate
    Malformed
    LeadingZero
    OutOfRange
    Valid
  end

  struct BaseAwareIntegerLiteralResult
    getter status : BaseAwareIntegerLiteralStatus
    getter kind : IntegerLiteralKind?
    getter value : Int64 | UInt64 | Nil
    getter normalized_value : String?

    def initialize(
      @status : BaseAwareIntegerLiteralStatus,
      @kind : IntegerLiteralKind? = nil,
      @value : Int64 | UInt64 | Nil = nil,
      @normalized_value : String? = nil,
    )
    end
  end

  # One checked decoder for the newly admitted radix-aware integer forms.
  # Existing Decimal/UInt8/UInt64 kinds remain handled by their established
  # compatibility decoders and retain their payload meanings.
  module BaseAwareIntegerLiteral
    INT32_MAX_MAGNITUDE  =             2_147_483_647_u64
    INT32_MIN_MAGNITUDE  =             2_147_483_648_u64
    INT64_MAX_MAGNITUDE  = 9_223_372_036_854_775_807_u64
    INT64_MIN_MAGNITUDE  = 9_223_372_036_854_775_808_u64
    UINT32_MAX_MAGNITUDE =             4_294_967_295_u64
    UINT64_MAX_MAGNITUDE = UInt64::MAX

    def self.inspect(spelling : String) : BaseAwareIntegerLiteralResult
      sign_bytes = sign_prefix_bytes(spelling)
      unsigned_body = spelling.byte_slice(sign_bytes, spelling.bytesize - sign_bytes)

      if unsigned_body.starts_with?("0x")
        # Pin's tested signed hexadecimal spelling is the negative form. A
        # positive explicit sign on hexadecimal remains outside this slice.
        return not_candidate if sign_bytes == 1 && spelling.byte_at(0) == 0x2b_u8
        inspect_hex(spelling, unsigned_body, sign_bytes)
      else
        inspect_decimal_suffix(spelling, sign_bytes)
      end
    end

    private def self.inspect_hex(spelling : String, body : String, sign_bytes : Int32) : BaseAwareIntegerLiteralResult
      suffix = if body.ends_with?("_i32")
                 "_i32"
               elsif body.ends_with?("_u32")
                 "_u32"
               elsif body.ends_with?("_u8")
                 return not_candidate
               elsif has_unrecognized_hex_suffix?(body)
                 return not_candidate
               else
                 ""
               end

      digit_end = body.bytesize - suffix.bytesize
      digit_start = 2
      digit_spelling = body.byte_slice(digit_start, digit_end - digit_start)
      negative = sign_bytes == 1 && spelling.byte_at(0) == 0x2d_u8
      positive = sign_bytes == 1 && spelling.byte_at(0) == 0x2b_u8

      if suffix == "_u32" && negative
        return out_of_range
      end

      if suffix == "_i32"
        limit = negative ? INT32_MIN_MAGNITUDE : INT32_MAX_MAGNITUDE
        decoded = DecimalIntegerDigits.inspect(digit_spelling, limit, 16, false)
        return digit_failure(decoded.status) unless decoded.status.valid?
        magnitude = decoded.magnitude || raise ArgumentError.new("valid hexadecimal Int32 requires a magnitude")
        value = signed_value(magnitude, negative)
        return valid(IntegerLiteralKind::HexInt32, value, signed_normalized(value, negative, positive))
      elsif suffix == "_u32"
        decoded = DecimalIntegerDigits.inspect(digit_spelling, UINT32_MAX_MAGNITUDE, 16, false)
        return digit_failure(decoded.status) unless decoded.status.valid?
        magnitude = decoded.magnitude || raise ArgumentError.new("valid hexadecimal UInt32 requires a magnitude")
        normalized = String.build do |io|
          io << '+' if positive
          io << magnitude
        end
        return valid(IntegerLiteralKind::HexUInt32, magnitude, normalized)
      end

      if negative
        decoded = DecimalIntegerDigits.inspect(digit_spelling, INT64_MIN_MAGNITUDE, 16, false)
        return digit_failure(decoded.status) unless decoded.status.valid?
        magnitude = decoded.magnitude || raise ArgumentError.new("valid negative hexadecimal integer requires a magnitude")
        value = signed_value(magnitude, true)
        kind = magnitude <= INT32_MIN_MAGNITUDE ? IntegerLiteralKind::HexInt32 : IntegerLiteralKind::HexInt64
        valid(kind, value, signed_normalized(value, true, false))
      else
        decoded = DecimalIntegerDigits.inspect(digit_spelling, UINT64_MAX_MAGNITUDE, 16, false)
        return digit_failure(decoded.status) unless decoded.status.valid?
        magnitude = decoded.magnitude || raise ArgumentError.new("valid hexadecimal integer requires a magnitude")
        if magnitude <= INT32_MAX_MAGNITUDE
          valid(IntegerLiteralKind::HexInt32, magnitude.to_i64, magnitude.to_s)
        elsif magnitude <= INT64_MAX_MAGNITUDE
          valid(IntegerLiteralKind::HexInt64, magnitude.to_i64, magnitude.to_s)
        else
          valid(IntegerLiteralKind::HexUInt64, magnitude, magnitude.to_s)
        end
      end
    end

    private def self.inspect_decimal_suffix(spelling : String, sign_bytes : Int32) : BaseAwareIntegerLiteralResult
      suffix = if spelling.ends_with?("_i32")
                 "_i32"
               elsif spelling.ends_with?("_u32")
                 "_u32"
               else
                 return not_candidate
               end

      digit_start = sign_bytes
      digit_end = spelling.bytesize - suffix.bytesize
      digits = spelling.byte_slice(digit_start, digit_end - digit_start)
      negative = sign_bytes == 1 && spelling.byte_at(0) == 0x2d_u8
      positive = sign_bytes == 1 && spelling.byte_at(0) == 0x2b_u8

      if suffix == "_i32"
        limit = negative ? INT32_MIN_MAGNITUDE : INT32_MAX_MAGNITUDE
        decoded = DecimalIntegerDigits.inspect(digits, limit)
        return digit_failure(decoded.status) unless decoded.status.valid?
        magnitude = decoded.magnitude || raise ArgumentError.new("valid decimal Int32 requires a magnitude")
        value = signed_value(magnitude, negative)
        valid(IntegerLiteralKind::DecimalInt32, value, signed_normalized(value, negative, positive))
      else
        decoded = DecimalIntegerDigits.inspect(digits, UINT32_MAX_MAGNITUDE)
        return digit_failure(decoded.status) unless decoded.status.valid?
        return out_of_range if negative
        magnitude = decoded.magnitude || raise ArgumentError.new("valid decimal UInt32 requires a magnitude")
        normalized = String.build do |io|
          io << '+' if positive
          io << magnitude
        end
        valid(IntegerLiteralKind::DecimalUInt32, magnitude, normalized)
      end
    end

    private def self.sign_prefix_bytes(spelling : String) : Int32
      return 0 if spelling.empty?
      spelling.byte_at(0).in?(0x2b_u8, 0x2d_u8) ? 1 : 0
    end

    private def self.has_unrecognized_hex_suffix?(body : String) : Bool
      (2...body.bytesize).any? do |index|
        next false unless body.byte_at(index) == 0x5f_u8
        next false unless index + 1 < body.bytesize && suffix_letter?(body.byte_at(index + 1))

        (index + 1...body.bytesize).all? do |suffix_index|
          byte = body.byte_at(suffix_index)
          ascii_letter?(byte) || byte.in?(0x30_u8..0x39_u8) || byte == 0x5f_u8
        end
      end
    end

    private def self.ascii_letter?(byte : UInt8) : Bool
      byte.in?(0x41_u8..0x5a_u8) || byte.in?(0x61_u8..0x7a_u8)
    end

    private def self.suffix_letter?(byte : UInt8) : Bool
      ascii_letter?(byte) && !byte.in?(0x41_u8..0x46_u8) && !byte.in?(0x61_u8..0x66_u8)
    end

    private def self.signed_value(magnitude : UInt64, negative : Bool) : Int64
      return magnitude.to_i64 unless negative
      return Int64::MIN if magnitude == INT64_MIN_MAGNITUDE
      -magnitude.to_i64
    end

    private def self.signed_normalized(value : Int64, negative : Bool, positive : Bool) : String
      return "-#{signed_magnitude(value)}" if negative
      return "+#{signed_magnitude(value)}" if positive
      value.to_s
    end

    private def self.signed_magnitude(value : Int64) : UInt64
      return INT64_MIN_MAGNITUDE if value == Int64::MIN
      value.abs.to_u64
    end

    private def self.digit_failure(status : DecimalIntegerDigitsStatus) : BaseAwareIntegerLiteralResult
      case status
      when .malformed?
        malformed
      when .leading_zero?
        leading_zero
      when .out_of_range?
        out_of_range
      else
        raise ArgumentError.new("valid digit result cannot be a failure")
      end
    end

    private def self.not_candidate : BaseAwareIntegerLiteralResult
      BaseAwareIntegerLiteralResult.new(BaseAwareIntegerLiteralStatus::NotCandidate)
    end

    private def self.malformed : BaseAwareIntegerLiteralResult
      BaseAwareIntegerLiteralResult.new(BaseAwareIntegerLiteralStatus::Malformed)
    end

    private def self.leading_zero : BaseAwareIntegerLiteralResult
      BaseAwareIntegerLiteralResult.new(BaseAwareIntegerLiteralStatus::LeadingZero)
    end

    private def self.out_of_range : BaseAwareIntegerLiteralResult
      BaseAwareIntegerLiteralResult.new(BaseAwareIntegerLiteralStatus::OutOfRange)
    end

    private def self.valid(kind : IntegerLiteralKind, value : Int64 | UInt64, normalized : String) : BaseAwareIntegerLiteralResult
      BaseAwareIntegerLiteralResult.new(BaseAwareIntegerLiteralStatus::Valid, kind, value, normalized)
    end
  end
end
