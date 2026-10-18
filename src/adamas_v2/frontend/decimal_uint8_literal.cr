module AdamasV2
  enum DecimalUInt8LiteralStatus
    NotCandidate
    Malformed
    LeadingZero
    OutOfRange
    Valid
  end

  struct DecimalUInt8LiteralResult
    getter status : DecimalUInt8LiteralStatus
    getter value : Int64?

    def initialize(@status : DecimalUInt8LiteralStatus, @value : Int64? = nil)
    end
  end

  # Decodes only explicit decimal `_u8` literals. The shared digit decoder
  # owns separator validation, leading-zero rules, and checked accumulation.
  module DecimalUInt8Literal
    SUFFIX    = "_u8"
    MAX_VALUE = 255_u64

    def self.decode(spelling : String) : Int64?
      result = inspect(spelling)
      result.value if result.status.valid?
    end

    def self.inspect(spelling : String) : DecimalUInt8LiteralResult
      return DecimalUInt8LiteralResult.new(DecimalUInt8LiteralStatus::NotCandidate) unless spelling.ends_with?(SUFFIX)

      body = spelling.byte_slice(0, spelling.bytesize - SUFFIX.bytesize)
      return DecimalUInt8LiteralResult.new(DecimalUInt8LiteralStatus::NotCandidate) if body.empty?
      return DecimalUInt8LiteralResult.new(DecimalUInt8LiteralStatus::NotCandidate) unless body.each_byte.all? do |byte|
                                                                                             (byte >= 0x30_u8 && byte <= 0x39_u8) || byte == 0x5f_u8
                                                                                           end

      digits = DecimalIntegerDigits.inspect(body, MAX_VALUE)
      case digits.status
      when .malformed?
        DecimalUInt8LiteralResult.new(DecimalUInt8LiteralStatus::Malformed)
      when .leading_zero?
        DecimalUInt8LiteralResult.new(DecimalUInt8LiteralStatus::LeadingZero)
      when .out_of_range?
        DecimalUInt8LiteralResult.new(DecimalUInt8LiteralStatus::OutOfRange)
      when .valid?
        value = digits.magnitude || raise ArgumentError.new("valid decimal UInt8 digits require a magnitude")
        DecimalUInt8LiteralResult.new(DecimalUInt8LiteralStatus::Valid, value.to_i64)
      else
        DecimalUInt8LiteralResult.new(DecimalUInt8LiteralStatus::Malformed)
      end
    end
  end
end
