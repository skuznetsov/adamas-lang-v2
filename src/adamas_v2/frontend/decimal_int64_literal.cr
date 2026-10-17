module AdamasV2
  enum DecimalInt64LiteralStatus
    NotCandidate
    OutOfRange
    Valid
    LeadingZero
  end

  struct DecimalInt64LiteralResult
    getter status : DecimalInt64LiteralStatus
    getter value : Int64?
    getter normalized_value : String?

    def initialize(
      @status : DecimalInt64LiteralStatus,
      @value : Int64? = nil,
      @normalized_value : String? = nil,
    )
    end
  end

  # Applies a sign and the Int64 magnitude limits to a shared decimal digit
  # run. The raw sign is retained in normalized text because it is observable
  # in the pinned Crystal AST.
  module SignedDecimalInt64Decoder
    MAX_POSITIVE_MAGNITUDE = 9_223_372_036_854_775_807_u64
    MAX_NEGATIVE_MAGNITUDE = 9_223_372_036_854_775_808_u64

    def self.inspect(body : String) : DecimalInt64LiteralResult
      return DecimalInt64LiteralResult.new(DecimalInt64LiteralStatus::NotCandidate) if body.empty?

      negative = body.byte_at(0) == 0x2d_u8
      positive = body.byte_at(0) == 0x2b_u8
      digit_start = (negative || positive) ? 1 : 0
      return DecimalInt64LiteralResult.new(DecimalInt64LiteralStatus::NotCandidate) if digit_start == body.bytesize

      digits = body.byte_slice(digit_start, body.bytesize - digit_start)
      limit = negative ? MAX_NEGATIVE_MAGNITUDE : MAX_POSITIVE_MAGNITUDE
      decoded = DecimalIntegerDigits.inspect(digits, limit)
      case decoded.status
      when .malformed?
        DecimalInt64LiteralResult.new(DecimalInt64LiteralStatus::NotCandidate)
      when .leading_zero?
        DecimalInt64LiteralResult.new(DecimalInt64LiteralStatus::LeadingZero)
      when .out_of_range?
        DecimalInt64LiteralResult.new(DecimalInt64LiteralStatus::OutOfRange)
      when .valid?
        magnitude = decoded.magnitude || raise ArgumentError.new("valid decimal digit result requires a magnitude")
        value = if negative
                  if magnitude == MAX_NEGATIVE_MAGNITUDE
                    Int64::MIN
                  else
                    -magnitude.to_i64
                  end
                else
                  magnitude.to_i64
                end
        normalized_digits = decoded.normalized_digits || raise ArgumentError.new("valid decimal digit result requires normalized text")
        normalized_value = String.build do |io|
          io.write_byte(body.byte_at(0)) if negative || positive
          io << normalized_digits
        end
        DecimalInt64LiteralResult.new(DecimalInt64LiteralStatus::Valid, value, normalized_value)
      else
        raise ArgumentError.new("unhandled decimal digit status")
      end
    end
  end

  # Decodes signed or unsigned decimal `_i64` spellings with separators only
  # between digits.
  # The normalized text retains an explicit sign because it is observable in
  # the pinned Crystal AST even though the payload stores the decoded Int64.
  module DecimalInt64Literal
    SUFFIX                 = "_i64"
    MAX_POSITIVE_MAGNITUDE = SignedDecimalInt64Decoder::MAX_POSITIVE_MAGNITUDE
    MAX_NEGATIVE_MAGNITUDE = SignedDecimalInt64Decoder::MAX_NEGATIVE_MAGNITUDE

    def self.inspect(spelling : String) : DecimalInt64LiteralResult
      return DecimalInt64LiteralResult.new(DecimalInt64LiteralStatus::NotCandidate) unless spelling.ends_with?(SUFFIX)

      body = spelling.byte_slice(0, spelling.bytesize - SUFFIX.bytesize)
      SignedDecimalInt64Decoder.inspect(body)
    end

    def self.decode(spelling : String) : Int64?
      result = inspect(spelling)
      result.value if result.status.valid?
    end
  end
end
