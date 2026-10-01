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
      when 0x40_u8
        if @position + 1 < @bytes.size && @bytes[@position + 1] == 0x40_u8
          scan_class_variable
        else
          scan_instance_variable
        end
      when 0x2e_u8
        if @position + 1 < @bytes.size && @bytes[@position + 1] == 0x2e_u8
          scan_unsupported(LexUnsupportedKind::Syntax)
        elsif @position + 1 < @bytes.size && decimal_digit?(@bytes[@position + 1].to_i32)
          # Keep the pre-existing opaque decimal-fraction boundary. This dot is
          # only a member-access token when it cannot continue a number.
          scan_unsupported(LexUnsupportedKind::Syntax)
        else
          add_token(LexTokenKind::Dot, ".", @position, @position + 1)
          @position += 1
        end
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
      when 0x26_u8, 0x7c_u8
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
        if byte == 0x30_u8 && @position + 1 < @bytes.size && @bytes[@position + 1].in?(0x78_u8, 0x58_u8)
          scan_hex_uint8_or_unsupported
        elsif decimal_digit?(byte.to_i32)
          unless scan_decimal_uint64_literal
            scan_integer_or_unsupported
          end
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
      previous_index = @items.size.to_i32 - 1
      previous : LexToken? = nil
      while previous_index >= 0
        if token = @items[previous_index].as?(LexToken)
          previous = token
          break
        end
        previous_index -= 1
      end
      return false unless previous

      if previous.kind.constant?
        return enum_base_colon_context?
      end
      operator_method_name = method_operator_name_token?(previous.kind) && method_definition_name_before?(previous_index)
      return false unless previous.kind.in?(LexTokenKind::Identifier, LexTokenKind::InstanceVariable, LexTokenKind::ClassVariable, LexTokenKind::RightParen) || operator_method_name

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
          return constant_start?(codepoint) || self_receiver_result_type_context?(cursor) || self_method_parameter_type_context?(cursor) || missing_method_type_path_context?(cursor)
        end
      end
      self_receiver_result_type_context?(cursor) || self_method_parameter_type_context?(cursor) || missing_method_type_path_context?(cursor)
    end

    private def self_receiver_result_type_context?(cursor : Int32) : Bool
      return false unless matches_ascii?(cursor, "self") && !identifier_part_or_end_at?(cursor + 4)

      previous_index = previous_header_token_index(@items.size.to_i32 - 1)
      return false unless previous_index
      previous = @items[previous_index.not_nil!].as?(LexToken)
      return false unless previous && method_name_token?(previous.kind)

      receiver_method_definition_name_before?(previous_index.not_nil!)
    end

    private def receiver_method_definition_name_before?(name_index : Int32) : Bool
      return false if name_index < 0 || name_index >= @items.size
      name = @items[name_index].as?(LexToken)
      return false unless name && method_name_token?(name.kind)
      dot_index = previous_header_token_index(name_index - 1)
      return false unless dot_index
      dot = @items[dot_index.not_nil!].as?(LexToken)
      return false unless dot && dot.kind.dot?
      receiver_index = previous_header_token_index(dot_index.not_nil! - 1)
      return false unless receiver_index
      receiver = @items[receiver_index.not_nil!].as?(LexToken)
      return false unless receiver && receiver.kind.keyword? && receiver.value == "self"
      definition_index = previous_header_token_index(receiver_index.not_nil! - 1)
      return false unless definition_index
      definition = @items[definition_index.not_nil!].as?(LexToken)
      return false unless definition

      definition.kind.keyword? && definition.value == "def"
    end

    private def self_method_parameter_type_context?(cursor : Int32) : Bool
      return false unless matches_ascii?(cursor, "self") && !identifier_part_or_end_at?(cursor + 4)

      parameter_index = previous_header_token_index(@items.size.to_i32 - 1)
      return false unless parameter_index
      parameter = @items[parameter_index.not_nil!].as?(LexToken)
      return false unless parameter && parameter.kind.in?(LexTokenKind::Identifier, LexTokenKind::InstanceVariable)

      !method_name_index_before_parameter_open(parameter_index.not_nil!).nil?
    end

    private def missing_method_type_path_context?(following_byte : Int32) : Bool
      return false unless missing_type_boundary?(following_byte)

      previous_index = previous_header_token_index(@items.size.to_i32 - 1)
      return false unless previous_index
      index = previous_index.not_nil!
      previous = @items[index].as?(LexToken)
      return false unless previous

      if method_name_token?(previous.kind) && method_definition_name_before?(index)
        return true
      end

      if previous.kind.right_paren?
        return !method_name_index_before_signature_paren(index).nil?
      end

      return false unless previous.kind.in?(LexTokenKind::Identifier, LexTokenKind::InstanceVariable)

      !method_name_index_before_parameter_open(index).nil?
    end

    private def method_name_index_before_signature_paren(last_index : Int32) : Int32?
      depth = 0
      index = last_index
      while index >= 0
        item = @items[index]
        if trivia = item.as?(LexTrivia)
          return nil if trivia.kind.newline?
        elsif token = item.as?(LexToken)
          return nil if token.kind.semicolon?
          if token.kind.right_paren?
            depth += 1
          elsif token.kind.left_paren?
            return nil if depth == 0
            depth -= 1
            if depth == 0
              name_index = previous_header_token_index(index - 1)
              return name_index if name_index && method_definition_name_before?(name_index.not_nil!)
              return nil
            end
          end
        end
        index -= 1
      end
      nil
    end

    private def method_name_index_before_parameter_open(last_index : Int32) : Int32?
      depth = 0
      index = last_index
      while index >= 0
        item = @items[index]
        if trivia = item.as?(LexTrivia)
          return nil if trivia.kind.newline?
        elsif token = item.as?(LexToken)
          return nil if token.kind.semicolon?
          if token.kind.right_paren?
            depth += 1
          elsif token.kind.left_paren?
            if depth == 0
              name_index = previous_header_token_index(index - 1)
              return name_index if name_index && method_definition_name_before?(name_index.not_nil!)
              return nil
            end
            depth -= 1
          end
          return nil if depth == 0 && token.kind.keyword? && token.value == "def"
        end
        index -= 1
      end
      nil
    end

    private def method_definition_name_before?(name_index : Int32) : Bool
      return false if name_index < 0 || name_index >= @items.size
      name = @items[name_index].as?(LexToken)
      return false unless name && method_name_token?(name.kind)
      keyword_index = previous_header_token_index(name_index - 1)
      return false unless keyword_index
      keyword = @items[keyword_index.not_nil!].as?(LexToken)
      return false unless keyword
      return true if keyword.kind.keyword? && keyword.value == "def"

      return false unless keyword.kind.dot?
      receiver_index = previous_header_token_index(keyword_index.not_nil! - 1)
      return false unless receiver_index
      receiver = @items[receiver_index.not_nil!].as?(LexToken)
      return false unless receiver && receiver.kind.keyword? && receiver.value == "self"
      definition_index = previous_header_token_index(receiver_index.not_nil! - 1)
      return false unless definition_index
      definition = @items[definition_index.not_nil!].as?(LexToken)
      return false unless definition
      definition.kind.keyword? && definition.value == "def"
    end

    private def method_name_token?(kind : LexTokenKind) : Bool
      kind.identifier? || method_operator_name_token?(kind)
    end

    private def method_operator_name_token?(kind : LexTokenKind) : Bool
      kind.in?(LexTokenKind::EqualEqual, LexTokenKind::NotEqual, LexTokenKind::Less, LexTokenKind::LessEqual,
        LexTokenKind::Greater, LexTokenKind::GreaterEqual)
    end

    private def previous_header_token_index(start_index : Int32) : Int32?
      index = start_index
      while index >= 0
        item = @items[index]
        if token = item.as?(LexToken)
          return nil if token.kind.semicolon?
          return index
        elsif trivia = item.as?(LexTrivia)
          return nil if trivia.kind.newline?
        else
          return nil
        end
        index -= 1
      end
      nil
    end

    private def missing_type_boundary?(cursor : Int32) : Bool
      return true if cursor >= @bytes.size
      return true if @bytes[cursor].in?(0x29_u8, 0x2c_u8, 0x3b_u8)

      {"end", "else", "elsif", "then"}.any? do |keyword|
        matches_ascii?(cursor, keyword) && !identifier_part_or_end_at?(cursor + keyword.bytesize)
      end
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

    private def scan_instance_variable : Nil
      start = @position
      if start + 1 >= @bytes.size || @bytes[start + 1] == 0x40_u8
        scan_unsupported(LexUnsupportedKind::Syntax)
        return
      end
      codepoint, width = codepoint_at(start + 1)
      unless identifier_start?(codepoint) && codepoint != 0x5f
        scan_unsupported(LexUnsupportedKind::Syntax)
        return
      end
      @position += 1 + width
      while @position < @bytes.size
        current, current_width = codepoint_at(@position)
        break unless identifier_part?(current)

        @position += current_width
      end
      add_token(LexTokenKind::InstanceVariable, source_text(start, @position), start, @position)
    end

    private def scan_class_variable : Nil
      start = @position
      cursor = start + 2
      if cursor >= @bytes.size
        add_class_variable_error("bare @@ is not a class-variable identifier", start, start, cursor, cursor)
        return
      end

      codepoint, width = codepoint_at(cursor)
      unless identifier_start?(codepoint)
        if decimal_digit?(codepoint)
          invalid_start = cursor
          cursor += width
          while cursor < @bytes.size
            current, current_width = codepoint_at(cursor)
            break unless identifier_part?(current)

            cursor += current_width
          end
          add_class_variable_error("class-variable identifiers cannot start with a digit", start, invalid_start, invalid_start + 1, cursor)
        else
          add_class_variable_error("bare @@ is not a class-variable identifier", start, start, cursor, cursor)
        end
        return
      end

      cursor += width
      while cursor < @bytes.size
        current, current_width = codepoint_at(cursor)
        break unless identifier_part?(current)

        cursor += current_width
      end
      @position = cursor
      add_token(LexTokenKind::ClassVariable, source_text(start, @position), start, @position)
    end

    private def scan_hex_uint8_or_unsupported : Nil
      start = @position
      cursor = start + 2
      digit_start = cursor
      body_has_separators = false
      while cursor < @bytes.size
        if hexadecimal_digit?(@bytes[cursor].to_i32)
          cursor += 1
        elsif @bytes[cursor] == 0x5f_u8 && cursor + 1 < @bytes.size &&
              hexadecimal_digit?(@bytes[cursor + 1].to_i32)
          body_has_separators = true
          cursor += 1
        else
          break
        end
      end
      if cursor == digit_start
        add_integer_error(LexDiagnosticCode::MalformedInteger, "expected hexadecimal digits", start, start, cursor)
        return
      end

      if cursor + 1 < @bytes.size && @bytes[cursor] == 0x5f_u8 &&
         (ascii_letter?(@bytes[cursor + 1].to_i32) || @bytes[cursor + 1].in?(0x30_u8..0x39_u8))
        suffix_end = cursor + 2
        while suffix_end < @bytes.size && identifier_part?(codepoint_at(suffix_end)[0])
          suffix_end += codepoint_at(suffix_end)[1]
        end
        suffix = source_text(cursor, suffix_end)
        if suffix.in?("_u16", "_u32", "_u64", "_u128", "_i8", "_i16", "_i32", "_i64", "_i128", "_f32", "_f64")
          @position = start
          scan_unsupported(LexUnsupportedKind::Syntax)
          return
        elsif suffix == "_u8" && body_has_separators
          @position = start
          scan_unsupported(LexUnsupportedKind::Syntax)
          return
        elsif suffix.starts_with?("_u8")
          # Crystal consumes the known suffix and leaves any adjacent name for
          # the parser to diagnose as a separate token.
          suffix_end = cursor + 3
          spelling = source_text(start, suffix_end)
          value = hexadecimal_uint8_value(start, cursor)
          unless value
            add_integer_error(LexDiagnosticCode::IntegerOutOfRange, "hexadecimal integer literal is out of range", start, start, suffix_end)
            return
          end
          if value.not_nil! > 255
            add_integer_error(LexDiagnosticCode::IntegerOutOfRange, "#{source_text(start, cursor)} doesn't fit in an UInt8", start, start, suffix_end)
            return
          end
          @position = suffix_end
          add_token(LexTokenKind::IntegerLiteral, spelling, start, suffix_end)
          return
        elsif suffix.starts_with?("_u") && suffix != "_u8" && suffix.byte_slice(2, suffix.bytesize - 2).chars.all?(&.ascii_number?)
          add_integer_error(LexDiagnosticCode::InvalidIntegerSuffix, "invalid unsigned integer suffix", start, cursor, suffix_end)
          return
        elsif suffix != "_u8"
          @position = start
          scan_unsupported(LexUnsupportedKind::Syntax)
          return
        end

        spelling = source_text(start, suffix_end)
        value = hexadecimal_uint8_value(start, cursor)
        unless value
          add_integer_error(LexDiagnosticCode::IntegerOutOfRange, "hexadecimal integer literal is out of range", start, start, suffix_end)
          return
        end
        if value.not_nil! > 255
          add_integer_error(LexDiagnosticCode::IntegerOutOfRange, "#{spelling} doesn't fit in an UInt8", start, start, suffix_end)
          return
        end
        @position = suffix_end
        add_token(LexTokenKind::IntegerLiteral, spelling, start, suffix_end)
      else
        @position = start
        scan_unsupported(LexUnsupportedKind::Syntax)
      end
    end

    private def hexadecimal_uint8_value(start : Int32, digit_end : Int32) : Int32?
      digit_start = start + 2
      while digit_start < digit_end && @bytes[digit_start] == 0x30_u8
        digit_start += 1
      end
      return 0 if digit_start == digit_end
      return nil if digit_end - digit_start > 2

      String.new(@bytes[digit_start...digit_end]).to_i32?(16)
    end

    private def add_integer_error(code : LexDiagnosticCode, message : String, span_start : Int32, offending_start : Int32, finish : Int32) : Nil
      finish = Math.max(finish, span_start + 1)
      @position = finish
      span = SourceSpan.new(@revision, span_start.to_i64, finish.to_i64)
      offending = RawByteRange.new(@revision, offending_start.to_i64, finish.to_i64)
      diagnostic = LexDiagnostic.new(code, message, offending)
      add_item(LexError.new(next_id, span, diagnostic))
      @status = LexStatus::LexicalError if @status.complete?
    end

    private def add_class_variable_error(message : String, span_start : Int32, offending_start : Int32, offending_finish : Int32, finish : Int32) : Nil
      @position = finish
      span = SourceSpan.new(@revision, span_start.to_i64, finish.to_i64)
      offending = RawByteRange.new(@revision, offending_start.to_i64, offending_finish.to_i64)
      diagnostic = LexDiagnostic.new(LexDiagnosticCode::MalformedClassVariable, message, offending)
      add_item(LexError.new(next_id, span, diagnostic))
      @status = LexStatus::LexicalError if @status.complete?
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
      if class_variable_compound_assignment_at?(start)
        spelling, kind = if matches_ascii?(start, "+=")
                           {"+=", LexTokenKind::PlusAssign}
                         elsif matches_ascii?(start, "-=")
                           {"-=", LexTokenKind::MinusAssign}
                         else
                           {"*=", LexTokenKind::StarAssign}
                         end
        @position += spelling.bytesize
        add_token(kind, spelling, start, @position)
        return
      end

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
                       elsif matches_ascii?(start, "||")
                         {"||", LexTokenKind::Or}
                       elsif matches_ascii?(start, "&&")
                         {"&&", LexTokenKind::And}
                       else
                         case @bytes[start]
                         when 0x3d_u8 then {"=", LexTokenKind::Assign}
                         when 0x2b_u8 then {"+", LexTokenKind::Plus}
                         when 0x2d_u8 then {"-", LexTokenKind::Minus}
                         when 0x2a_u8 then {"*", LexTokenKind::Star}
                         when 0x26_u8 then {"&", LexTokenKind::BitwiseAnd}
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

    private def class_variable_compound_assignment_at?(position : Int32) : Bool
      return false unless matches_ascii?(position, "+=") || matches_ascii?(position, "-=") || matches_ascii?(position, "*=")

      @items.reverse_each do |item|
        if trivia = item.as?(LexTrivia)
          return false if trivia.kind.newline?
          next if trivia.kind.horizontal_space? || trivia.kind.comment?
          return false
        end
        token = item.as?(LexToken)
        return token ? token.kind.class_variable? : false
      end
      false
    end

    private def unsupported_operator_at?(position : Int32) : Bool
      matches_ascii?(position, "===") || matches_ascii?(position, "!==") ||
        matches_ascii?(position, "<=>") || matches_ascii?(position, "<<") ||
        matches_ascii?(position, ">>") || matches_ascii?(position, "=>") ||
        matches_ascii?(position, "=~") || matches_ascii?(position, "!~") ||
        matches_ascii?(position, "+=") || matches_ascii?(position, "-=") ||
        matches_ascii?(position, "*=") || matches_ascii?(position, "**") ||
        matches_ascii?(position, "++") || matches_ascii?(position, "--") ||
        matches_ascii?(position, "&&=") ||
        matches_ascii?(position, "|||") || matches_ascii?(position, "&=")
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

    private def scan_decimal_uint64_literal : Bool
      start = @position
      cursor = start
      while cursor < @bytes.size
        if matches_ascii?(cursor, DecimalUInt64Literal::SUFFIX)
          finish = cursor + DecimalUInt64Literal::SUFFIX.bytesize
          return false if identifier_part_or_end_at?(finish)

          spelling = source_text(start, finish)
          result = DecimalUInt64Literal.inspect(spelling)
          case result.status
          when .valid?
            @position = finish
            add_token(LexTokenKind::IntegerLiteral, spelling, start, finish)
          when .malformed?
            add_integer_error(
              LexDiagnosticCode::MalformedDecimalUInt64,
              "malformed decimal UInt64 literal",
              start,
              start,
              finish
            )
          when .out_of_range?
            add_integer_error(
              LexDiagnosticCode::DecimalUInt64OutOfRange,
              "decimal integer is outside the UInt64 range",
              start,
              start,
              finish
            )
          else
            return false
          end
          return true
        end

        byte = @bytes[cursor]
        break unless decimal_digit?(byte.to_i32) || byte == 0x5f_u8

        cursor += 1
      end

      false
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

    private def hexadecimal_digit?(byte : Int32) : Bool
      (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x46) || (byte >= 0x61 && byte <= 0x66)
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
