class ReceiverBraceDecimalInt64Inspect
  def inspect(body : String) : DecimalInt64LiteralResult
    digits = body
    return DecimalInt64LiteralResult.new(DecimalInt64LiteralStatus::NotCandidate) unless digits.each_byte.all? { |byte| byte >= 0x30_u8 && byte <= 0x39_u8 }
    DecimalInt64LiteralResult.new(DecimalInt64LiteralStatus::Valid, 0_i64, body)
  end
end
