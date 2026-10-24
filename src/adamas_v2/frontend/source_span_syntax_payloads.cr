module AdamasV2
  enum IntegerLiteralKind
    Decimal
    HexUInt8
    DecimalUInt64
    DecimalUInt8
    HexInt32
    HexInt64
    HexUInt64
    HexUInt32
    DecimalInt32
    DecimalUInt32
  end

  enum FloatLiteralKind
    Float32
    Float64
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

  # Floating literals retain source spelling and their explicit/default type
  # without converting the spelling to a host floating-point value.
  struct FloatLiteralPayload
    getter raw_spelling : String
    getter kind : FloatLiteralKind

    def initialize(@raw_spelling : String, @kind : FloatLiteralKind)
      raise ArgumentError.new("float literal spelling cannot be empty") if @raw_spelling.empty?
    end
  end

  # Source-authenticated shape metadata for one flat multi-assignment node.
  # The child prefix length is explicit so validators never infer assignment
  # ownership from Var-vs-expression node kinds.
  struct MultiAssignmentLayout
    getter target_count : Int32
    getter assignment_span : SourceSpan

    def initialize(@target_count : Int32, @assignment_span : SourceSpan)
      raise ArgumentError.new("MultiAssign target count must be at least two") if @target_count < 2
    end
  end
end
