module AdamasV2
  # A deliberately bounded, lossless scanner for the first frontend slice.
  # Anything outside its admitted subset remains one explicitly unsupported
  # raw suffix rather than receiving a guessed token classification.
  class Lexer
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

    @revision : SourceRevision
    @bytes : Bytes
    @position : Int32
    @arena : ArenaId?
    @items : Array(LexItem)
    @ledger : Array(RawByteRange)
    @status : LexStatus

    def initialize(@revision : SourceRevision)
      @bytes = Bytes.empty
      @position = 0
      @arena = nil
      @items = [] of LexItem
      @ledger = [] of RawByteRange
      @status = LexStatus::Complete
    end

    def lex : LexedRevision
      unless @revision.valid_utf8?
        return invalid_encoding_result
      end

      @bytes = @revision.bytes
      @position = 0
      @arena = ArenaId.create(@revision, "lexer")
      @items = [] of LexItem
      @ledger = [] of RawByteRange
      @status = LexStatus::Complete

      while @position < @bytes.size
        scan_next
      end

      eof = SourceSpan.new(@revision, @revision.byte_size, @revision.byte_size)
      LexedRevision.new(@revision, @status, @arena, @items, @ledger, eof)
    end

    private def scan_next : Nil
      byte = @bytes[@position]
      case byte
      when 0x20_u8, 0x09_u8
        scan_horizontal_space
      when 0x0a_u8
        add_trivia(TriviaKind::Newline, @position, @position + 1)
        @position += 1
      when 0x0d_u8
        if @position + 1 < @bytes.size && @bytes[@position + 1] == 0x0a_u8
          add_trivia(TriviaKind::Newline, @position, @position + 2)
          @position += 2
        else
          scan_bare_carriage_return
        end
      when 0x23_u8
        if matches_ascii?(@position, "#<loc:")
          scan_unsupported(LexUnsupportedKind::Context)
        else
          scan_comment
        end
      when 0x22_u8
        scan_string_literal
      when 0x2f_u8
        scan_unsupported(LexUnsupportedKind::Context)
      when 0x3a_u8
        if @position + 1 < @bytes.size && @bytes[@position + 1] == 0x3a_u8
          add_token(LexTokenKind::DoubleColon, "::", @position, @position + 2)
          @position += 2
        elsif colon_annotation_context?
          add_token(LexTokenKind::Colon, ":", @position, @position + 1)
          @position += 1
        else
          scan_unsupported(LexUnsupportedKind::Context)
        end
      when 0x2c_u8
        add_token(LexTokenKind::Comma, ",", @position, @position + 1)
        @position += 1
      when 0x2b_u8, 0x2d_u8
        if @position + 1 < @bytes.size && decimal_digit?(@bytes[@position + 1].to_i32)
          scan_integer_or_unsupported(signed: true)
        else
          scan_operator_run
        end
      when 0x3d_u8, 0x2a_u8, 0x3c_u8, 0x3e_u8, 0x21_u8
        scan_operator_run
      when 0x28_u8
        add_token(LexTokenKind::LeftParen, "(", @position, @position + 1)
        @position += 1
      when 0x29_u8
        add_token(LexTokenKind::RightParen, ")", @position, @position + 1)
        @position += 1
      when 0x3b_u8
        add_token(LexTokenKind::Semicolon, ";", @position, @position + 1)
        @position += 1
      when 0x00_u8
        scan_unsupported(LexUnsupportedKind::Syntax)
      else
        if decimal_digit?(byte.to_i32)
          scan_integer_or_unsupported
        else
          scan_identifier_or_unsupported
        end
      end
    end

    private def scan_horizontal_space : Nil
      start = @position
      while @position < @bytes.size && @bytes[@position].in?(0x20_u8, 0x09_u8)
        @position += 1
      end
      add_trivia(TriviaKind::HorizontalSpace, start, @position)
    end

    # Colon is admitted only in the narrow type-annotation shape used by this
    # parser slice. A leading `:name` remains the unsupported symbol/context
    # form recorded by the standalone lexer fixtures.
    private def colon_annotation_context? : Bool
      previous = @items.reverse_each.find { |item| item.is_a?(LexToken) }.as?(LexToken)
      return false unless previous

      if previous.kind.constant?
        return enum_base_colon_context?
      end
      return false unless previous.kind.in?(LexTokenKind::Identifier, LexTokenKind::RightParen)

      cursor = @position + 1
      while cursor < @bytes.size
        byte = @bytes[cursor]
        if byte.in?(0x20_u8, 0x09_u8, 0x0a_u8)
          cursor += 1
        elsif byte == 0x0d_u8 && cursor + 1 < @bytes.size && @bytes[cursor + 1] == 0x0a_u8
          cursor += 2
        elsif byte == 0x23_u8
          cursor += 1
          while cursor < @bytes.size && @bytes[cursor] != 0x0a_u8
            cursor += 1
          end
        else
          codepoint = codepoint_at(cursor)[0]
          return constant_start?(codepoint)
        end
      end
      false
    end

    private def enum_base_colon_context? : Bool
      @items.reverse_each do |item|
        if trivia = item.as?(LexTrivia)
          return false if trivia.kind.newline?
          next
        end
        token = item.as?(LexToken)
        next unless token
        return true if token.kind.keyword? && token.value == "enum"
        return false unless token.kind.constant? || token.kind.double_colon?
      end
      false
    end

    private def scan_comment : Nil
      start = @position
      while @position < @bytes.size && !@bytes[@position].in?(0x0a_u8, 0x00_u8)
        @position += codepoint_at(@position)[1]
      end
      add_trivia(TriviaKind::Comment, start, @position)
    end

    private def scan_string_literal : Nil
      start = @position
      cursor = start + 1
      while cursor < @bytes.size
        byte = @bytes[cursor]
        if byte == 0x22_u8
          value = String.new(@bytes[start + 1...cursor])
          @position = cursor + 1
          add_token(LexTokenKind::StringLiteral, value, start, @position)
          return
        end

        if byte == 0x00_u8
          add_unterminated_string_error(start, cursor)
          return
        end

        if byte.in?(0x0a_u8, 0x0d_u8, 0x5c_u8) ||
           (byte == 0x23_u8 && cursor + 1 < @bytes.size && @bytes[cursor + 1] == 0x7b_u8)
          @position = start
          scan_unsupported(LexUnsupportedKind::Context)
          return
        end

        cursor += codepoint_at(cursor)[1]
      end

      add_unterminated_string_error(start, start)
    end

    private def add_unterminated_string_error(start : Int32, offending_start : Int32) : Nil
      @position = @bytes.size
      span = SourceSpan.new(@revision, start.to_i64, @position.to_i64)
      offending = RawByteRange.new(@revision, offending_start.to_i64, offending_start.to_i64 + 1)
      diagnostic = LexDiagnostic.new(
        LexDiagnosticCode::UnterminatedString,
        "Unterminated string literal",
        offending
      )
      add_item(LexError.new(next_id, span, diagnostic))
      @status = LexStatus::LexicalError if @status.complete?
    end

    private def scan_bare_carriage_return : Nil
      start = @position
      @position += 1
      range = RawByteRange.new(@revision, start.to_i64, @position.to_i64)
      diagnostic = LexDiagnostic.new(
        LexDiagnosticCode::BareCarriageReturn,
        "expected '\\n' after '\\r'",
        range
      )
      add_item(LexError.new(next_id, SourceSpan.new(@revision, start.to_i64, @position.to_i64), diagnostic))
      @status = LexStatus::LexicalError if @status.complete?
    end

    private def scan_identifier_or_unsupported : Nil
      start = @position
      if matches_ascii?(@position, "as?")
        @position += 3
        add_token(LexTokenKind::Keyword, "as?", start, @position)
        return
      end

      codepoint, width = codepoint_at(@position)
      if constant_start?(codepoint)
        @position += width
        while @position < @bytes.size
          current, current_width = codepoint_at(@position)
          break unless identifier_part?(current)

          @position += current_width
        end
        add_token(LexTokenKind::Constant, source_text(start, @position), start, @position)
      elsif identifier_start?(codepoint)
        scan_identifier(start)
      else
        scan_unsupported(LexUnsupportedKind::Syntax)
      end
    end

    private def scan_operator_run : Nil
      start = @position
      if unsupported_operator_at?(start)
        scan_unsupported(LexUnsupportedKind::Syntax)
        return
      end

      spelling, kind = if matches_ascii?(start, "<=")
                         {"<=", LexTokenKind::LessEqual}
                       elsif matches_ascii?(start, ">=")
                         {">=", LexTokenKind::GreaterEqual}
                       elsif matches_ascii?(start, "==")
                         {"==", LexTokenKind::EqualEqual}
                       elsif matches_ascii?(start, "!=")
                         {"!=", LexTokenKind::NotEqual}
                       else
                         case @bytes[start]
                         when 0x3d_u8 then {"=", LexTokenKind::Assign}
                         when 0x2b_u8 then {"+", LexTokenKind::Plus}
                         when 0x2d_u8 then {"-", LexTokenKind::Minus}
                         when 0x2a_u8 then {"*", LexTokenKind::Star}
                         when 0x3c_u8 then {"<", LexTokenKind::Less}
                         when 0x3e_u8 then {">", LexTokenKind::Greater}
                         else
                           scan_unsupported(LexUnsupportedKind::Syntax)
                           return
                         end
                       end

      @position += spelling.bytesize
      add_token(kind, spelling, start, @position)
    end

    private def unsupported_operator_at?(position : Int32) : Bool
      matches_ascii?(position, "===") || matches_ascii?(position, "!==") ||
        matches_ascii?(position, "<=>") || matches_ascii?(position, "<<") ||
        matches_ascii?(position, ">>") || matches_ascii?(position, "=>") ||
        matches_ascii?(position, "=~") || matches_ascii?(position, "!~") ||
        matches_ascii?(position, "+=") || matches_ascii?(position, "-=") ||
        matches_ascii?(position, "*=") || matches_ascii?(position, "**") ||
        matches_ascii?(position, "++") || matches_ascii?(position, "--")
    end

    private def scan_integer_or_unsupported(signed : Bool = false) : Nil
      start = @position
      @position += 1 if signed
      digit_start = @position
      while @position < @bytes.size && decimal_digit?(@bytes[@position].to_i32)
        @position += 1
      end

      if @bytes[digit_start] == 0x30_u8 && @position - digit_start > 1
        span = SourceSpan.new(@revision, start.to_i64, @position.to_i64)
        offending = RawByteRange.new(@revision, digit_start.to_i64, digit_start.to_i64 + 1)
        diagnostic = LexDiagnostic.new(
          LexDiagnosticCode::LeadingZeroInteger,
          "octal constants should be prefixed with 0o",
          offending
        )
        add_item(LexError.new(next_id, span, diagnostic))
        @status = LexStatus::LexicalError if @status.complete?
      elsif numeric_extension_at?(@position)
        @position = start
        scan_unsupported(LexUnsupportedKind::Syntax)
      else
        add_token(LexTokenKind::IntegerLiteral, source_text(start, @position), start, @position)
      end
    end

    private def numeric_extension_at?(position : Int32) : Bool
      return false if position >= @bytes.size
      byte = @bytes[position]
      return true if byte.in?(0x2e_u8, 0x3f_u8, 0x5f_u8)
      return true if byte == 0x21_u8 && !(position + 1 < @bytes.size && @bytes[position + 1] == 0x3d_u8)
      return true if ascii_letter?(byte.to_i32)

      codepoint = codepoint_at(position)[0]
      identifier_start?(codepoint)
    end

    private def decimal_digit?(codepoint : Int32) : Bool
      codepoint >= 0x30 && codepoint <= 0x39
    end

    private def scan_identifier(start : Int32) : Nil
      while @position < @bytes.size
        codepoint, width = codepoint_at(@position)
        break unless identifier_part?(codepoint)

        @position += width
      end

      if @position < @bytes.size && @bytes[@position].in?(0x3f_u8, 0x21_u8) &&
         !(@position + 1 < @bytes.size && @bytes[@position + 1] == 0x3d_u8)
        @position += 1
      end

      value = source_text(start, @position)
      kind = if value == "_"
               LexTokenKind::Underscore
             elsif KEYWORDS.includes?(value) && !identifier_part_or_end_at?(@position)
               LexTokenKind::Keyword
             else
               LexTokenKind::Identifier
             end
      add_token(kind, value, start, @position)
    end

    private def scan_unsupported(kind : LexUnsupportedKind) : Nil
      start = @position
      @position = @bytes.size
      span = SourceSpan.new(@revision, start.to_i64, @position.to_i64)
      add_item(LexUnsupported.new(next_id, span, kind))
      if @status.complete?
        @status = kind.context? ? LexStatus::UnsupportedContext : LexStatus::UnsupportedSyntax
      end
    end

    private def add_token(kind : LexTokenKind, value : String, start : Int32, finish : Int32) : Nil
      span = SourceSpan.new(@revision, start.to_i64, finish.to_i64)
      add_item(LexToken.new(next_id, span, kind, value))
    end

    private def add_trivia(kind : TriviaKind, start : Int32, finish : Int32) : Nil
      span = SourceSpan.new(@revision, start.to_i64, finish.to_i64)
      add_item(LexTrivia.new(next_id, span, kind))
    end

    private def add_item(item : LexItem) : Nil
      @items << item
      @ledger << RawByteRange.new(@revision, item.span.start_byte, item.span.end_byte)
    end

    private def next_id : LexItemId
      owner = @arena || raise ArgumentError.new("lexer arena is unavailable")
      LexItemId.new(NodeRef.new(owner, @items.size.to_i64))
    end

    private def identifier_part_or_end_at?(position : Int32) : Bool
      return false if position >= @bytes.size
      byte = @bytes[position]
      return true if byte.in?(0x3f_u8, 0x21_u8)

      identifier_part?(codepoint_at(position)[0])
    end

    private def identifier_start?(codepoint : Int32) : Bool
      ascii_letter?(codepoint) || codepoint == 0x5f || codepoint > 0x9f
    end

    private def identifier_part?(codepoint : Int32) : Bool
      identifier_start?(codepoint) || (codepoint >= 0x30 && codepoint <= 0x39)
    end

    private def constant_start?(codepoint : Int32) : Bool
      char = codepoint.unsafe_chr
      char.uppercase? || char.titlecase?
    end

    private def ascii_letter?(codepoint : Int32) : Bool
      (codepoint >= 0x41 && codepoint <= 0x5a) || (codepoint >= 0x61 && codepoint <= 0x7a)
    end

    private def codepoint_at(position : Int32) : Tuple(Int32, Int32)
      first = @bytes[position].to_i32
      if first < 0x80
        {first, 1}
      elsif first < 0xe0
        second = @bytes[position + 1].to_i32
        {((first & 0x1f) << 6) | (second & 0x3f), 2}
      elsif first < 0xf0
        second = @bytes[position + 1].to_i32
        third = @bytes[position + 2].to_i32
        {((first & 0x0f) << 12) | ((second & 0x3f) << 6) | (third & 0x3f), 3}
      else
        second = @bytes[position + 1].to_i32
        third = @bytes[position + 2].to_i32
        fourth = @bytes[position + 3].to_i32
        {((first & 0x07) << 18) | ((second & 0x3f) << 12) | ((third & 0x3f) << 6) | (fourth & 0x3f), 4}
      end
    end

    private def source_text(start : Int32, finish : Int32) : String
      String.new(@bytes[start...finish])
    end

    private def matches_ascii?(start : Int32, text : String) : Bool
      raw = text.to_slice
      return false if start + raw.size > @bytes.size
      raw.size.times do |index|
        return false if @bytes[start + index] != raw[index]
      end
      true
    end

    private def invalid_encoding_result : LexedRevision
      bytes = @revision.bytes
      start_byte, end_byte = first_invalid_utf8_range(bytes)
      covered = RawByteRange.new(@revision, 0, @revision.byte_size)
      offending = RawByteRange.new(@revision, start_byte.to_i64, end_byte.to_i64)
      diagnostic = LexDiagnostic.new(LexDiagnosticCode::InvalidEncoding, "invalid UTF-8 byte sequence", offending)
      invalid = LexInvalidEncoding.new(covered, diagnostic)
      eof = RawByteRange.new(@revision, @revision.byte_size, @revision.byte_size)
      LexedRevision.new(@revision, LexStatus::InvalidEncoding, nil, [] of LexItem, [covered], eof, invalid)
    end

    private def first_invalid_utf8_range(bytes : Bytes) : Tuple(Int32, Int32)
      index = 0
      while index < bytes.size
        first = bytes[index].to_i32
        if first < 0x80
          index += 1
        elsif first >= 0xc2 && first <= 0xdf
          return {index, bytes.size} if index + 1 >= bytes.size
          return {index, index + 1} unless continuation_at?(bytes, index + 1)
          index += 2
        elsif first >= 0xe0 && first <= 0xef
          return {index, bytes.size} if index + 1 >= bytes.size
          second = bytes[index + 1].to_i32
          unless continuation?(second)
            return {index, index + 1}
          end
          if (first == 0xe0 && second < 0xa0) || (first == 0xed && second > 0x9f)
            return {index, index + 2}
          end
          return {index, bytes.size} if index + 2 >= bytes.size
          return {index, index + 2} unless continuation_at?(bytes, index + 2)
          index += 3
        elsif first >= 0xf0 && first <= 0xf4
          return {index, bytes.size} if index + 1 >= bytes.size
          second = bytes[index + 1].to_i32
          unless continuation?(second)
            return {index, index + 1}
          end
          if (first == 0xf0 && second < 0x90) || (first == 0xf4 && second > 0x8f)
            return {index, index + 2}
          end
          return {index, bytes.size} if index + 2 >= bytes.size
          return {index, index + 2} unless continuation_at?(bytes, index + 2)
          return {index, bytes.size} if index + 3 >= bytes.size
          return {index, index + 3} unless continuation_at?(bytes, index + 3)
          index += 4
        else
          return {index, index + 1}
        end
      end
      {0, 1}
    end

    private def continuation_at?(bytes : Bytes, index : Int32) : Bool
      index < bytes.size && continuation?(bytes[index].to_i32)
    end

    private def continuation?(byte : Int32) : Bool
      byte >= 0x80 && byte <= 0xbf
    end
  end
end
