module AdamasV2
  # Decodes an unsuffixed signed decimal spelling within the parser's admitted
  # Int64 checkpoint. Crystal's wider unsuffixed UInt64 inference remains
  # outside this parser slice.
  module DecimalBareInt64Literal
    def self.inspect(spelling : String) : DecimalInt64LiteralResult
      SignedDecimalInt64Decoder.inspect(spelling)
    end

    def self.decode(spelling : String) : Int64?
      result = inspect(spelling)
      result.value if result.status.valid?
    end
  end
end
