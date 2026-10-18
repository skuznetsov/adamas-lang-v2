module AdamasV2
  enum IntegerLiteralKind
    Decimal
    HexUInt8
    DecimalUInt64
    DecimalUInt8
  end

  # Numeric source identity is kept separately from the normalized value. The
  # spelling is validated against the owned source span when a tree is built.
  struct IntegerLiteralPayload
    getter raw_spelling : String
    getter value : Int64 | UInt64
    getter kind : IntegerLiteralKind

    def initialize(@raw_spelling : String, @value : Int64 | UInt64, @kind : IntegerLiteralKind)
      raise ArgumentError.new("integer literal spelling cannot be empty") if @raw_spelling.empty?
    end
  end
end
