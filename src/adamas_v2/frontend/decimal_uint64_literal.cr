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

      digits = DecimalIntegerDigits.inspect(body, MAX_VALUE)
      case digits.status
      when .malformed?, .leading_zero?
        DecimalUInt64LiteralResult.new(DecimalUInt64LiteralStatus::Malformed)
      when .out_of_range?
        DecimalUInt64LiteralResult.new(DecimalUInt64LiteralStatus::OutOfRange)
      when .valid?
        value = digits.magnitude || raise ArgumentError.new("valid decimal UInt64 digits require a magnitude")
        DecimalUInt64LiteralResult.new(DecimalUInt64LiteralStatus::Valid, value)
      else
        raise ArgumentError.new("unhandled decimal UInt64 digit status")
      end
    end
  end
end
