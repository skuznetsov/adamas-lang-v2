module AdamasV2
  enum DecimalIntegerDigitsStatus
    Malformed
    LeadingZero
    OutOfRange
    Valid
  end

  struct DecimalIntegerDigitsResult
    getter status : DecimalIntegerDigitsStatus
    getter magnitude : UInt64?
    getter normalized_digits : String?

    def initialize(
      @status : DecimalIntegerDigitsStatus,
      @magnitude : UInt64? = nil,
      @normalized_digits : String? = nil,
    )
    end
  end

  # Validates one ASCII radix digit run and accumulates it without wrapping.
  # Separators are accepted only between digits valid for that radix.
  module DecimalIntegerDigits
    def self.inspect(
      spelling : String,
      limit : UInt64,
      radix : Int32 = 10,
      reject_leading_zero : Bool = true,
    ) : DecimalIntegerDigitsResult
      return DecimalIntegerDigitsResult.new(DecimalIntegerDigitsStatus::Malformed) unless radix.in?(10, 16)
      return DecimalIntegerDigitsResult.new(DecimalIntegerDigitsStatus::Malformed) unless valid_spelling?(spelling, radix)

      first_digit = 0_u8
      digit_count = 0
      spelling.each_byte do |byte|
        next if byte == 0x5f_u8
        first_digit = byte if digit_count == 0
        digit_count += 1
      end

      if reject_leading_zero && first_digit == 0x30_u8 && digit_count > 1
        return DecimalIntegerDigitsResult.new(DecimalIntegerDigitsStatus::LeadingZero)
      end

      magnitude = 0_u64
      spelling.each_byte do |byte|
        next if byte == 0x5f_u8

        digit = digit_value(byte, radix).not_nil!.to_u64
        base = radix.to_u64
        if digit > limit || magnitude > (limit - digit) // base
          return DecimalIntegerDigitsResult.new(DecimalIntegerDigitsStatus::OutOfRange)
        end
        magnitude = magnitude * base + digit
      end

      normalized = String.build do |io|
        spelling.each_byte do |byte|
          io.write_byte(byte) unless byte == 0x5f_u8
        end
      end
      DecimalIntegerDigitsResult.new(DecimalIntegerDigitsStatus::Valid, magnitude, normalized)
    end

    private def self.valid_spelling?(spelling : String, radix : Int32) : Bool
      return false if spelling.empty?

      previous_was_digit = false
      spelling.to_slice.each_with_index do |byte, index|
        if digit_value(byte, radix)
          previous_was_digit = true
        elsif byte == 0x5f_u8
          return false unless previous_was_digit && index + 1 < spelling.bytesize
          following = spelling.byte_at(index + 1)
          return false unless digit_value(following, radix)
          previous_was_digit = false
        else
          return false
        end
      end

      previous_was_digit
    end

    private def self.digit_value(byte : UInt8, radix : Int32) : Int32?
      if byte >= 0x30_u8 && byte <= 0x39_u8
        byte.to_i32 - 0x30
      elsif radix == 16 && byte >= 0x41_u8 && byte <= 0x46_u8
        byte.to_i32 - 0x41 + 10
      elsif radix == 16 && byte >= 0x61_u8 && byte <= 0x66_u8
        byte.to_i32 - 0x61 + 10
      else
        nil
      end
    end
  end
end
