module AdamasV2
  private enum LexMacroTemplateScanKind
    Text
    End
    Unsupported
    MacroVariable
  end

  private struct LexMacroTemplateScanResult
    getter kind : LexMacroTemplateScanKind
    getter finish_byte : Int32
    getter lexical : LexMacroTemplateLexicalState
    getter name : String?

    def initialize(
      @kind : LexMacroTemplateScanKind,
      @finish_byte : Int32,
      @lexical : LexMacroTemplateLexicalState,
      @name : String? = nil,
    )
    end
  end

  # Finds raw template text boundaries while retaining just enough host lexical
  # state to distinguish nested `end` keywords from the declaration terminator.
  # Embedded expressions still go through LexScanEngine and its normal grammar.
  private module LexMacroTemplateScanner
    OPENERS = {
      "annotation", "begin", "case", "class", "def", "do", "enum", "fun",
      "if", "lib", "macro", "module", "select", "struct", "union", "unless",
      "until", "while",
    }

    def self.scan(
      revision : SourceRevision,
      start_byte : Int32,
      template : LexMacroTemplateState,
    ) : LexMacroTemplateScanResult?
      bytes = revision.bytes
      position = start_byte
      lexical = template.lexical
      limit_byte = template.scan_limit_end_byte || bytes.size

      while position < limit_byte
        if position > start_byte && macro_marker_at?(bytes, position, limit_byte)
          return LexMacroTemplateScanResult.new(LexMacroTemplateScanKind::Text, position, lexical)
        end

        if escaped_macro_marker_at?(bytes, position, limit_byte)
          finish = escaped_marker_finish(bytes, position, limit_byte)
          lexical = observe_escaped_control(bytes, position, finish, lexical)
          position = finish
          next
        end

        if host_interpolation_at?(bytes, position, limit_byte, lexical)
          lexical = lexical.push_host_interpolation
          position += 2
          next
        end

        if lexical.mode.code? && lexical.host_interpolation_active?
          if bytes[position] == 0x7d_u8
            depth = lexical.host_interpolation_brace_depth
            if depth == 0
              lexical = code_byte_state(bytes, position, lexical, limit_byte)
                .pop_host_interpolation
            else
              lexical = code_byte_state(bytes, position, lexical, limit_byte)
                .with_host_interpolation_brace_depth(depth - 1)
            end
            position += 1
            next
          elsif bytes[position] == 0x7b_u8
            depth = lexical.host_interpolation_brace_depth
            lexical = code_byte_state(bytes, position, lexical, limit_byte)
              .with_host_interpolation_brace_depth(depth + 1)
            position += 1
            next
          end
        end

        # The host lexer emits `\%` as a literal percent in template mode.
        # Consume just the escape and percent; following name bytes stay raw
        # text and must not be reinterpreted as a MacroVar.
        if escaped_macro_percent_at?(bytes, position, limit_byte, lexical)
          lexical = lexical.with(line_prefix_is_space: false, beginning_of_line: false)
          position += 2
          next
        end

        if macro_variable_at?(bytes, position, limit_byte, lexical)
          if position > start_byte
            return LexMacroTemplateScanResult.new(LexMacroTemplateScanKind::Text, position, lexical)
          end
          name_finish = macro_variable_finish(bytes, position, limit_byte)
          name = String.new(bytes[(position + 1)...name_finish])
          if suffix = macro_identifier_scalar_at(bytes, name_finish, limit_byte)
            if suffix[0].in?(0x80..0x9f)
              return LexMacroTemplateScanResult.new(
                LexMacroTemplateScanKind::Unsupported,
                name_finish + suffix[1],
                lexical
              )
            end
          end
          finish = if name_finish < limit_byte && bytes[name_finish] == 0x7b_u8
                     name_finish + 1
                   else
                     name_finish
                   end
          variable_lexical = lexical.with(line_prefix_is_space: false,
            whitespace: false, beginning_of_line: false)
          return LexMacroTemplateScanResult.new(LexMacroTemplateScanKind::MacroVariable, finish, variable_lexical, name)
        end

        if lexical.mode.code?
          if heredoc = heredoc_start(bytes, position, limit_byte)
            if lexical.pending_heredoc_terminator
              if position > start_byte
                return LexMacroTemplateScanResult.new(LexMacroTemplateScanKind::Text, position, lexical)
              end
              return LexMacroTemplateScanResult.new(LexMacroTemplateScanKind::Unsupported,
                heredoc[2], lexical.with(line_prefix_is_space: false, whitespace: false,
                beginning_of_line: false))
            end
          end
        end

        if bare_end_at?(bytes, position, lexical, limit_byte)
          if lexical.host_interpolation_active?
            if lexical.nest_depth > 0
              lexical = lexical.with(nest_depth: lexical.nest_depth - 1,
                line_prefix_is_space: false, whitespace: false, beginning_of_line: false)
            else
              if position > start_byte
                return LexMacroTemplateScanResult.new(LexMacroTemplateScanKind::Text,
                  position, lexical)
              end
              return LexMacroTemplateScanResult.new(LexMacroTemplateScanKind::Unsupported,
                position + 3, lexical.with(line_prefix_is_space: false, whitespace: false,
                beginning_of_line: false))
            end
            position += 3
            next
          elsif lexical.nest_depth > 0
            lexical = lexical.with(nest_depth: lexical.nest_depth - 1, line_prefix_is_space: false)
            position += 3
            next
          end

          can_close = template.controls_empty?
          if can_close
            if position > start_byte
              return LexMacroTemplateScanResult.new(LexMacroTemplateScanKind::Text, position, lexical)
            end
            return LexMacroTemplateScanResult.new(LexMacroTemplateScanKind::End, position + 3, lexical)
          end
        end

        lexical, word_finish = observe_byte(bytes, position, lexical, limit_byte)
        if word_finish > position
          position = word_finish
        else
          position += 1
        end
      end

      if lexical.host_interpolation_active?
        LexMacroTemplateScanResult.new(LexMacroTemplateScanKind::Unsupported,
          limit_byte, lexical)
      elsif position > start_byte
        LexMacroTemplateScanResult.new(LexMacroTemplateScanKind::Text, position, lexical)
      else
        nil
      end
    end

    private def self.macro_marker_at?(bytes : Bytes, position : Int32, limit_byte : Int32) : Bool
      position + 2 <= limit_byte && (matches_at?(bytes, position, "{{", limit_byte) || matches_at?(bytes, position, "{%", limit_byte))
    end

    private def self.escaped_macro_marker_at?(bytes : Bytes, position : Int32, limit_byte : Int32) : Bool
      position + 3 <= limit_byte && bytes[position] == 0x5c_u8 &&
        (matches_at?(bytes, position + 1, "{{", limit_byte) || matches_at?(bytes, position + 1, "{%", limit_byte))
    end

    private def self.escaped_macro_percent_at?(
      bytes : Bytes,
      position : Int32,
      limit_byte : Int32,
      lexical : LexMacroTemplateLexicalState,
    ) : Bool
      lexical.mode.code? && position + 1 < limit_byte &&
        bytes[position] == 0x5c_u8 && bytes[position + 1] == 0x25_u8
    end

    private def self.host_interpolation_at?(
      bytes : Bytes,
      position : Int32,
      limit_byte : Int32,
      lexical : LexMacroTemplateLexicalState,
    ) : Bool
      return false if position + 2 > limit_byte ||
                      bytes[position] != 0x23_u8 || bytes[position + 1] != 0x7b_u8
      lexical.mode.double_quoted? || lexical.mode.single_quoted? ||
        lexical.mode.percent_literal? || lexical.mode.heredoc?
    end

    private def self.macro_variable_at?(
      bytes : Bytes,
      position : Int32,
      limit_byte : Int32,
      lexical : LexMacroTemplateLexicalState,
    ) : Bool
      lexical.mode.code? && position + 1 < limit_byte && bytes[position] == 0x25_u8 &&
        macro_identifier_start_at?(bytes, position + 1, limit_byte) && !percent_literal_start?(bytes, position, limit_byte)
    end

    private def self.macro_variable_finish(bytes : Bytes, position : Int32, limit_byte : Int32) : Int32
      cursor = position + 1
      scalar = macro_identifier_scalar_at(bytes, cursor, limit_byte) || return cursor
      cursor += scalar[1]
      while cursor < limit_byte
        scalar = macro_identifier_scalar_at(bytes, cursor, limit_byte) || break
        break unless macro_identifier_part?(scalar[0])
        cursor += scalar[1]
      end
      cursor
    end

    private def self.macro_identifier_start_at?(bytes : Bytes, position : Int32, limit_byte : Int32) : Bool
      scalar = macro_identifier_scalar_at(bytes, position, limit_byte)
      scalar ? macro_identifier_start?(scalar[0]) : false
    end

    private def self.macro_identifier_start?(codepoint : Int32) : Bool
      codepoint == 0x5f || codepoint.in?(0x41..0x5a) || codepoint.in?(0x61..0x7a) || codepoint > 0x9f
    end

    private def self.macro_identifier_part?(codepoint : Int32) : Bool
      macro_identifier_start?(codepoint) || codepoint.in?(0x30..0x39)
    end

    # Macro-variable identifiers follow Crystal's codepoint predicate rather
    # than the raw-template byte scanner's broader keyword suffix predicate.
    private def self.macro_identifier_scalar_at(bytes : Bytes, position : Int32, limit_byte : Int32) : Tuple(Int32, Int32)?
      return nil if position < 0 || position >= limit_byte
      first = bytes[position]
      if first < 0x80_u8
        {first.to_i, 1}
      elsif first.in?(0xc2_u8..0xdf_u8) && position + 2 <= limit_byte
        codepoint = ((first & 0x1f_u8).to_i << 6) | (bytes[position + 1] & 0x3f_u8).to_i
        {codepoint, 2}
      elsif first.in?(0xe0_u8..0xef_u8) && position + 3 <= limit_byte
        codepoint = ((first & 0x0f_u8).to_i << 12) |
                    ((bytes[position + 1] & 0x3f_u8).to_i << 6) |
                    (bytes[position + 2] & 0x3f_u8).to_i
        {codepoint, 3}
      elsif first.in?(0xf0_u8..0xf4_u8) && position + 4 <= limit_byte
        codepoint = ((first & 0x07_u8).to_i << 18) |
                    ((bytes[position + 1] & 0x3f_u8).to_i << 12) |
                    ((bytes[position + 2] & 0x3f_u8).to_i << 6) |
                    (bytes[position + 3] & 0x3f_u8).to_i
        {codepoint, 4}
      else
        nil
      end
    end

    private def self.escaped_marker_finish(bytes : Bytes, position : Int32, limit_byte : Int32) : Int32
      marker_start = position + 1
      if matches_at?(bytes, marker_start, "{{")
        marker_start + 2
      else
        cursor = marker_start + 2
        while cursor < limit_byte
          if matches_at?(bytes, cursor, "%}", limit_byte)
            return cursor + 2
          elsif matches_at?(bytes, cursor, "\\%}", limit_byte)
            return cursor + 3
          end
          cursor += 1
        end
        limit_byte
      end
    end

    private def self.observe_escaped_control(
      bytes : Bytes,
      start_byte : Int32,
      finish_byte : Int32,
      lexical : LexMacroTemplateLexicalState,
    ) : LexMacroTemplateLexicalState
      return lexical unless matches_at?(bytes, start_byte + 1, "{%")

      cursor = start_byte + 3
      while cursor < finish_byte && horizontal_space?(bytes[cursor])
        cursor += 1
      end
      word_start = cursor
      while cursor < finish_byte && identifier_byte?(bytes[cursor])
        cursor += 1
      end
      return lexical if word_start == cursor

      word = String.new(bytes[word_start...cursor])
      case word
      when "end"
        lexical.with(nest_depth: {0, lexical.nest_depth - 1}.max,
          line_prefix_is_space: false, beginning_of_line: false)
      when "if", "for", "unless"
        lexical.with(nest_depth: lexical.nest_depth + 1,
          line_prefix_is_space: false, beginning_of_line: false)
      else
        lexical.with(line_prefix_is_space: false, beginning_of_line: false)
      end
    end

    private def self.bare_end_at?(bytes : Bytes, position : Int32, lexical : LexMacroTemplateLexicalState, limit_byte : Int32) : Bool
      return false unless position + 3 <= limit_byte && lexical.mode.code? &&
                          lexical.whitespace && matches_at?(bytes, position, "end", limit_byte)
      after = position + 3
      right_ok = after >= bytes.size || (!identifier_byte?(bytes[after]) && bytes[after] != 0x3a_u8)
      right_ok
    end

    private def self.observe_byte(
      bytes : Bytes,
      position : Int32,
      lexical : LexMacroTemplateLexicalState,
      limit_byte : Int32,
    ) : Tuple(LexMacroTemplateLexicalState, Int32)
      byte = bytes[position]

      case lexical.mode
      when .double_quoted?, .single_quoted?
        quote = lexical.mode.double_quoted? ? 0x22_u8 : 0x27_u8
        if lexical.escaped
          {lexical.with(escaped: false, line_prefix_is_space: false), position + 1}
        elsif byte == 0x5c_u8
          {lexical.with(escaped: true, line_prefix_is_space: false), position + 1}
        elsif byte == quote
          {lexical.with(mode: LexMacroTemplateLexicalMode::Code, line_prefix_is_space: false,
            whitespace: false, beginning_of_line: false), position + 1}
        else
          {string_line_state(lexical, byte), position + 1}
        end
      when .comment?
        if byte == 0x0a_u8
          pending = lexical.pending_heredoc_terminator
          if pending
            {lexical.with(mode: LexMacroTemplateLexicalMode::Heredoc,
              heredoc_terminator: pending,
              heredoc_allow_indent: lexical.pending_heredoc_allow_indent,
              pending_heredoc_terminator: nil,
              pending_heredoc_allow_indent: false,
              line_prefix_is_space: true), position + 1}
          else
            {lexical.with(mode: LexMacroTemplateLexicalMode::Code, line_prefix_is_space: true,
              whitespace: true, beginning_of_line: true), position + 1}
          end
        else
          {lexical.with(line_prefix_is_space: false), position + 1}
        end
      when .percent_literal?
        if lexical.percent_allow_escapes && lexical.escaped
          {lexical.with(escaped: false, line_prefix_is_space: false), position + 1}
        elsif lexical.percent_allow_escapes && byte == 0x5c_u8
          {lexical.with(escaped: true, line_prefix_is_space: false), position + 1}
        elsif lexical.delimiter == lexical.closing_delimiter && byte == lexical.closing_delimiter
          {lexical.with(mode: LexMacroTemplateLexicalMode::Code,
            delimiter: nil, closing_delimiter: nil, delimiter_depth: 0,
            percent_allow_escapes: false, escaped: false,
            line_prefix_is_space: false, whitespace: false, beginning_of_line: false), position + 1}
        elsif byte == lexical.delimiter
          {lexical.with(delimiter_depth: lexical.delimiter_depth + 1, line_prefix_is_space: false), position + 1}
        elsif byte == lexical.closing_delimiter
          depth = lexical.delimiter_depth - 1
          if depth <= 0
            {lexical.with(mode: LexMacroTemplateLexicalMode::Code,
              delimiter: nil, closing_delimiter: nil, delimiter_depth: 0,
              percent_allow_escapes: false, escaped: false,
              line_prefix_is_space: false, whitespace: false, beginning_of_line: false), position + 1}
          else
            {lexical.with(delimiter_depth: depth, line_prefix_is_space: false), position + 1}
          end
        else
          {string_line_state(lexical, byte), position + 1}
        end
      when .heredoc?
        if lexical.line_prefix_is_space && heredoc_terminator_at?(bytes, position, lexical, limit_byte)
          finish = line_end(bytes, position, limit_byte)
          ended_line = finish > position && bytes[finish - 1].in?(0x0a_u8, 0x0d_u8)
          {lexical.with(mode: LexMacroTemplateLexicalMode::Code,
            heredoc_terminator: nil, heredoc_allow_indent: false,
            line_prefix_is_space: ended_line, whitespace: ended_line,
            beginning_of_line: ended_line), finish}
        else
          {string_line_state(lexical, byte), position + 1}
        end
      else
        if byte == 0x23_u8
          {lexical.with(mode: LexMacroTemplateLexicalMode::Comment, line_prefix_is_space: false,
            beginning_of_line: false), position + 1}
        elsif byte == 0x22_u8
          {lexical.with(mode: LexMacroTemplateLexicalMode::DoubleQuoted, escaped: false,
            line_prefix_is_space: false, whitespace: false, beginning_of_line: false), position + 1}
        elsif byte == 0x27_u8
          {lexical.with(mode: LexMacroTemplateLexicalMode::SingleQuoted, escaped: false,
            line_prefix_is_space: false, whitespace: false, beginning_of_line: false), position + 1}
        elsif percent_literal_start?(bytes, position, limit_byte)
          opening = percent_opening_byte(bytes, position, limit_byte)
          closing = paired_delimiter(opening)
          {lexical.with(mode: LexMacroTemplateLexicalMode::PercentLiteral,
            delimiter: opening, closing_delimiter: closing, delimiter_depth: 1,
            percent_allow_escapes: percent_literal_allows_escapes?(bytes, position, limit_byte),
            escaped: false,
            line_prefix_is_space: false, whitespace: false, beginning_of_line: false),
           position + percent_prefix_length(bytes, position, limit_byte)}
        elsif heredoc = heredoc_start(bytes, position, limit_byte)
          terminator, allow_indent, finish = heredoc
          {lexical.with(pending_heredoc_terminator: terminator,
            pending_heredoc_allow_indent: allow_indent, line_prefix_is_space: false,
            whitespace: false, beginning_of_line: false), finish}
        elsif identifier_start_byte?(byte)
          finish = position + 1
          while finish < limit_byte && identifier_byte?(bytes[finish])
            finish += 1
          end
          word = String.new(bytes[position...finish])
          updated = if structural_opener?(bytes, position, word, lexical)
                      lexical.with(nest_depth: lexical.nest_depth + 1,
                        line_prefix_is_space: false, beginning_of_line: false)
                    else
                      lexical.with(line_prefix_is_space: false, whitespace: false,
                        beginning_of_line: false)
                    end
          {updated, finish}
        else
          {code_byte_state(bytes, position, lexical, limit_byte), position + 1}
        end
      end
    end

    private def self.line_state(lexical : LexMacroTemplateLexicalState, byte : UInt8) : LexMacroTemplateLexicalState
      if byte == 0x0a_u8
        pending = lexical.pending_heredoc_terminator
        if pending
          lexical.with(mode: LexMacroTemplateLexicalMode::Heredoc,
            heredoc_terminator: pending,
            heredoc_allow_indent: lexical.pending_heredoc_allow_indent,
            pending_heredoc_terminator: nil,
            pending_heredoc_allow_indent: false,
            line_prefix_is_space: true, whitespace: true, beginning_of_line: true)
        else
          lexical.with(line_prefix_is_space: true, whitespace: true, beginning_of_line: true)
        end
      elsif horizontal_space?(byte)
        lexical.with(whitespace: true)
      else
        lexical.with(line_prefix_is_space: false, whitespace: false, beginning_of_line: false)
      end
    end

    private def self.string_line_state(lexical : LexMacroTemplateLexicalState, byte : UInt8) : LexMacroTemplateLexicalState
      if byte == 0x0a_u8
        line_state(lexical, byte)
      else
        lexical.with(line_prefix_is_space: false, whitespace: false, beginning_of_line: false)
      end
    end

    private def self.code_byte_state(
      bytes : Bytes,
      position : Int32,
      lexical : LexMacroTemplateLexicalState,
      limit_byte : Int32,
    ) : LexMacroTemplateLexicalState
      byte = bytes[position]
      return line_state(lexical, byte) if byte == 0x0a_u8
      return lexical.with(whitespace: true) if byte == 0x0d_u8
      if byte == 0x3d_u8 && position + 1 < limit_byte && ascii_whitespace?(bytes[position + 1])
        return lexical.with(line_prefix_is_space: false, whitespace: false,
          beginning_of_line: true)
      end

      if byte.in?(0x3b_u8, 0x28_u8, 0x5b_u8, 0x7b_u8)
        lexical.with(whitespace: true, line_prefix_is_space: false, beginning_of_line: false)
      elsif horizontal_space?(byte)
        lexical.with(whitespace: true)
      else
        lexical.with(whitespace: false, line_prefix_is_space: false,
          beginning_of_line: false)
      end
    end

    private def self.ascii_whitespace?(byte : UInt8) : Bool
      horizontal_space?(byte) || byte.in?(0x0a_u8, 0x0d_u8)
    end

    private def self.structural_opener?(
      bytes : Bytes,
      position : Int32,
      word : String,
      lexical : LexMacroTemplateLexicalState,
    ) : Bool
      return false unless lexical.whitespace && OPENERS.includes?(word)
      return false if word == "def" && follows_abstract?(bytes, position)
      return true unless word.in?("if", "unless", "until", "while")
      lexical.beginning_of_line
    end

    private def self.follows_abstract?(bytes : Bytes, position : Int32) : Bool
      cursor = position - 1
      while cursor >= 0 && ascii_whitespace?(bytes[cursor])
        cursor -= 1
      end
      finish = cursor + 1
      while cursor >= 0 && identifier_byte?(bytes[cursor])
        cursor -= 1
      end
      return false if finish == cursor + 1
      finish - (cursor + 1) == 8 && String.new(bytes[(cursor + 1)...finish]) == "abstract"
    end

    private def self.percent_literal_start?(bytes : Bytes, position : Int32, limit_byte : Int32) : Bool
      return false unless bytes[position] == 0x25_u8 && position + 1 < limit_byte
      cursor = position + 1
      if bytes[cursor].in?('q'.ord.to_u8, 'Q'.ord.to_u8, 'w'.ord.to_u8, 'W'.ord.to_u8,
           'i'.ord.to_u8, 'r'.ord.to_u8, 'x'.ord.to_u8)
        cursor += 1
      end
      cursor < limit_byte && delimiter_byte?(bytes[cursor])
    end

    private def self.percent_prefix_length(bytes : Bytes, position : Int32, limit_byte : Int32) : Int32
      if position + 2 < limit_byte && bytes[position + 1].in?('q'.ord.to_u8, 'Q'.ord.to_u8,
           'w'.ord.to_u8, 'W'.ord.to_u8, 'i'.ord.to_u8, 'r'.ord.to_u8, 'x'.ord.to_u8)
        3
      else
        2
      end
    end

    private def self.percent_literal_allows_escapes?(bytes : Bytes, position : Int32, limit_byte : Int32) : Bool
      return true if position + 1 >= limit_byte
      type = bytes[position + 1]
      !type.in?('q'.ord.to_u8, 'w'.ord.to_u8, 'i'.ord.to_u8)
    end

    private def self.percent_opening_byte(bytes : Bytes, position : Int32, limit_byte : Int32) : UInt8
      bytes[position + percent_prefix_length(bytes, position, limit_byte) - 1]
    end

    private def self.paired_delimiter(opening : UInt8) : UInt8
      case opening
      when 0x28_u8 then 0x29_u8
      when 0x5b_u8 then 0x5d_u8
      when 0x7b_u8 then 0x7d_u8
      when 0x3c_u8 then 0x3e_u8
      else              opening
      end
    end

    private def self.delimiter_byte?(byte : UInt8) : Bool
      byte.in?(0x28_u8, 0x5b_u8, 0x7b_u8, 0x3c_u8, 0x7c_u8)
    end

    private def self.heredoc_start(bytes : Bytes, position : Int32, limit_byte : Int32) : Tuple(String, Bool, Int32)?
      return nil unless position + 3 < limit_byte &&
                        bytes[position] == 0x3c_u8 && bytes[position + 1] == 0x3c_u8 && bytes[position + 2] == 0x2d_u8

      cursor = position + 3
      quoted = cursor < limit_byte && bytes[cursor] == 0x27_u8
      cursor += 1 if quoted
      start = cursor
      return nil unless cursor < limit_byte && heredoc_identifier_part_byte?(bytes[cursor])

      if quoted
        while cursor < limit_byte && !bytes[cursor].in?(0x0a_u8, 0x0d_u8, 0x27_u8)
          cursor += 1
        end
        return nil if cursor >= limit_byte || bytes[cursor] != 0x27_u8
        terminator = String.new(bytes[start...cursor])
        {terminator, true, cursor + 1}
      else
        while cursor < limit_byte && heredoc_identifier_part_byte?(bytes[cursor])
          cursor += 1
        end
        terminator = String.new(bytes[start...cursor])
        {terminator, true, cursor}
      end
    end

    private def self.heredoc_identifier_part_byte?(byte : UInt8) : Bool
      identifier_start_byte?(byte) || byte.in?(0x30_u8..0x39_u8)
    end

    private def self.heredoc_terminator_at?(
      bytes : Bytes,
      position : Int32,
      lexical : LexMacroTemplateLexicalState,
      limit_byte : Int32,
    ) : Bool
      terminator = lexical.heredoc_terminator
      return false unless terminator
      cursor = position
      if lexical.heredoc_allow_indent
        while cursor < limit_byte && horizontal_space?(bytes[cursor])
          cursor += 1
        end
      end
      spelling = terminator.to_slice
      return false if cursor + spelling.size > limit_byte
      spelling.each_with_index do |byte, offset|
        return false unless bytes[cursor + offset] == byte
      end
      finish = cursor + spelling.size
      finish >= limit_byte || bytes[finish].in?(0x0a_u8, 0x0d_u8)
    end

    private def self.line_end(bytes : Bytes, position : Int32, limit_byte : Int32) : Int32
      cursor = position
      while cursor < limit_byte && !bytes[cursor].in?(0x0a_u8, 0x0d_u8)
        cursor += 1
      end
      if cursor < limit_byte && bytes[cursor] == 0x0d_u8
        cursor += 1
        cursor += 1 if cursor < limit_byte && bytes[cursor] == 0x0a_u8
      elsif cursor < limit_byte && bytes[cursor] == 0x0a_u8
        cursor += 1
      end
      cursor
    end

    private def self.identifier_start_byte?(byte : UInt8) : Bool
      byte == 0x5f_u8 || byte.in?(0x41_u8..0x5a_u8) || byte.in?(0x61_u8..0x7a_u8) || byte >= 0x80_u8
    end

    private def self.identifier_byte?(byte : UInt8) : Bool
      identifier_start_byte?(byte) || byte.in?(0x30_u8..0x39_u8) || byte == 0x3f_u8 || byte == 0x21_u8
    end

    private def self.horizontal_space?(byte : UInt8) : Bool
      byte.in?(0x20_u8, 0x09_u8)
    end

    private def self.matches_at?(bytes : Bytes, position : Int32, spelling : String, limit_byte : Int32 = bytes.size) : Bool
      return false if position < 0 || position + spelling.bytesize > limit_byte
      spelling.to_slice.each_with_index do |byte, offset|
        return false unless bytes[position + offset] == byte
      end
      true
    end
  end
end
