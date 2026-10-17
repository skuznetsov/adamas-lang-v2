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

  # Validates an ASCII decimal digit run and accumulates it without wrapping.
  # Separators are accepted only between decimal digits.
  module DecimalIntegerDigits
    def self.inspect(spelling : String, limit : UInt64) : DecimalIntegerDigitsResult
      return DecimalIntegerDigitsResult.new(DecimalIntegerDigitsStatus::Malformed) unless valid_spelling?(spelling)

      first_digit = 0_u8
      digit_count = 0
      spelling.each_byte do |byte|
        next if byte == 0x5f_u8
        first_digit = byte if digit_count == 0
        digit_count += 1
      end

      if first_digit == 0x30_u8 && digit_count > 1
        return DecimalIntegerDigitsResult.new(DecimalIntegerDigitsStatus::LeadingZero)
      end

      magnitude = 0_u64
      spelling.each_byte do |byte|
        next if byte == 0x5f_u8

        digit = (byte - 0x30_u8).to_u64
        if digit > limit || magnitude > (limit - digit) // 10_u64
          return DecimalIntegerDigitsResult.new(DecimalIntegerDigitsStatus::OutOfRange)
        end
        magnitude = magnitude * 10_u64 + digit
      end

      normalized = String.build do |io|
        spelling.each_byte do |byte|
          io.write_byte(byte) unless byte == 0x5f_u8
        end
      end
      DecimalIntegerDigitsResult.new(DecimalIntegerDigitsStatus::Valid, magnitude, normalized)
    end

    private def self.valid_spelling?(spelling : String) : Bool
      return false if spelling.empty?

      previous_was_digit = false
      spelling.to_slice.each_with_index do |byte, index|
        if byte >= 0x30_u8 && byte <= 0x39_u8
          previous_was_digit = true
        elsif byte == 0x5f_u8
          return false unless previous_was_digit && index + 1 < spelling.bytesize
          following = spelling.byte_at(index + 1)
          return false unless following >= 0x30_u8 && following <= 0x39_u8
          previous_was_digit = false
        else
          return false
        end
      end

      previous_was_digit
    end
  end
end
