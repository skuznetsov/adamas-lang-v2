module AdamasV2
  enum DecimalUInt64LiteralStatus
    NotCandidate
    Malformed
    OutOfRange
    Valid
  end

  struct DecimalUInt64LiteralResult
    getter status : DecimalUInt64LiteralStatus
    getter value : UInt64?

    def initialize(@status : DecimalUInt64LiteralStatus, @value : UInt64? = nil)
    end
  end

  # Decodes only the explicit decimal `_u64` literal production. Legacy
  # decimal and hexadecimal literals retain their existing parser paths.
  module DecimalUInt64Literal
    SUFFIX    = "_u64"
    MAX_VALUE = 18_446_744_073_709_551_615_u64

    def self.decode(spelling : String) : UInt64?
      result = inspect(spelling)
      result.value if result.status.valid?
    end

    def self.inspect(spelling : String) : DecimalUInt64LiteralResult
      return DecimalUInt64LiteralResult.new(DecimalUInt64LiteralStatus::NotCandidate) unless spelling.ends_with?(SUFFIX)

      body = spelling.byte_slice(0, spelling.bytesize - SUFFIX.bytesize)
      return DecimalUInt64LiteralResult.new(DecimalUInt64LiteralStatus::NotCandidate) if body.empty?
      return DecimalUInt64LiteralResult.new(DecimalUInt64LiteralStatus::NotCandidate) unless body.each_byte.all? do |byte|
                                                                                               (byte >= 0x30_u8 && byte <= 0x39_u8) || byte == 0x5f_u8
                                                                                             end

      return DecimalUInt64LiteralResult.new(DecimalUInt64LiteralStatus::Malformed) unless valid_decimal_body?(body)

      value = 0_u64
      body.each_byte do |byte|
        next if byte == 0x5f_u8

        digit = (byte - 0x30_u8).to_u64
        if value > (MAX_VALUE - digit) // 10_u64
          return DecimalUInt64LiteralResult.new(DecimalUInt64LiteralStatus::OutOfRange)
        end
        value = value * 10_u64 + digit
      end

      DecimalUInt64LiteralResult.new(DecimalUInt64LiteralStatus::Valid, value)
    end

    private def self.valid_decimal_body?(body : String) : Bool
      return false if body.empty?
      return false if body.byte_at(0) == 0x30_u8 && body.bytesize > 1

      previous_was_digit = false
      body.to_slice.each_with_index do |byte, index|
        if byte >= 0x30_u8 && byte <= 0x39_u8
          return false if index == 0 && byte == 0x30_u8 && body.bytesize > 1
          previous_was_digit = true
        elsif byte == 0x5f_u8
          return false unless previous_was_digit && index + 1 < body.bytesize
          following = body.byte_at(index + 1)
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
