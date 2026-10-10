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

  # Decodes only contiguous signed or unsigned decimal `_i64` spellings.
  # The normalized text retains an explicit sign because it is observable in
  # the pinned Crystal AST even though the payload stores the decoded Int64.
  module DecimalInt64Literal
    SUFFIX                 = "_i64"
    MAX_POSITIVE_MAGNITUDE = 9_223_372_036_854_775_807_u64
    MAX_NEGATIVE_MAGNITUDE = 9_223_372_036_854_775_808_u64

    def self.inspect(spelling : String) : DecimalInt64LiteralResult
      return DecimalInt64LiteralResult.new(DecimalInt64LiteralStatus::NotCandidate) unless spelling.ends_with?(SUFFIX)

      body = spelling.byte_slice(0, spelling.bytesize - SUFFIX.bytesize)
      return DecimalInt64LiteralResult.new(DecimalInt64LiteralStatus::NotCandidate) if body.empty?

      negative = body.byte_at(0) == 0x2d_u8
      positive = body.byte_at(0) == 0x2b_u8
      digit_start = (negative || positive) ? 1 : 0
      return DecimalInt64LiteralResult.new(DecimalInt64LiteralStatus::NotCandidate) if digit_start == body.bytesize

      digits = body.byte_slice(digit_start, body.bytesize - digit_start)
      # Underscore-separated forms remain outside this focused production.
      # Let the scanner defer them instead of turning them into lexical errors.
      return DecimalInt64LiteralResult.new(DecimalInt64LiteralStatus::NotCandidate) if digits.includes?('_')
      return DecimalInt64LiteralResult.new(DecimalInt64LiteralStatus::NotCandidate) unless digits.each_byte.all? { |byte| byte >= 0x30_u8 && byte <= 0x39_u8 }
      if digits.byte_at(0) == 0x30_u8 && digits.bytesize > 1
        return DecimalInt64LiteralResult.new(DecimalInt64LiteralStatus::LeadingZero)
      end

      limit = negative ? MAX_NEGATIVE_MAGNITUDE : MAX_POSITIVE_MAGNITUDE
      magnitude = 0_u64
      digits.each_byte do |byte|
        digit = (byte - 0x30_u8).to_u64
        if magnitude > (limit - digit) // 10_u64
          return DecimalInt64LiteralResult.new(DecimalInt64LiteralStatus::OutOfRange)
        end
        magnitude = magnitude * 10_u64 + digit
      end

      value = if negative
                if magnitude == MAX_NEGATIVE_MAGNITUDE
                  Int64::MIN
                else
                  -magnitude.to_i64
                end
              else
                magnitude.to_i64
              end
      DecimalInt64LiteralResult.new(DecimalInt64LiteralStatus::Valid, value, body)
    end

    def self.decode(spelling : String) : Int64?
      result = inspect(spelling)
      result.value if result.status.valid?
    end
  end
end
