module AdamasV2
  enum LexStatus
    Complete
    InvalidEncoding
    LexicalError
    UnsupportedContext
    UnsupportedSyntax
  end

  enum LexTokenKind
    Identifier
    Keyword
    Constant
    Underscore
    IntegerLiteral
    Assign
    Plus
    Minus
    Star
    Less
    LessEqual
    Greater
    GreaterEqual
    EqualEqual
    NotEqual
    LeftParen
    RightParen
    Semicolon
    Colon
    DoubleColon
    Comma
    StringLiteral
  end

  enum TriviaKind
    HorizontalSpace
    Newline
    Comment
  end

  enum LexUnsupportedKind
    Context
    Syntax
  end

  enum LexDiagnosticCode
    BareCarriageReturn
    InvalidEncoding
    LeadingZeroInteger
    UnterminatedString
  end

  # A public handle binds an item slot to the specific lexer arena that owns it.
  class LexItemId
    getter node_ref : NodeRef

    def initialize(@node_ref : NodeRef)
    end
  end

  class LexDiagnostic
    getter code : LexDiagnosticCode
    getter message : String
    getter offending_range : RawByteRange

    def initialize(@code : LexDiagnosticCode, @message : String, @offending_range : RawByteRange)
    end
  end

  abstract class LexItem
    getter id : LexItemId
    getter span : SourceSpan

    protected def initialize(@id : LexItemId, @span : SourceSpan)
    end

    def raw_bytes(revision : SourceRevision) : Bytes
      span.validate_for!(revision)
      RawByteRange.new(revision, span.start_byte, span.end_byte).raw_bytes(revision)
    end
  end

  class LexToken < LexItem
    getter kind : LexTokenKind
    getter value : String

    def initialize(id : LexItemId, span : SourceSpan, @kind : LexTokenKind, @value : String)
      super(id, span)
    end
  end

  class LexTrivia < LexItem
    getter kind : TriviaKind

    def initialize(id : LexItemId, span : SourceSpan, @kind : TriviaKind)
      super(id, span)
    end
  end

  class LexUnsupported < LexItem
    getter kind : LexUnsupportedKind

    def initialize(id : LexItemId, span : SourceSpan, @kind : LexUnsupportedKind)
      super(id, span)
    end
  end

  class LexError < LexItem
    getter diagnostic : LexDiagnostic

    def initialize(id : LexItemId, span : SourceSpan, @diagnostic : LexDiagnostic)
      super(id, span)
    end
  end

  # Invalid UTF-8 is a raw-byte diagnostic rather than a source-span item.
  class LexInvalidEncoding
    getter covered_raw_range : RawByteRange
    getter diagnostic : LexDiagnostic

    def initialize(@covered_raw_range : RawByteRange, @diagnostic : LexDiagnostic)
    end
  end

  class LexedRevision
    getter status : LexStatus
    getter arena_id : ArenaId?
    getter invalid_encoding : LexInvalidEncoding?

    @revision_id : SourceRevisionId
    @items : Array(LexItem)
    @raw_ledger : Array(RawByteRange)
    @eof : SourceSpan | RawByteRange

    def initialize(revision : SourceRevision, @status : LexStatus, @arena_id : ArenaId?, items : Array(LexItem), raw_ledger : Array(RawByteRange), @eof : SourceSpan | RawByteRange, @invalid_encoding : LexInvalidEncoding? = nil)
      @revision_id = revision.id
      @items = items.dup
      @raw_ledger = raw_ledger.dup
      validate_result!(revision)
    end

    def items : Array(LexItem)
      @items.dup
    end

    def raw_ledger : Array(RawByteRange)
      @raw_ledger.dup
    end

    def eof : SourceSpan | RawByteRange
      @eof
    end

    def resolve(id : LexItemId) : LexItem
      owner = @arena_id || raise ArgumentError.new("invalid encoding result has no token arena")
      id.node_ref.validate_for!(owner, @items.size.to_i64)
      @items[id.node_ref.index.to_i32]
    end

    def reconstruct(revision : SourceRevision) : Bytes
      unless @revision_id == revision.id
        raise ArgumentError.new("lexed revision belongs to a different source revision")
      end
      memory = IO::Memory.new
      @raw_ledger.each { |range| memory.write(range.raw_bytes(revision)) }
      memory.to_slice.dup
    end

    private def validate_result!(revision : SourceRevision) : Nil
      if invalid = @invalid_encoding
        unless @status.invalid_encoding? && @arena_id.nil? && @items.empty?
          raise ArgumentError.new("invalid encoding result cannot contain trusted items or arena")
        end
        raise ArgumentError.new("invalid encoding result requires invalid UTF-8 input") if revision.valid_utf8?
        unless invalid.diagnostic.code.invalid_encoding?
          raise ArgumentError.new("invalid encoding result requires an invalid-encoding diagnostic")
        end
        unless eof.is_a?(RawByteRange)
          raise ArgumentError.new("invalid encoding result requires raw-byte EOF")
        end
        invalid.covered_raw_range.validate_for!(revision)
        invalid.diagnostic.offending_range.validate_for!(revision)
        eof.as(RawByteRange).validate_for!(revision)
        unless invalid.covered_raw_range.start_byte == 0 &&
               invalid.covered_raw_range.end_byte == revision.byte_size &&
               invalid.diagnostic.offending_range.start_byte < invalid.diagnostic.offending_range.end_byte &&
               invalid.diagnostic.offending_range.end_byte <= revision.byte_size &&
               eof.start_byte == revision.byte_size && eof.end_byte == revision.byte_size
          raise ArgumentError.new("invalid encoding result ranges are inconsistent")
        end
        validate_ledger!(revision)
        unless @raw_ledger.size == 1 && @raw_ledger.first == invalid.covered_raw_range
          raise ArgumentError.new("invalid encoding ledger must cover the full revision once")
        end
        return
      end

      raise ArgumentError.new("valid lexed result requires valid UTF-8 input") unless revision.valid_utf8?
      owner = @arena_id || raise ArgumentError.new("valid lexed result requires a token arena")
      owner.validate_for!(revision)
      unless eof.is_a?(SourceSpan)
        raise ArgumentError.new("valid lexed result requires SourceSpan EOF")
      end
      eof.as(SourceSpan).validate_for!(revision)
      unless eof.start_byte == revision.byte_size && eof.end_byte == revision.byte_size
        raise ArgumentError.new("EOF must be zero-width at the end of the revision")
      end
      validate_ledger!(revision)
      unless @raw_ledger.size == @items.size
        raise ArgumentError.new("valid lexed items and raw ledger entries must correspond")
      end
      @items.each_with_index do |item, index|
        item.span.validate_for!(revision)
        item.id.node_ref.validate_for!(owner, @items.size.to_i64)
        unless item.id.node_ref.index == index.to_i64
          raise ArgumentError.new("lex item handle index must match its immutable slot")
        end
        range = @raw_ledger[index]
        unless range.start_byte == item.span.start_byte && range.end_byte == item.span.end_byte
          raise ArgumentError.new("lexed item span disagrees with raw ledger")
        end
        if error = item.as?(LexError)
          error.diagnostic.offending_range.validate_for!(revision)
          bytes = error.raw_bytes(revision)
          case error.diagnostic.code
          when .bare_carriage_return?
            unless error.diagnostic.offending_range.start_byte == item.span.start_byte &&
                   error.diagnostic.offending_range.end_byte == item.span.end_byte
              raise ArgumentError.new("bare-carriage-return diagnostic must match its error item")
            end
            unless bytes == Bytes[0x0d_u8]
              raise ArgumentError.new("bare-carriage-return diagnostic must cover one carriage return")
            end
          when .leading_zero_integer?
            first_digit = item.span.start_byte
            first = revision.byte_at(first_digit)
            if first.in?(0x2b_u8, 0x2d_u8)
              first_digit += 1
            end
            unless error.diagnostic.offending_range.start_byte == first_digit &&
                   error.diagnostic.offending_range.end_byte == first_digit + 1
              raise ArgumentError.new("leading-zero diagnostic must point at the leading zero")
            end
            digit_offset = (first_digit - item.span.start_byte).to_i32
            unless digit_offset < bytes.size && bytes[digit_offset] == 0x30_u8 &&
                   bytes.size - digit_offset > 1 &&
                   bytes[digit_offset..].all? { |byte| byte >= 0x30_u8 && byte <= 0x39_u8 }
              raise ArgumentError.new("leading-zero error item must cover a multi-digit decimal spelling")
            end
          when .unterminated_string?
            diagnostic_range = error.diagnostic.offending_range
            at_opening_quote = diagnostic_range.start_byte == error.span.start_byte &&
                               diagnostic_range.end_byte == error.span.start_byte + 1 &&
                               bytes.size > 0 && bytes[0] == 0x22_u8 &&
                               bytes[1..].all? { |byte| !byte.in?(0x00_u8, 0x0a_u8, 0x0d_u8, 0x22_u8, 0x5c_u8) }
            nul_offset = (diagnostic_range.start_byte - error.span.start_byte).to_i32
            at_embedded_nul = nul_offset > 0 && nul_offset < bytes.size &&
                              diagnostic_range.end_byte == diagnostic_range.start_byte + 1 &&
                              bytes[nul_offset] == 0x00_u8 &&
                              bytes[0] == 0x22_u8 &&
                              bytes[1...nul_offset].all? { |byte| !byte.in?(0x00_u8, 0x0a_u8, 0x0d_u8, 0x22_u8, 0x5c_u8) }
            unless error.span.start_byte < revision.byte_size && error.span.end_byte == revision.byte_size &&
                   (at_opening_quote || at_embedded_nul)
              raise ArgumentError.new("unterminated-string error must cover an unclosed single-line quote suffix")
            end
          else
            raise ArgumentError.new("lexical error item has an invalid diagnostic code")
          end
        end
      end
      unsupported = @items.select(LexUnsupported)
      if unsupported.size > 0
        unless unsupported.size == 1 && @items.last.same?(unsupported.first) &&
               unsupported.first.span.end_byte == revision.byte_size
          raise ArgumentError.new("unsupported item must be one final opaque source suffix")
        end
      end
      case @status
      when .complete?
        if @items.any? { |item| item.is_a?(LexUnsupported) || item.is_a?(LexError) }
          raise ArgumentError.new("complete lexed result cannot contain errors or unsupported syntax")
        end
      when .lexical_error?
        unless @items.any?(&.is_a?(LexError))
          raise ArgumentError.new("lexical error status requires a diagnostic item")
        end
      when .unsupported_context?
        unless unsupported.size == 1 && unsupported.first.kind.context? &&
               !@items.any?(&.is_a?(LexError))
          raise ArgumentError.new("unsupported context status requires an unsupported-context item")
        end
      when .unsupported_syntax?
        unless unsupported.size == 1 && unsupported.first.kind.syntax? &&
               !@items.any?(&.is_a?(LexError))
          raise ArgumentError.new("unsupported syntax status requires an unsupported-syntax item")
        end
      else
        raise ArgumentError.new("invalid status for valid UTF-8 input")
      end
    end

    private def validate_ledger!(revision : SourceRevision) : Nil
      expected_start = 0_i64
      @raw_ledger.each do |range|
        range.validate_for!(revision)
        unless range.start_byte == expected_start && range.end_byte > range.start_byte
          raise ArgumentError.new("raw ledger must be an ordered nonempty partition")
        end
        expected_start = range.end_byte
      end
      unless expected_start == revision.byte_size
        raise ArgumentError.new("raw ledger must cover the entire source revision")
      end
    end
  end
end
