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
    CharLiteral
    And
    Question
    Pipe
    LeftBracket
    RightBracket
    Bang
    LeftBrace
    RightBrace
    FatArrow
    ProcArrow
    FloorDivision
    ShiftLeft
    ExclusiveIndexRangeDelimiter
    SymbolLiteral
    InclusiveRangeDelimiter
    ExclusiveRangeDelimiter
    MacroControlOpen
    MacroControlClose
    MacroOutputOpen
    MacroOutputClose
    # Keep new variants appended so the existing token ordinals remain stable.
    CompoundAssign
    Tilde
    BitwiseXor
    ShiftRight
    FloatLiteral
    WrappingPlus
    WrappingMinus
    AnnotationOpen
    TripleEqual
    Division
    Modulo
    # Parser-demand spelling for the two admitted special match variables.
    # Append only so existing token ordinals remain stable.
    SpecialVariable
    WrappingStar

    def compound_assignment? : Bool
      self.in?(PlusAssign, MinusAssign, StarAssign, CompoundAssign)
    end
  end

  # One source of truth for Crystal's compound-assignment spellings. The first
  # three keep their established token kinds; the remaining spellings use the
  # generic CompoundAssign kind while retaining their full source spelling.
  private module CompoundAssignmentGrammar
    SPELLINGS = [
      "//=", "**=", "<<=", ">>=", "||=", "&&=", "&+=", "&-=", "&*=",
      "+=", "-=", "*=", "/=", "%=", "|=", "&=", "^=",
    ]

    def self.spelling_at(bytes : Bytes, position : Int32) : String?
      SPELLINGS.each do |spelling|
        return spelling if matches_at?(bytes, position, spelling)
      end
      nil
    end

    def self.token_kind(spelling : String) : LexTokenKind
      case spelling
      when "+=" then LexTokenKind::PlusAssign
      when "-=" then LexTokenKind::MinusAssign
      when "*=" then LexTokenKind::StarAssign
      else           LexTokenKind::CompoundAssign
      end
    end

    def self.operator_stem(kind : LexTokenKind, spelling : String) : String?
      return nil unless SPELLINGS.includes?(spelling) && kind.compound_assignment?
      return nil unless token_kind(spelling) == kind

      spelling.byte_slice(0, spelling.bytesize - 1)
    end

    def self.valid_stem?(stem : String) : Bool
      SPELLINGS.any? do |spelling|
        spelling.byte_slice(0, spelling.bytesize - 1) == stem
      end
    end

    private def self.matches_at?(bytes : Bytes, position : Int32, spelling : String) : Bool
      return false if position < 0 || position + spelling.bytesize > bytes.size

      spelling_bytes = spelling.to_slice
      index = 0
      while index < spelling_bytes.size
        return false unless bytes[position + index] == spelling_bytes[index]
        index += 1
      end
      true
    end
  end

  # Crystal gives percent literals priority over modulo whenever the source
  # begins one of the pinned delimiter forms. The scanner keeps these forms
  # explicitly Unsupported until their literal grammar is admitted.
  private module PercentLiteralSourceShape
    def self.candidate?(bytes : Bytes, position : Int32) : Bool
      !opener_width(position.to_i64, bytes.size.to_i64) { |offset| bytes[offset.to_i32] }.nil?
    end

    def self.opener_width(position : Int64, byte_limit : Int64, &byte_at : Int64 -> UInt8) : Int32?
      return nil if position < 0 || position >= byte_limit - 1 || yield(position) != 0x25_u8

      next_byte = yield(position + 1)
      return 2 if opener?(next_byte)
      return nil unless next_byte.in?(0x69_u8, 0x72_u8, 0x77_u8, 0x57_u8, 0x78_u8, 0x71_u8, 0x51_u8)

      3 if position + 2 < byte_limit && opener?(yield(position + 2))
    end

    private def self.opener?(byte : UInt8) : Bool
      byte.in?(0x28_u8, 0x3c_u8, 0x5b_u8, 0x7b_u8, 0x7c_u8)
    end
  end

  enum TriviaKind
    HorizontalSpace
    Newline
    Comment
    LineContinuation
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
    MalformedCharacterLiteral
    UnterminatedString
    MalformedInteger
    InvalidIntegerSuffix
    IntegerOutOfRange
    DecimalInt64OutOfRange
    MalformedDecimalUInt8
    DecimalUInt8OutOfRange
  end

  private struct CharacterLiteralLexeme
    getter value : String
    getter finish_byte : Int32

    def initialize(@value : String, @finish_byte : Int32)
    end
  end

  # Shared source classifier for the scanner and the public immutable-item
  # validator. It decodes one raw scalar or one admitted simple Char escape,
  # while keeping the source finish byte independent from the decoded value.
  private module CharacterLiteralSourceShape
    def self.deferred_escape?(bytes : Bytes, start_byte : Int32) : Bool
      start_byte >= 0 && start_byte + 2 < bytes.size &&
        bytes[start_byte] == 0x27_u8 && bytes[start_byte + 1] == 0x5c_u8 &&
        bytes[start_byte + 2] == 0x75_u8
    end

    def self.read(bytes : Bytes, start_byte : Int32) : CharacterLiteralLexeme?
      return nil if start_byte < 0 || start_byte >= bytes.size || bytes[start_byte] != 0x27_u8

      scalar_start = start_byte + 1
      return nil if scalar_start >= bytes.size
      first = bytes[scalar_start]

      if first == 0x5c_u8
        escape_byte = scalar_start + 1
        return nil if escape_byte >= bytes.size
        decoded_byte = decoded_simple_escape(bytes[escape_byte])
        return nil unless decoded_byte

        quote_byte = escape_byte + 1
        return nil unless quote_byte < bytes.size && bytes[quote_byte] == 0x27_u8

        return CharacterLiteralLexeme.new(String.new(Bytes[decoded_byte]), quote_byte + 1)
      end

      return nil if first.in?(0x00_u8, 0x27_u8)

      width = scalar_width(first)
      scalar_end = scalar_start + width
      return nil unless scalar_end < bytes.size && bytes[scalar_end] == 0x27_u8

      CharacterLiteralLexeme.new(String.new(bytes[scalar_start...scalar_end]), scalar_end + 1)
    end

    # A malformed character construct consumes through its first unescaped
    # quote, or through EOF when no closing quote exists. This keeps its
    # diagnostic source-bounded without mistaking an escaped apostrophe for
    # the closing delimiter.
    def self.malformed_finish_byte(bytes : Bytes, start_byte : Int32) : Int32
      cursor = start_byte + 1
      while cursor < bytes.size
        if bytes[cursor] == 0x5c_u8
          cursor += 1
          cursor += scalar_width(bytes[cursor]) if cursor < bytes.size
        elsif bytes[cursor] == 0x27_u8
          return cursor + 1
        else
          cursor += scalar_width(bytes[cursor])
        end
      end
      bytes.size
    end

    private def self.decoded_simple_escape(byte : UInt8) : UInt8?
      case byte
      when 0x5c_u8 then 0x5c_u8 # \\
      when 0x27_u8 then 0x27_u8 # \'
      when 0x61_u8 then 0x07_u8 # \a
      when 0x62_u8 then 0x08_u8 # \b
      when 0x65_u8 then 0x1b_u8 # \e
      when 0x66_u8 then 0x0c_u8 # \f
      when 0x6e_u8 then 0x0a_u8 # \n
      when 0x72_u8 then 0x0d_u8 # \r
      when 0x74_u8 then 0x09_u8 # \t
      when 0x76_u8 then 0x0b_u8 # \v
      when 0x30_u8 then 0x00_u8 # \0
      else              nil
      end
    end

    private def self.scalar_width(first : UInt8) : Int32
      if first < 0x80_u8
        1
      elsif first < 0xe0_u8
        2
      elsif first < 0xf0_u8
        3
      else
        4
      end
    end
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
    ExpressionTypeSyntax
    IndexRead
    EmptyTypedHash
    EmptyTypedArray
    NonemptyArray
    DelimitedListIndex
    MethodDefinitionName
  end

  # How the shared scanner is consumed is independent of parser-owned
  # punctuation context. Legacy projection may retain bounded punctuation
  # inside interpolation so the eager lexer can fold the complete string;
  # parser demand still obeys the active expression context.
  private enum LexScanUse
    LegacyProjection
    ParserDemand
  end

  # The base scanner grammar and expression delimiter permissions compose
  # independently. A ternary scope must survive nested postfix/type decisions.
  private struct LexScanContext
    getter base_decision : LexScanDecision
    getter ternary_delimiters_enabled : Bool
    getter brace_call_block_tokens_enabled : Bool
    getter floor_division_tokens_enabled : Bool
    getter multiplicative_tokens_enabled : Bool
    getter symbol_literals_enabled : Bool
    getter common_brace_fat_arrow_tokens_enabled : Bool
    getter regex_operand_enabled : Bool

    def initialize(
      @base_decision : LexScanDecision,
      @ternary_delimiters_enabled : Bool = false,
      @brace_call_block_tokens_enabled : Bool = false,
      @floor_division_tokens_enabled : Bool = false,
      @multiplicative_tokens_enabled : Bool = false,
      @symbol_literals_enabled : Bool = false,
      @common_brace_fat_arrow_tokens_enabled : Bool = false,
      @regex_operand_enabled : Bool = false,
    )
    end

    def ternary_delimiters_enabled? : Bool
      @ternary_delimiters_enabled
    end

    def brace_call_block_tokens_enabled? : Bool
      @brace_call_block_tokens_enabled
    end

    def floor_division_tokens_enabled? : Bool
      @floor_division_tokens_enabled
    end

    def multiplicative_tokens_enabled? : Bool
      @multiplicative_tokens_enabled
    end

    def symbol_literals_enabled? : Bool
      @symbol_literals_enabled
    end

    def type_syntax? : Bool
      @base_decision.in?(LexScanDecision::TypeSyntax, LexScanDecision::ExpressionTypeSyntax)
    end

    def common_brace_fat_arrow_tokens_enabled? : Bool
      @common_brace_fat_arrow_tokens_enabled
    end

    def regex_operand_enabled? : Bool
      @regex_operand_enabled
    end

    def with_base_decision(decision : LexScanDecision) : self
      LexScanContext.new(decision, @ternary_delimiters_enabled, @brace_call_block_tokens_enabled, @floor_division_tokens_enabled, @multiplicative_tokens_enabled, @symbol_literals_enabled, @common_brace_fat_arrow_tokens_enabled, @regex_operand_enabled)
    end

    def with_ternary_delimiters(enabled : Bool = true) : self
      LexScanContext.new(@base_decision, enabled, @brace_call_block_tokens_enabled, @floor_division_tokens_enabled, @multiplicative_tokens_enabled, @symbol_literals_enabled, @common_brace_fat_arrow_tokens_enabled, @regex_operand_enabled)
    end

    def with_brace_call_block_tokens(enabled : Bool = true) : self
      LexScanContext.new(@base_decision, @ternary_delimiters_enabled, enabled, @floor_division_tokens_enabled, @multiplicative_tokens_enabled, @symbol_literals_enabled, @common_brace_fat_arrow_tokens_enabled, @regex_operand_enabled)
    end

    def with_floor_division_tokens(enabled : Bool = true) : self
      LexScanContext.new(@base_decision, @ternary_delimiters_enabled, @brace_call_block_tokens_enabled, enabled, @multiplicative_tokens_enabled, @symbol_literals_enabled, @common_brace_fat_arrow_tokens_enabled, @regex_operand_enabled)
    end

    def with_multiplicative_tokens(enabled : Bool = true) : self
      LexScanContext.new(@base_decision, @ternary_delimiters_enabled, @brace_call_block_tokens_enabled, @floor_division_tokens_enabled, enabled, @symbol_literals_enabled, @common_brace_fat_arrow_tokens_enabled, @regex_operand_enabled)
    end

    def with_symbol_literals(enabled : Bool = true) : self
      LexScanContext.new(@base_decision, @ternary_delimiters_enabled, @brace_call_block_tokens_enabled, @floor_division_tokens_enabled, @multiplicative_tokens_enabled, enabled, @common_brace_fat_arrow_tokens_enabled, @regex_operand_enabled)
    end

    def with_common_brace_fat_arrow_tokens(enabled : Bool = true) : self
      LexScanContext.new(@base_decision, @ternary_delimiters_enabled, @brace_call_block_tokens_enabled, @floor_division_tokens_enabled, @multiplicative_tokens_enabled, @symbol_literals_enabled, enabled, @regex_operand_enabled)
    end

    def with_regex_operand(enabled : Bool = true) : self
      LexScanContext.new(@base_decision, @ternary_delimiters_enabled, @brace_call_block_tokens_enabled, @floor_division_tokens_enabled, @multiplicative_tokens_enabled, @symbol_literals_enabled, @common_brace_fat_arrow_tokens_enabled, enabled)
    end

    def ==(other : self) : Bool
      @base_decision == other.base_decision &&
        @ternary_delimiters_enabled == other.ternary_delimiters_enabled &&
        @brace_call_block_tokens_enabled == other.brace_call_block_tokens_enabled &&
        @floor_division_tokens_enabled == other.floor_division_tokens_enabled &&
        @multiplicative_tokens_enabled == other.multiplicative_tokens_enabled &&
        @symbol_literals_enabled == other.symbol_literals_enabled &&
        @common_brace_fat_arrow_tokens_enabled == other.common_brace_fat_arrow_tokens_enabled &&
        @regex_operand_enabled == other.regex_operand_enabled
    end
  end

  private enum LexScanCandidateKind
    Token
    Trivia
    Unsupported
    Error
    StringOpen
    StringText
    InterpolationOpen
    InterpolationClose
    StringClose
    MacroTemplateText
    MacroTemplateEnd
    MacroVariable
    RegexOpen
    RegexText
    RegexClose
  end

  # Macro delimiters are part of parser-demand scanning only. The stack is
  # persistent because scanner lookahead checkpoints may be restored and
  # replayed under a different lexical context.
  private enum LexMacroFrameKind
    Control
    Output
    Variable
  end

  private enum LexMacroDelimiterKind
    Parenthesis
    Bracket
    Brace
  end

  private class LexMacroDelimiterFrame
    getter kind : LexMacroDelimiterKind
    getter previous : LexMacroDelimiterFrame?

    def initialize(@kind : LexMacroDelimiterKind, @previous : LexMacroDelimiterFrame?)
    end
  end

  private class LexMacroFrame
    getter kind : LexMacroFrameKind
    getter open_byte : Int32
    getter interpolation_host_open_byte : Int32?
    getter delimiters : LexMacroDelimiterFrame?
    getter previous : LexMacroFrame?

    def initialize(
      @kind : LexMacroFrameKind,
      @open_byte : Int32,
      @interpolation_host_open_byte : Int32?,
      @delimiters : LexMacroDelimiterFrame?,
      @previous : LexMacroFrame?,
    )
    end

    def with_delimiter(kind : LexMacroDelimiterKind, opening : Bool) : self
      updated = if opening
                  LexMacroDelimiterFrame.new(kind, @delimiters)
                elsif delimiter = @delimiters
                  delimiter.kind == kind ? delimiter.previous : @delimiters
                else
                  nil
                end
      LexMacroFrame.new(@kind, @open_byte, @interpolation_host_open_byte, updated, @previous)
    end

    def same_frame?(other : LexMacroFrame) : Bool
      return true if same?(other)
      return false unless @kind == other.kind && @open_byte == other.open_byte &&
                          @interpolation_host_open_byte == other.interpolation_host_open_byte
      same_delimiters?(@delimiters, other.delimiters)
    end

    def delimiters_empty? : Bool
      @delimiters.nil?
    end

    private def same_delimiters?(left : LexMacroDelimiterFrame?, right : LexMacroDelimiterFrame?) : Bool
      loop do
        return left.nil? && right.nil? if left.nil? || right.nil?
        return true if left.not_nil!.same?(right.not_nil!)
        return false unless left.not_nil!.kind == right.not_nil!.kind
        left = left.not_nil!.previous
        right = right.not_nil!.previous
      end
    end
  end

  private struct LexMacroFrameStack
    @top : LexMacroFrame?

    def initialize(@top : LexMacroFrame? = nil)
    end

    def top? : LexMacroFrame?
      @top
    end

    def empty? : Bool
      @top.nil?
    end

    def push(kind : LexMacroFrameKind, open_byte : Int32, interpolation_host_open_byte : Int32?) : self
      LexMacroFrameStack.new(LexMacroFrame.new(kind, open_byte, interpolation_host_open_byte, nil, @top))
    end

    def pop : self
      LexMacroFrameStack.new(@top.try(&.previous))
    end

    def with_delimiter(kind : LexMacroDelimiterKind, opening : Bool) : self
      return LexMacroFrameStack.new(@top) unless frame = @top
      LexMacroFrameStack.new(frame.with_delimiter(kind, opening))
    end

    def same?(other : self) : Bool
      left = @top
      right = other.@top
      loop do
        return left.nil? && right.nil? if left.nil? || right.nil?
        return true if left.not_nil!.same?(right.not_nil!)
        return false unless left.not_nil!.same_frame?(right.not_nil!)
        left = left.not_nil!.previous
        right = right.not_nil!.previous
      end
    end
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

    def self.string_open(start_byte : Int32, finish_byte : Int32) : self
      new(LexScanCandidateKind::StringOpen, start_byte, finish_byte)
    end

    def self.string_text(start_byte : Int32, finish_byte : Int32) : self
      new(LexScanCandidateKind::StringText, start_byte, finish_byte)
    end

    def self.interpolation_open(start_byte : Int32, finish_byte : Int32) : self
      new(LexScanCandidateKind::InterpolationOpen, start_byte, finish_byte)
    end

    def self.interpolation_close(start_byte : Int32, finish_byte : Int32) : self
      new(LexScanCandidateKind::InterpolationClose, start_byte, finish_byte)
    end

    def self.string_close(start_byte : Int32, finish_byte : Int32) : self
      new(LexScanCandidateKind::StringClose, start_byte, finish_byte)
    end

    def self.macro_template_text(start_byte : Int32, finish_byte : Int32) : self
      new(LexScanCandidateKind::MacroTemplateText, start_byte, finish_byte)
    end

    def self.macro_template_end(start_byte : Int32, finish_byte : Int32) : self
      new(LexScanCandidateKind::MacroTemplateEnd, start_byte, finish_byte)
    end

    def self.macro_variable(name : String, start_byte : Int32, finish_byte : Int32) : self
      new(LexScanCandidateKind::MacroVariable, start_byte, finish_byte, token_value: name)
    end

    def self.regex_open(start_byte : Int32, finish_byte : Int32) : self
      new(LexScanCandidateKind::RegexOpen, start_byte, finish_byte)
    end

    def self.regex_text(start_byte : Int32, finish_byte : Int32) : self
      new(LexScanCandidateKind::RegexText, start_byte, finish_byte)
    end

    def self.regex_close(start_byte : Int32, finish_byte : Int32, options : String) : self
      new(LexScanCandidateKind::RegexClose, start_byte, finish_byte, token_value: options)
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

  private class LexMacroTemplateControlFrame
    getter kind : LexMacroTemplateControlKind
    getter lexical_seed : LexMacroTemplateLexicalState
    getter string_seed : LexStringFrameStack
    getter macro_seed : LexMacroFrameStack
    getter previous : LexMacroTemplateControlFrame?

    def initialize(
      @kind : LexMacroTemplateControlKind,
      @lexical_seed : LexMacroTemplateLexicalState,
      @string_seed : LexStringFrameStack,
      @macro_seed : LexMacroFrameStack,
      @previous : LexMacroTemplateControlFrame?,
    )
    end

    def same?(other : LexMacroTemplateControlFrame) : Bool
      @kind == other.kind && @lexical_seed.same?(other.lexical_seed) &&
        @string_seed.same?(other.string_seed) && @macro_seed.same?(other.macro_seed) &&
        ((@previous.nil? && other.previous.nil?) ||
          (!@previous.nil? && !other.previous.nil? && @previous.not_nil!.same?(other.previous.not_nil!)))
    end
  end

  private class LexMacroTemplateState
    getter expected_end_end_byte : Int32?
    getter lexical : LexMacroTemplateLexicalState
    getter controls : LexMacroTemplateControlFrame?
    getter end_seen : Bool
    getter end_finish_byte : Int32?
    getter scan_limit_end_byte : Int32?
    getter entry_string_frames : LexStringFrameStack
    getter entry_macro_frames : LexMacroFrameStack

    def initialize(
      @expected_end_end_byte : Int32?,
      @lexical : LexMacroTemplateLexicalState = LexMacroTemplateLexicalState.new,
      @controls : LexMacroTemplateControlFrame? = nil,
      @end_seen : Bool = false,
      @end_finish_byte : Int32? = nil,
      @entry_string_frames : LexStringFrameStack = LexStringFrameStack.new,
      @entry_macro_frames : LexMacroFrameStack = LexMacroFrameStack.new,
      @scan_limit_end_byte : Int32? = nil,
    )
    end

    def self.enter(
      expected_end_end_byte : Int32?,
      string_frames : LexStringFrameStack,
      macro_frames : LexMacroFrameStack,
      scan_limit_end_byte : Int32? = nil,
    ) : self
      new(expected_end_end_byte, entry_string_frames: string_frames, entry_macro_frames: macro_frames,
        scan_limit_end_byte: scan_limit_end_byte)
    end

    def push(kind : LexMacroTemplateControlKind, string_frames : LexStringFrameStack, macro_frames : LexMacroFrameStack) : self
      frame = LexMacroTemplateControlFrame.new(kind, @lexical, string_frames, macro_frames, @controls)
      LexMacroTemplateState.new(@expected_end_end_byte, @lexical, frame, @end_seen, @end_finish_byte, @entry_string_frames, @entry_macro_frames, @scan_limit_end_byte)
    end

    def next_arm(kind : LexMacroTemplateControlKind) : self
      frame = matching_control!(kind)
      LexMacroTemplateState.new(@expected_end_end_byte, frame.lexical_seed, @controls, @end_seen, @end_finish_byte, @entry_string_frames, @entry_macro_frames, @scan_limit_end_byte)
    end

    def pop(kind : LexMacroTemplateControlKind) : self
      frame = matching_control!(kind)
      LexMacroTemplateState.new(@expected_end_end_byte, frame.lexical_seed, frame.previous, @end_seen, @end_finish_byte, @entry_string_frames, @entry_macro_frames, @scan_limit_end_byte)
    end

    def with_lexical(lexical : LexMacroTemplateLexicalState) : self
      LexMacroTemplateState.new(@expected_end_end_byte, lexical, @controls, @end_seen, @end_finish_byte, @entry_string_frames, @entry_macro_frames, @scan_limit_end_byte)
    end

    def mark_end_seen(finish_byte : Int32) : self
      LexMacroTemplateState.new(@expected_end_end_byte, @lexical, @controls, true, finish_byte, @entry_string_frames, @entry_macro_frames, @scan_limit_end_byte)
    end

    def end_matches_expected? : Bool
      expected = @expected_end_end_byte
      expected.nil? || @end_finish_byte == expected
    end

    def controls_empty? : Bool
      @controls.nil?
    end

    def active_control(kind : LexMacroTemplateControlKind) : LexMacroTemplateControlFrame
      matching_control!(kind)
    end

    def same?(other : LexMacroTemplateState) : Bool
      @expected_end_end_byte == other.expected_end_end_byte &&
        @lexical.same?(other.lexical) && @end_seen == other.end_seen &&
        @end_finish_byte == other.end_finish_byte &&
        @scan_limit_end_byte == other.scan_limit_end_byte &&
        @entry_string_frames.same?(other.entry_string_frames) &&
        @entry_macro_frames.same?(other.entry_macro_frames) &&
        ((@controls.nil? && other.controls.nil?) ||
          (!@controls.nil? && !other.controls.nil? && @controls.not_nil!.same?(other.controls.not_nil!)))
    end

    private def matching_control!(kind : LexMacroTemplateControlKind) : LexMacroTemplateControlFrame
      frame = @controls || raise ArgumentError.new("macro template control stack is empty")
      raise ArgumentError.new("macro template control kind does not match active frame") unless frame.kind == kind
      frame
    end
  end

  private class LexScanOwner
  end

  private class LexScanCheckpoint
    getter position : Int32
    getter status : LexStatus
    getter history : LexScanHistory?
    getter string_frames : LexStringFrameStack
    getter macro_frames : LexMacroFrameStack
    getter macro_template_state : LexMacroTemplateState?
    getter revision_id : SourceRevisionId
    @terminal_string_error : Bool

    @owner_token : LexScanOwner

    def initialize(
      @owner_token : LexScanOwner,
      @revision_id : SourceRevisionId,
      @position : Int32,
      @status : LexStatus,
      @history : LexScanHistory?,
      @string_frames : LexStringFrameStack = LexStringFrameStack.new,
      @terminal_string_error : Bool = false,
      @macro_frames : LexMacroFrameStack = LexMacroFrameStack.new,
      @macro_template_state : LexMacroTemplateState? = nil,
    )
    end

    def terminal_string_error? : Bool
      @terminal_string_error
    end

    def validate_for!(owner_token : LexScanOwner, revision : SourceRevision) : Nil
      raise ArgumentError.new("scan checkpoint belongs to another cursor") unless @owner_token.same?(owner_token)
      raise ArgumentError.new("scan checkpoint belongs to another source revision") unless @revision_id == revision.id
    end

    def same?(other : LexScanCheckpoint) : Bool
      @owner_token.same?(other.@owner_token) && @revision_id == other.revision_id &&
        @position == other.position && @status == other.status &&
        @history == other.history && @string_frames.same?(other.string_frames) &&
        @macro_frames.same?(other.macro_frames) &&
        same_macro_template_state?(@macro_template_state, other.macro_template_state) &&
        @terminal_string_error == other.terminal_string_error?
    end

    def advance(
      position : Int32,
      status : LexStatus,
      history : LexScanHistory?,
      string_frames : LexStringFrameStack,
      terminal_string_error : Bool = false,
      macro_frames : LexMacroFrameStack = @macro_frames,
      macro_template_state : LexMacroTemplateState? = @macro_template_state,
    ) : LexScanCheckpoint
      LexScanCheckpoint.new(@owner_token, @revision_id, position, status, history, string_frames, terminal_string_error, macro_frames, macro_template_state)
    end

    def with_macro_template_state(
      state : LexMacroTemplateState?,
      string_frames : LexStringFrameStack = @string_frames,
      macro_frames : LexMacroFrameStack = @macro_frames,
    ) : LexScanCheckpoint
      LexScanCheckpoint.new(@owner_token, @revision_id, @position, @status, @history, string_frames,
        @terminal_string_error, macro_frames, state)
    end

    private def same_macro_template_state?(left : LexMacroTemplateState?, right : LexMacroTemplateState?) : Bool
      if left && right
        left.same?(right)
      else
        left.nil? && right.nil?
      end
    end
  end

  private struct LexScanStep
    getter candidate : LexScanCandidate
    getter checkpoint : LexScanCheckpoint

    def initialize(@candidate : LexScanCandidate, @checkpoint : LexScanCheckpoint)
    end
  end
end
