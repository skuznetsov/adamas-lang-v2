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
    InstanceVariable
    ClassVariable
    Assign
    PlusAssign
    MinusAssign
    StarAssign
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
    Dot
    Or
    BitwiseAnd
    Comma
    StringLiteral
    And
    Question
    Pipe
    LeftBracket
    RightBracket
    Bang
    LeftBrace
    RightBrace
    FatArrow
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
    MalformedDecimalUInt64
    DecimalUInt64OutOfRange
    MalformedClassVariable
    UnterminatedString
    MalformedInteger
    InvalidIntegerSuffix
    IntegerOutOfRange
  end

  # Invalid UTF-8 is a raw-byte diagnostic rather than a source-span item.
  class LexDiagnostic
    getter code : LexDiagnosticCode
    getter message : String
    getter offending_range : RawByteRange

    def initialize(@code : LexDiagnosticCode, @message : String, @offending_range : RawByteRange)
    end
  end

  private module LexerKeywords
    KEYWORDS = {
      "abstract", "alias", "alignof", "annotation", "as", "as?", "asm",
      "begin", "break", "case", "class", "def", "do", "else", "elsif",
      "end", "ensure", "enum", "extend", "false", "for", "fun", "if",
      "in", "include", "instance_alignof", "instance_sizeof", "is_a?", "lib",
      "macro", "module", "next", "nil", "nil?", "of", "offsetof", "out",
      "pointerof", "private", "protected", "require", "rescue", "responds_to?",
      "return", "select", "self", "sizeof", "struct", "super", "then", "true",
      "type", "typeof", "uninitialized", "union", "unless", "until", "verbatim",
      "when", "while", "with", "yield",
    }
  end

  private enum LexScanDecision
    Legacy
    TypeColon
    NotTypeColon
    TypeSyntax
    IndexRead
    EmptyTypedHash
    EmptyTypedArray
  end

  # The base scanner grammar and expression delimiter permissions compose
  # independently. A ternary scope must survive nested postfix/type decisions.
  private struct LexScanContext
    getter base_decision : LexScanDecision
    getter ternary_delimiters_enabled : Bool
    getter brace_call_block_tokens_enabled : Bool

    def initialize(
      @base_decision : LexScanDecision,
      @ternary_delimiters_enabled : Bool = false,
      @brace_call_block_tokens_enabled : Bool = false,
    )
    end

    def ternary_delimiters_enabled? : Bool
      @ternary_delimiters_enabled
    end

    def brace_call_block_tokens_enabled? : Bool
      @brace_call_block_tokens_enabled
    end

    def with_base_decision(decision : LexScanDecision) : self
      LexScanContext.new(decision, @ternary_delimiters_enabled, @brace_call_block_tokens_enabled)
    end

    def with_ternary_delimiters(enabled : Bool = true) : self
      LexScanContext.new(@base_decision, enabled, @brace_call_block_tokens_enabled)
    end

    def with_brace_call_block_tokens(enabled : Bool = true) : self
      LexScanContext.new(@base_decision, @ternary_delimiters_enabled, enabled)
    end

    def ==(other : self) : Bool
      @base_decision == other.base_decision &&
        @ternary_delimiters_enabled == other.ternary_delimiters_enabled &&
        @brace_call_block_tokens_enabled == other.brace_call_block_tokens_enabled
    end
  end

  private enum LexScanCandidateKind
    Token
    Trivia
    Unsupported
    Error
  end

  # A scan event intentionally carries no public item identity. IDs are
  # assigned only after the cursor has covered the complete source revision.
  private class LexScanCandidate
    getter event_kind : LexScanCandidateKind
    getter start_byte : Int32
    getter finish_byte : Int32
    getter token_kind : LexTokenKind?
    getter token_value : String?
    getter trivia_kind : TriviaKind?
    getter unsupported_kind : LexUnsupportedKind?
    getter diagnostic : LexDiagnostic?

    def initialize(
      @event_kind : LexScanCandidateKind,
      @start_byte : Int32,
      @finish_byte : Int32,
      @token_kind : LexTokenKind? = nil,
      @token_value : String? = nil,
      @trivia_kind : TriviaKind? = nil,
      @unsupported_kind : LexUnsupportedKind? = nil,
      @diagnostic : LexDiagnostic? = nil,
    )
    end

    def self.token(kind : LexTokenKind, value : String, start_byte : Int32, finish_byte : Int32) : self
      new(LexScanCandidateKind::Token, start_byte, finish_byte, kind, value)
    end

    def self.trivia(kind : TriviaKind, start_byte : Int32, finish_byte : Int32) : self
      new(LexScanCandidateKind::Trivia, start_byte, finish_byte, trivia_kind: kind)
    end

    def self.unsupported(kind : LexUnsupportedKind, start_byte : Int32, finish_byte : Int32) : self
      new(LexScanCandidateKind::Unsupported, start_byte, finish_byte, unsupported_kind: kind)
    end

    def self.error(diagnostic : LexDiagnostic, start_byte : Int32, finish_byte : Int32) : self
      new(LexScanCandidateKind::Error, start_byte, finish_byte, diagnostic: diagnostic)
    end
  end

  # Persistent reverse history makes a scan checkpoint cheap to retain and
  # restore. Flattening happens once, at publication.
  private class LexScanHistory
    getter candidate : LexScanCandidate
    getter decision : LexScanDecision
    getter context : LexScanContext
    getter previous : LexScanHistory?
    getter count : Int32

    def initialize(@candidate : LexScanCandidate, @context : LexScanContext, @previous : LexScanHistory?)
      @decision = @context.base_decision
      @count = (@previous.try(&.count) || 0) + 1
    end
  end

  private class LexScanOwner
  end

  private class LexScanCheckpoint
    getter position : Int32
    getter status : LexStatus
    getter history : LexScanHistory?
    getter revision_id : SourceRevisionId

    @owner_token : LexScanOwner

    def initialize(@owner_token : LexScanOwner, @revision_id : SourceRevisionId, @position : Int32, @status : LexStatus, @history : LexScanHistory?)
    end

    def validate_for!(owner_token : LexScanOwner, revision : SourceRevision) : Nil
      raise ArgumentError.new("scan checkpoint belongs to another cursor") unless @owner_token.same?(owner_token)
      raise ArgumentError.new("scan checkpoint belongs to another source revision") unless @revision_id == revision.id
    end

    def advance(position : Int32, status : LexStatus, history : LexScanHistory?) : LexScanCheckpoint
      LexScanCheckpoint.new(@owner_token, @revision_id, position, status, history)
    end
  end

  private struct LexScanStep
    getter candidate : LexScanCandidate
    getter checkpoint : LexScanCheckpoint

    def initialize(@candidate : LexScanCandidate, @checkpoint : LexScanCheckpoint)
    end
  end
end
