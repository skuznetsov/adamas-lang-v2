module AdamasV2
  private class LexScanEngine
    @revision : SourceRevision
    @bytes : Bytes
    @position : Int32
    @status : LexStatus
    @history : LexScanHistory?
    @emitted : LexScanCandidate?
    @context : LexScanContext
    @legacy_policy : LexerLegacyPolicy
    @string_frames : LexStringFrameStack
    @macro_frames : LexMacroFrameStack
    @macro_template_state : LexMacroTemplateState?
    @terminal_string_error : Bool

    def initialize(@revision : SourceRevision, @use : LexScanUse = LexScanUse::LegacyProjection)
      raise ArgumentError.new("invalid UTF-8 revisions cannot enter the source-span scanner") unless @revision.valid_utf8?
      @bytes = @revision.bytes
      @position = 0
      @status = LexStatus::Complete
      @history = nil
      @emitted = nil
      @context = LexScanContext.new(LexScanDecision::Legacy)
      @legacy_policy = LexerLegacyPolicy.new(@bytes)
      @string_frames = LexStringFrameStack.new
      @macro_frames = LexMacroFrameStack.new
      @macro_template_state = nil
      @terminal_string_error = false
    end

    def scan_step(checkpoint : LexScanCheckpoint, context : LexScanContext) : LexScanStep
      raise ArgumentError.new("cannot scan at end of revision") if checkpoint.position > @bytes.size
      raise ArgumentError.new("cannot scan at end of revision without an open string") if checkpoint.position == @bytes.size && checkpoint.string_frames.empty?
      @position = checkpoint.position
      @status = checkpoint.status
      @history = checkpoint.history
      @emitted = nil
      @context = context
      @string_frames = checkpoint.string_frames
      @macro_frames = checkpoint.macro_frames
      @macro_template_state = checkpoint.macro_template_state
      @terminal_string_error = false
      scan_next
      if template = checkpoint.macro_template_state
        if limit = template.scan_limit_end_byte
          replace_bounded_overrun(checkpoint, limit) if @position > limit
        end
      end
      candidate = @emitted || raise ArgumentError.new("scan step did not emit a candidate")
      observe_emitted_code_brace(candidate)
      observe_emitted_macro_delimiter(candidate)
      LexScanStep.new(candidate, checkpoint.advance(@position, @status, @history, @string_frames,
        @terminal_string_error, @macro_frames, @macro_template_state))
    end

    def scan_step(checkpoint : LexScanCheckpoint, decision : LexScanDecision) : LexScanStep
      scan_step(checkpoint, LexScanContext.new(decision))
    end

    private def scan_next : Nil
      if @position >= @bytes.size
        add_unterminated_open_string_error
        return
      end

      if template = @macro_template_state
        if @macro_frames.empty?
          scan_macro_template_text(template)
          return
        end
      end

      if frame = @string_frames.top?
        if frame.mode.string_text?
          scan_string_text
          return
        elsif frame.mode.regex_text?
          scan_regex_text
          return
        end
      end

      byte = @bytes[@position]
      if scan_macro_wrapper_marker
        return
      end

      if byte == 0x7d_u8 && (frame = @string_frames.top?) && frame.mode.interpolation_code?
        transition = LexStringInterpolationKernel.observe_code_item(
          @string_frames,
          LexStringFrameItem.new(LexStringFrameItemKind::CloseBrace, @position)
        )
        if transition.interpolation_close?
          start = @position
          @position += 1
          @string_frames = transition.stack.pop
          append_candidate(LexScanCandidate.interpolation_close(start, @position))
          return
        end
      end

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
      when 0x5c_u8
        if @use.parser_demand? && @position + 1 < @bytes.size && @bytes[@position + 1] == 0x0a_u8
          start = @position
          @position += 2
          add_trivia(TriviaKind::LineContinuation, start, @position)
        elsif @use.parser_demand? && @position + 2 < @bytes.size && @bytes[@position + 1] == 0x0d_u8 &&
              @bytes[@position + 2] == 0x0a_u8
          start = @position
          @position += 3
          add_trivia(TriviaKind::LineContinuation, start, @position)
        else
          scan_unsupported(LexUnsupportedKind::Syntax)
        end
      when 0x23_u8
        if matches_ascii?(@position, "#<loc:")
          scan_unsupported(LexUnsupportedKind::Context)
        else
          scan_comment
        end
      when 0x22_u8
        scan_string_literal
      when 0x60_u8
        if @use.parser_demand? && !@context.base_decision.method_definition_name?
          scan_command_literal
        else
          scan_unsupported(LexUnsupportedKind::Context)
        end
      when 0x27_u8
        scan_character_literal
      when 0x40_u8
        if @position + 1 < @bytes.size && @bytes[@position + 1] == 0x40_u8
          scan_class_variable
        elsif @use.parser_demand? && @position + 1 < @bytes.size && @bytes[@position + 1] == 0x5b_u8
          start = @position
          @position += 2
          add_token(LexTokenKind::AnnotationOpen, "@[", start, @position)
        else
          scan_instance_variable
        end
      when 0x24_u8
        scan_special_variable
      when 0x2e_u8
        if matches_ascii?(@position, "...")
          add_token(LexTokenKind::ExclusiveRangeDelimiter, "...", @position, @position + 3)
          @position += 3
        elsif matches_ascii?(@position, "..")
          add_token(LexTokenKind::InclusiveRangeDelimiter, "..", @position, @position + 2)
          @position += 2
        elsif @position + 1 < @bytes.size && decimal_digit?(@bytes[@position + 1].to_i32)
          # Keep the pre-existing opaque decimal-fraction boundary. This dot is
          # only a member-access token when it cannot continue a number.
          scan_unsupported(LexUnsupportedKind::Syntax)
        else
          add_token(LexTokenKind::Dot, ".", @position, @position + 1)
          @position += 1
        end
      when 0x2f_u8
        if @use.parser_demand? && @context.regex_operand_enabled?
          scan_regex_open
        elsif spelling = CompoundAssignmentGrammar.spelling_at(@bytes, @position)
          kind = CompoundAssignmentGrammar.token_kind(spelling)
          add_token(kind, spelling, @position, @position + spelling.bytesize)
          @position += spelling.bytesize
        elsif @use.parser_demand? && @context.multiplicative_tokens_enabled? && slash_pair_ahead?
          if floor_division_token_ahead?
            add_token(LexTokenKind::FloorDivision, "//", @position, @position + 2)
            @position += 2
          else
            # A triple-slash prefix is never split into a `/` or `//` operator.
            scan_unsupported(LexUnsupportedKind::Context)
          end
        elsif @use.parser_demand? && @context.multiplicative_tokens_enabled?
          add_token(LexTokenKind::Division, "/", @position, @position + 1)
          @position += 1
        elsif @context.floor_division_tokens_enabled? && floor_division_token_ahead?
          add_token(LexTokenKind::FloorDivision, "//", @position, @position + 2)
          @position += 2
        else
          scan_unsupported(LexUnsupportedKind::Context)
        end
      when 0x25_u8
        if @use.parser_demand? && percent_regex_delimiter_at?(@position)
          scan_regex_open
        elsif @use.parser_demand? && @context.multiplicative_tokens_enabled?
          if spelling = CompoundAssignmentGrammar.spelling_at(@bytes, @position)
            kind = CompoundAssignmentGrammar.token_kind(spelling)
            add_token(kind, spelling, @position, @position + spelling.bytesize)
            @position += spelling.bytesize
          elsif PercentLiteralSourceShape.candidate?(@bytes, @position)
            scan_unsupported(LexUnsupportedKind::Context)
          else
            add_token(LexTokenKind::Modulo, "%", @position, @position + 1)
            @position += 1
          end
        else
          # Preserve the established general operator scanner outside the
          # scoped ordinary-expression grammar.
          scan_operator_run
        end
      when 0x3a_u8
        if @position + 1 < @bytes.size && @bytes[@position + 1] == 0x3a_u8
          add_token(LexTokenKind::DoubleColon, "::", @position, @position + 2)
          @position += 2
        elsif @context.symbol_literals_enabled? && @position + 1 < @bytes.size &&
              SymbolLiteralSourceShape.ascii_start_byte?(@bytes[@position + 1])
          scan_symbol_literal
        elsif colon_token_context?
          add_token(LexTokenKind::Colon, ":", @position, @position + 1)
          @position += 1
        else
          scan_unsupported(LexUnsupportedKind::Context)
        end
      when 0x2c_u8
        add_token(LexTokenKind::Comma, ",", @position, @position + 1)
        @position += 1
      when 0x3f_u8
        if question_token_context?
          add_token(LexTokenKind::Question, "?", @position, @position + 1)
          @position += 1
        else
          scan_unsupported(LexUnsupportedKind::Syntax)
        end
      when 0x5b_u8
        if legacy_projection_interpolation_punctuation? || @context.type_syntax? ||
           @context.base_decision.index_read? || @context.base_decision.empty_typed_hash? ||
           @context.base_decision.empty_typed_array? || @context.base_decision.nonempty_array? ||
           @context.base_decision.delimited_list_index? || @context.base_decision.method_definition_name?
          add_token(LexTokenKind::LeftBracket, "[", @position, @position + 1)
          @position += 1
        else
          scan_unsupported(LexUnsupportedKind::Syntax)
        end
      when 0x5d_u8
        if legacy_projection_interpolation_punctuation? ||
           @context.base_decision.index_read? || @context.base_decision.empty_typed_hash? ||
           @context.base_decision.empty_typed_array? || @context.base_decision.nonempty_array? ||
           @context.type_syntax? || @context.base_decision.delimited_list_index? ||
           @context.base_decision.method_definition_name?
          add_token(LexTokenKind::RightBracket, "]", @position, @position + 1)
          @position += 1
        else
          scan_unsupported(LexUnsupportedKind::Syntax)
        end
      when 0x7b_u8
        if legacy_projection_interpolation_punctuation? || @context.type_syntax? ||
           @context.base_decision.empty_typed_hash? || @context.brace_call_block_tokens_enabled?
          add_token(LexTokenKind::LeftBrace, "{", @position, @position + 1)
          @position += 1
        else
          scan_unsupported(LexUnsupportedKind::Syntax)
        end
      when 0x7d_u8
        if legacy_projection_interpolation_punctuation? || @context.type_syntax? ||
           @context.base_decision.empty_typed_hash? || @context.brace_call_block_tokens_enabled?
          add_token(LexTokenKind::RightBrace, "}", @position, @position + 1)
          @position += 1
        else
          scan_unsupported(LexUnsupportedKind::Syntax)
        end
      when 0x2b_u8, 0x2d_u8
        if @position + 1 < @bytes.size && decimal_digit?(@bytes[@position + 1].to_i32)
          unless scan_decimal_float_literal || scan_typed_integer_literal
            unless scan_base_aware_integer(signed: true)
              unless scan_decimal_int64_literal(signed: true)
                unless scan_decimal_bare_int64_literal(signed: true)
                  scan_integer_or_unsupported(signed: true)
                end
              end
            end
          end
        else
          scan_operator_run
        end
      when 0x3d_u8, 0x2a_u8, 0x3c_u8, 0x3e_u8, 0x21_u8
        scan_operator_run
      when 0x26_u8, 0x5e_u8, 0x7c_u8, 0x7e_u8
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
        if byte == 0x30_u8 && @position + 1 < @bytes.size && @bytes[@position + 1] == 0x78_u8
          unless scan_typed_integer_literal || scan_base_aware_integer
            scan_hex_uint8_or_unsupported
          end
        elsif decimal_digit?(byte.to_i32)
          unless scan_decimal_float_literal || scan_typed_integer_literal
            unless scan_base_aware_integer
              unless scan_decimal_int64_literal
                unless scan_decimal_uint64_literal
                  unless scan_decimal_uint8_literal
                    unless scan_decimal_bare_int64_literal
                      scan_integer_or_unsupported
                    end
                  end
                end
              end
            end
          end
        else
          scan_identifier_or_unsupported
        end
      end
    end

    private def scan_typed_integer_literal : Bool
      start = @position
      result = TypedIntegerLiteral.scan(@bytes, start)
      return false if result.nil? || identifier_part_or_end_at?(result.finish_byte)

      @position = result.finish_byte
      add_token(LexTokenKind::IntegerLiteral, source_text(start, @position), start, @position)
      true
    end

    private def scan_decimal_float_literal : Bool
      start = @position
      result = DecimalFloatLiteral.scan(@bytes, start)
      if result.status.malformed?
        scan_unsupported(LexUnsupportedKind::Syntax)
        return true
      end
      return false unless result.status.valid?

      finish = result.finish_byte
      return false unless finish > start
      # `1.5if` is a number with an unknown suffix, not a number and a word.
      return false if finish < @bytes.size && identifier_part?(codepoint_at(finish)[0])

      spelling = source_text(start, finish)
      @position = finish
      add_token(LexTokenKind::FloatLiteral, spelling, start, finish)
      true
    end

    private def scan_base_aware_integer(signed : Bool = false) : Bool
      start = @position
      cursor = start + (signed ? 1 : 0)
      if cursor + 1 < @bytes.size && @bytes[cursor] == 0x30_u8 && @bytes[cursor + 1] == 0x78_u8
        scan_base_aware_hex_integer(start, cursor, signed)
      else
        scan_base_aware_decimal_suffix(start, cursor, signed)
      end
    end

    private def scan_base_aware_hex_integer(start : Int32, prefix_start : Int32, signed : Bool) : Bool
      cursor = prefix_start
      cursor += 2
      while cursor < @bytes.size
        byte = @bytes[cursor]
        if hexadecimal_digit?(byte.to_i32)
          cursor += 1
        elsif byte == 0x5f_u8
          following = cursor + 1 < @bytes.size ? @bytes[cursor + 1] : nil
          # Keep malformed separators in the candidate so the shared decoder
          # rejects them, while leaving non-hex identifier suffixes for the
          # existing unsupported-suffix route.
          if following.nil? || following == 0x5f_u8 ||
             (following && (hexadecimal_digit?(following.to_i32) || following.in?(0x09_u8, 0x0a_u8, 0x0d_u8, 0x20_u8)))
            cursor += 1
          else
            break
          end
        else
          break
        end
      end

      suffix = ""
      finish = cursor
      if cursor < @bytes.size && @bytes[cursor] == 0x5f_u8
        suffix_end = cursor + 1
        while suffix_end < @bytes.size && identifier_part?(codepoint_at(suffix_end)[0])
          suffix_end += codepoint_at(suffix_end)[1]
        end
        suffix = source_text(cursor, suffix_end)
        return false unless suffix.in?("_i32", "_u32")
        return false if identifier_part_or_end_at?(suffix_end)
        finish = suffix_end
      elsif cursor < @bytes.size && identifier_part?(codepoint_at(cursor)[0])
        return false
      end

      spelling = source_text(start, finish)
      decoded = BaseAwareIntegerLiteral.inspect(spelling)
      case decoded.status
      when .valid?
        @position = finish
        add_token(LexTokenKind::IntegerLiteral, spelling, start, finish)
      when .leading_zero?
        digit_start = start + (signed ? 1 : 0)
        diagnostic = LexDiagnostic.new(
          LexDiagnosticCode::LeadingZeroInteger,
          "octal constants should be prefixed with 0o",
          RawByteRange.new(@revision, digit_start.to_i64, (digit_start + 1).to_i64)
        )
        @position = finish
        add_error(diagnostic, start, finish)
        @status = LexStatus::LexicalError if @status.complete?
      when .malformed?
        add_integer_error(LexDiagnosticCode::MalformedInteger, "malformed integer literal", start, start, finish)
      when .out_of_range?
        add_integer_error(LexDiagnosticCode::IntegerOutOfRange, "integer literal is outside the admitted range", start, start, finish)
      else
        return false
      end
      true
    end

    private def scan_base_aware_decimal_suffix(start : Int32, digit_start : Int32, signed : Bool) : Bool
      cursor = digit_start
      while cursor < @bytes.size
        byte = @bytes[cursor]
        if decimal_digit?(byte.to_i32)
          cursor += 1
        elsif byte == 0x5f_u8
          following = cursor + 1 < @bytes.size ? @bytes[cursor + 1] : nil
          if following.nil? || following == 0x5f_u8 || (following && decimal_digit?(following.to_i32))
            cursor += 1
          else
            break
          end
        else
          break
        end
      end

      return false if cursor >= @bytes.size || @bytes[cursor] != 0x5f_u8
      suffix_end = cursor + 1
      while suffix_end < @bytes.size && identifier_part?(codepoint_at(suffix_end)[0])
        suffix_end += codepoint_at(suffix_end)[1]
      end
      suffix = source_text(cursor, suffix_end)
      return false unless suffix.in?("_i32", "_u32")
      return false if identifier_part_or_end_at?(suffix_end)

      finish = suffix_end
      spelling = source_text(start, finish)
      decoded = BaseAwareIntegerLiteral.inspect(spelling)
      case decoded.status
      when .valid?
        @position = finish
        add_token(LexTokenKind::IntegerLiteral, spelling, start, finish)
      when .leading_zero?
        diagnostic = LexDiagnostic.new(
          LexDiagnosticCode::LeadingZeroInteger,
          "octal constants should be prefixed with 0o",
          RawByteRange.new(@revision, digit_start.to_i64, (digit_start + 1).to_i64)
        )
        @position = finish
        add_error(diagnostic, start, finish)
        @status = LexStatus::LexicalError if @status.complete?
      when .malformed?
        add_integer_error(LexDiagnosticCode::MalformedInteger, "malformed integer literal", start, start, finish)
      when .out_of_range?
        add_integer_error(LexDiagnosticCode::IntegerOutOfRange, "integer literal is outside the admitted range", start, start, finish)
      else
        return false
      end
      true
    end

    private def scan_macro_wrapper_marker : Bool
      return false unless @use.parser_demand?

      if macro_frame = @macro_frames.top?
        if macro_frame.kind.variable? && macro_close_belongs_to_current_host?(macro_frame) &&
           macro_frame.delimiters_empty? && @bytes[@position] == 0x7d_u8
          start = @position
          @position += 1
          @macro_frames = @macro_frames.pop
          if template = @macro_template_state
            @macro_template_state = template.with_lexical(template.lexical.with(
              line_prefix_is_space: false, whitespace: false, beginning_of_line: false))
          end
          add_token(LexTokenKind::RightBrace, "}", start, @position)
          return true
        elsif macro_close_belongs_to_current_host?(macro_frame) && macro_frame.delimiters_empty? &&
              macro_frame.kind.control? && matches_ascii?(@position, "%}")
          start = @position
          @position += 2
          @macro_frames = @macro_frames.pop
          add_token(LexTokenKind::MacroControlClose, "%}", start, @position)
          return true
        elsif macro_close_belongs_to_current_host?(macro_frame) && macro_frame.delimiters_empty? &&
              macro_frame.kind.output? && matches_ascii?(@position, "}}")
          start = @position
          @position += 2
          @macro_frames = @macro_frames.pop
          add_token(LexTokenKind::MacroOutputClose, "}}", start, @position)
          return true
        end
      end

      if matches_ascii?(@position, "{%")
        start = @position
        @position += 2
        @macro_frames = @macro_frames.push(LexMacroFrameKind::Control, start, current_interpolation_opening_byte)
        add_token(LexTokenKind::MacroControlOpen, "{%", start, @position)
        true
      elsif matches_ascii?(@position, "{{")
        start = @position
        @position += 2
        @macro_frames = @macro_frames.push(LexMacroFrameKind::Output, start, current_interpolation_opening_byte)
        add_token(LexTokenKind::MacroOutputOpen, "{{", start, @position)
        true
      else
        false
      end
    end

    private def scan_macro_template_text(template : LexMacroTemplateState) : Nil
      limit = template.scan_limit_end_byte
      marker_fits = limit.nil? || @position + 2 <= limit.not_nil!
      if marker_fits && scan_macro_wrapper_marker
        return
      end

      result = LexMacroTemplateScanner.scan(@revision, @position, template)
      result = result || raise ArgumentError.new("macro template scanner found no source boundary")

      @macro_template_state = template.with_lexical(result.lexical)
      case result.kind
      when .text?
        start = @position
        @position = result.finish_byte
        append_candidate(LexScanCandidate.macro_template_text(start, @position))
      when .end?
        start = @position
        @position = result.finish_byte
        @macro_template_state = @macro_template_state.not_nil!.mark_end_seen(@position)
        append_candidate(LexScanCandidate.macro_template_end(start, @position))
      when .unsupported?
        start = @position
        @position = result.finish_byte
        @status = LexStatus::UnsupportedSyntax
        append_candidate(LexScanCandidate.unsupported(LexUnsupportedKind::Syntax, start, @position))
      when .macro_variable?
        start = @position
        @position = result.finish_byte
        name = result.name || raise ArgumentError.new("macro variable event has no name")
        append_candidate(LexScanCandidate.macro_variable(name, start, @position))
      end
    end

    private def replace_bounded_overrun(checkpoint : LexScanCheckpoint, limit_byte : Int32) : Nil
      start = checkpoint.position
      @position = limit_byte
      @status = LexStatus::UnsupportedSyntax
      @history = checkpoint.history
      @string_frames = checkpoint.string_frames
      @macro_frames = checkpoint.macro_frames
      @macro_template_state = checkpoint.macro_template_state
      @terminal_string_error = false
      @emitted = nil
      append_candidate(LexScanCandidate.unsupported(LexUnsupportedKind::Syntax, start, limit_byte))
    end

    private def current_interpolation_opening_byte : Int32?
      if frame = @string_frames.top?
        frame.opening_byte if frame.mode.interpolation_code?
      end
    end

    private def macro_close_belongs_to_current_host?(macro_frame : LexMacroFrame) : Bool
      if frame = @string_frames.top?
        frame.mode.interpolation_code? && macro_frame.interpolation_host_open_byte == frame.opening_byte
      else
        macro_frame.interpolation_host_open_byte.nil?
      end
    end

    private def observe_emitted_macro_delimiter(candidate : LexScanCandidate) : Nil
      return if @macro_frames.empty?
      token = candidate.token_kind
      return unless token

      case token
      when .left_paren?
        @macro_frames = @macro_frames.with_delimiter(LexMacroDelimiterKind::Parenthesis, true)
      when .right_paren?
        @macro_frames = @macro_frames.with_delimiter(LexMacroDelimiterKind::Parenthesis, false)
      when .left_bracket?
        @macro_frames = @macro_frames.with_delimiter(LexMacroDelimiterKind::Bracket, true)
      when .annotation_open?
        @macro_frames = @macro_frames.with_delimiter(LexMacroDelimiterKind::Bracket, true)
      when .right_bracket?
        @macro_frames = @macro_frames.with_delimiter(LexMacroDelimiterKind::Bracket, false)
      when .left_brace?
        @macro_frames = @macro_frames.with_delimiter(LexMacroDelimiterKind::Brace, true)
      when .right_brace?
        @macro_frames = @macro_frames.with_delimiter(LexMacroDelimiterKind::Brace, false)
      end
    end

    private def scan_symbol_literal : Nil
      start = @position
      if spelling = SymbolLiteralSourceShape.read(@bytes, start)
        @position = spelling[1]
        add_token(LexTokenKind::SymbolLiteral, spelling[0], start, @position)
      else
        scan_unsupported(LexUnsupportedKind::Syntax)
      end
    end

    private def scan_horizontal_space : Nil
      start = @position
      while @position < @bytes.size && @bytes[@position].in?(0x20_u8, 0x09_u8)
        @position += 1
      end
      add_trivia(TriviaKind::HorizontalSpace, start, @position)
    end

    private def floor_division_token_ahead? : Bool
      return false if @position + 1 >= @bytes.size
      return false unless @bytes[@position] == 0x2f_u8 && @bytes[@position + 1] == 0x2f_u8
      return true if @position + 2 >= @bytes.size

      !@bytes[@position + 2].in?(0x2f_u8, 0x3d_u8)
    end

    private def slash_pair_ahead? : Bool
      @position + 1 < @bytes.size && @bytes[@position] == 0x2f_u8 && @bytes[@position + 1] == 0x2f_u8
    end

    private def colon_token_context? : Bool
      return true if ternary_delimiters_active?

      case @context.base_decision
      when .legacy?
        @legacy_policy.colon_annotation_context?(@history, @position)
      when .type_colon?
        true
      when .delimited_list_index?
        true
      else
        false
      end
    end

    private def question_token_context? : Bool
      decision = @context.base_decision
      @context.type_syntax? || decision.delimited_list_index? || decision.method_definition_name? ||
        ternary_delimiters_active? ||
        ((decision.index_read? || decision.empty_typed_hash? || decision.nonempty_array?) &&
          @position > 0 && @bytes[@position - 1] == 0x5d_u8)
    end

    private def ternary_delimiters_active? : Bool
      @context.ternary_delimiters_enabled? &&
        @context.base_decision.in?(LexScanDecision::Legacy, LexScanDecision::IndexRead,
          LexScanDecision::EmptyTypedHash, LexScanDecision::EmptyTypedArray, LexScanDecision::NonemptyArray,
          LexScanDecision::DelimitedListIndex, LexScanDecision::ExpressionTypeSyntax)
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
      run = LexStringInterpolationKernel.scan_text_run(@revision, start + 1)
      if run.boundary.end_of_input?
        if @string_frames.empty?
          add_unterminated_string_error(start, start)
        else
          add_unterminated_open_string_error(start)
        end
        return
      end
      if run.boundary.string_close? && plain_string_text?(start + 1, run.finish_byte)
        @position = run.finish_byte + 1
        add_token(LexTokenKind::StringLiteral, source_text(start + 1, run.finish_byte), start, @position)
        return
      end

      @position += 1
      @string_frames = @string_frames.push_string(start)
      append_candidate(LexScanCandidate.string_open(start, @position))
    end

    # Command literals share the framed string/interpolation event stream in
    # parser-demand mode. The eager token projection and method-name decision
    # keep their existing, non-command policies.
    private def scan_command_literal : Nil
      start = @position
      @position += 1
      @string_frames = @string_frames.push_string(start, 0x60_u8)
      append_candidate(LexScanCandidate.string_open(start, @position))
    end

    private def scan_regex_open : Nil
      start = @position
      opening_delimiter = nil.as(UInt8?)
      delimiter = 0x2f_u8
      if @bytes[start] == 0x25_u8
        opening_delimiter = @bytes[start + 2]
        delimiter = LexStringInterpolationKernel.regex_closing_delimiter(opening_delimiter.not_nil!)
        @position += 3
      else
        @position += 1
      end
      @string_frames = @string_frames.push_regex(start, delimiter, opening_delimiter, opening_delimiter ? 1 : 0)
      append_candidate(LexScanCandidate.regex_open(start, @position))
    end

    private def percent_regex_delimiter_at?(position : Int32) : Bool
      position + 2 < @bytes.size && @bytes[position] == 0x25_u8 && @bytes[position + 1] == 0x72_u8 &&
        LexStringInterpolationKernel.regex_opening_delimiter?(@bytes[position + 2])
    end

    private def plain_string_text?(start : Int32, finish : Int32) : Bool
      cursor = start
      while cursor < finish
        return false if @bytes[cursor] == 0x5c_u8
        cursor += codepoint_at(cursor)[1]
      end
      true
    end

    private def scan_string_text : Nil
      frame = @string_frames.top? || raise ArgumentError.new("string text scan has no active frame")
      run = LexStringInterpolationKernel.scan_text_run(@revision, @position, frame.delimiter_byte)
      unless run.empty?
        @position = run.finish_byte
        append_candidate(LexScanCandidate.string_text(run.start_byte, run.finish_byte))
        return
      end

      case run.boundary
      when .interpolation_open?
        start = @position
        @position += 2
        @string_frames = @string_frames.push_interpolation(start)
        append_candidate(LexScanCandidate.interpolation_open(start, @position))
      when .string_close?
        start = @position
        @position += 1
        @string_frames = @string_frames.pop
        append_candidate(LexScanCandidate.string_close(start, @position))
      when .guarded?
        guard = run.guard || raise ArgumentError.new("guarded string boundary has no guard kind")
        case guard
        when .nul_byte?
          add_unterminated_string_error(@position, @position)
          @terminal_string_error = true
        when .raw_newline?, .raw_carriage_return?, .unsupported_escape?, .unicode_escape?
          scan_unsupported(LexUnsupportedKind::Context)
        else
          raise ArgumentError.new("guarded string boundary has no guard kind")
        end
      when .end_of_input?
        add_unterminated_open_string_error
      else
        raise ArgumentError.new("unknown string text boundary")
      end
    end

    private def scan_regex_text : Nil
      frame = @string_frames.top? || raise ArgumentError.new("regex text scan has no active frame")
      run = LexStringInterpolationKernel.scan_regex_text_run(
        @revision,
        @position,
        frame.delimiter_byte,
        frame.regex_opening_delimiter_byte,
        frame.regex_depth,
      )
      if run.nesting_depth != frame.regex_depth
        @string_frames = @string_frames.with_top_regex_depth(run.nesting_depth)
      end
      unless run.empty?
        @position = run.finish_byte
        append_candidate(LexScanCandidate.regex_text(run.start_byte, run.finish_byte))
        return
      end

      case run.boundary
      when .interpolation_open?
        start = @position
        @position += 2
        @string_frames = @string_frames.push_interpolation(start)
        append_candidate(LexScanCandidate.interpolation_open(start, @position))
      when .string_close?
        start = @position
        @position += 1
        options = LexStringInterpolationKernel.scan_regex_options(@revision, @position)
        unless options.valid?
          @position = start
          scan_unsupported(LexUnsupportedKind::Syntax)
          return
        end
        @position = options.finish_byte
        @string_frames = @string_frames.pop
        append_candidate(LexScanCandidate.regex_close(start, @position, options.options))
      when .guarded?
        guard = run.guard || raise ArgumentError.new("guarded regex boundary has no guard kind")
        case guard
        when .nul_byte?
          add_unterminated_string_error(@position, @position)
          @terminal_string_error = true
        else
          scan_unsupported(LexUnsupportedKind::Context)
        end
      when .end_of_input?
        add_unterminated_open_string_error
      else
        raise ArgumentError.new("unknown regex text boundary")
      end
    end

    private def add_unterminated_open_string_error : Nil
      add_unterminated_open_string_error(@position)
    end

    private def add_unterminated_open_string_error(candidate_start : Int32) : Nil
      frame = @string_frames.top? || raise ArgumentError.new("unterminated string diagnostic has no open frame")
      opening_byte = frame.opening_byte
      while parent = frame.parent
        frame = parent
        opening_byte = frame.opening_byte
      end
      @position = @bytes.size
      offending = RawByteRange.new(@revision, opening_byte.to_i64, (opening_byte + 1).to_i64)
      diagnostic = LexDiagnostic.new(
        LexDiagnosticCode::UnterminatedString,
        "Unterminated string literal",
        offending
      )
      add_error(diagnostic, candidate_start, @position)
      @terminal_string_error = true
      @status = LexStatus::LexicalError if @status.complete?
    end

    private def observe_emitted_code_brace(candidate : LexScanCandidate) : Nil
      return unless candidate.event_kind.token?
      return unless frame = @string_frames.top?
      return unless frame.mode.interpolation_code?

      item_kind = case candidate.token_kind.not_nil!
                  when .left_brace?  then LexStringFrameItemKind::OpenBrace
                  when .right_brace? then LexStringFrameItemKind::CloseBrace
                  else                    return
                  end
      transition = LexStringInterpolationKernel.observe_code_item(
        @string_frames,
        LexStringFrameItem.new(item_kind, candidate.start_byte)
      )
      @string_frames = transition.stack
    end

    private def legacy_projection_interpolation_punctuation? : Bool
      return false unless @use.legacy_projection?
      frame = @string_frames.top?
      !frame.nil? && frame.not_nil!.mode.interpolation_code?
    end

    private def scan_character_literal : Nil
      start = @position
      if CharacterLiteralSourceShape.deferred_escape?(@bytes, start)
        scan_unsupported(LexUnsupportedKind::Syntax)
        return
      end

      if literal = CharacterLiteralSourceShape.read(@bytes, start)
        @position = literal.finish_byte
        add_token(LexTokenKind::CharLiteral, literal.value, start, @position)
        return
      end

      finish = CharacterLiteralSourceShape.malformed_finish_byte(@bytes, start)
      finish = Math.max(finish, start + 1)
      @position = finish
      offending = RawByteRange.new(@revision, start.to_i64, (start + 1).to_i64)
      diagnostic = LexDiagnostic.new(
        LexDiagnosticCode::MalformedCharacterLiteral,
        "Malformed character literal",
        offending
      )
      add_error(diagnostic, start, finish)
      @status = LexStatus::LexicalError if @status.complete?
    end

    private def scan_instance_variable : Nil
      start = @position
      unless instance_variable_start_at?(start)
        scan_unsupported(LexUnsupportedKind::Syntax)
        return
      end
      codepoint, width = codepoint_at(start + 1)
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

    private def scan_special_variable : Nil
      start = @position
      if @use.parser_demand? && start + 1 < @bytes.size && @bytes[start + 1].in?(0x7e_u8, 0x3f_u8)
        @position += 2
        add_token(LexTokenKind::SpecialVariable, source_text(start, @position), start, @position)
      else
        scan_unsupported(LexUnsupportedKind::Syntax)
      end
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
      offending = RawByteRange.new(@revision, offending_start.to_i64, finish.to_i64)
      diagnostic = LexDiagnostic.new(code, message, offending)
      add_error(diagnostic, span_start, finish)
      @status = LexStatus::LexicalError if @status.complete?
    end

    private def add_class_variable_error(message : String, span_start : Int32, offending_start : Int32, offending_finish : Int32, finish : Int32) : Nil
      @position = finish
      offending = RawByteRange.new(@revision, offending_start.to_i64, offending_finish.to_i64)
      diagnostic = LexDiagnostic.new(LexDiagnosticCode::MalformedClassVariable, message, offending)
      add_error(diagnostic, span_start, finish)
      @status = LexStatus::LexicalError if @status.complete?
    end

    private def add_unterminated_string_error(start : Int32, offending_start : Int32) : Nil
      @position = @bytes.size
      offending = RawByteRange.new(@revision, offending_start.to_i64, offending_start.to_i64 + 1)
      diagnostic = LexDiagnostic.new(
        LexDiagnosticCode::UnterminatedString,
        "Unterminated string literal",
        offending
      )
      add_error(diagnostic, start, @position)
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
      add_error(diagnostic, start, @position)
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
      # Recursive type parsing may inspect an enclosing typed-hash separator
      # while looking for another union arm. The delimiter index also records
      # this as a lexical event, but does not interpret or admit its grammar.
      if (@context.common_brace_fat_arrow_tokens_enabled? ||
         @context.base_decision.empty_typed_hash? || @context.type_syntax? ||
         @context.base_decision.delimited_list_index?) &&
         matches_ascii?(start, "=>")
        @position += 2
        add_token(LexTokenKind::FatArrow, "=>", start, @position)
        return
      end

      if matches_ascii?(start, "->")
        @position += 2
        add_token(LexTokenKind::ProcArrow, "->", start, @position)
        return
      end

      if spelling = CompoundAssignmentGrammar.spelling_at(@bytes, start)
        kind = CompoundAssignmentGrammar.token_kind(spelling)
        @position += spelling.bytesize
        add_token(kind, spelling, start, @position)
        return
      end

      if matches_ascii?(start, "&+")
        @position += 2
        add_token(LexTokenKind::WrappingPlus, "&+", start, @position)
        return
      end

      if matches_ascii?(start, "&-") && !matches_ascii?(start, "&->")
        @position += 2
        add_token(LexTokenKind::WrappingMinus, "&-", start, @position)
        return
      end

      if matches_ascii?(start, "&*") && !matches_ascii?(start, "&**")
        @position += 2
        add_token(LexTokenKind::WrappingStar, "&*", start, @position)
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
                       elsif matches_ascii?(start, "===")
                         {"===", LexTokenKind::TripleEqual}
                       elsif matches_ascii?(start, "==")
                         {"==", LexTokenKind::EqualEqual}
                       elsif matches_ascii?(start, "!=")
                         {"!=", LexTokenKind::NotEqual}
                       elsif matches_ascii?(start, "<<")
                         {"<<", LexTokenKind::ShiftLeft}
                       elsif matches_ascii?(start, ">>")
                         {">>", LexTokenKind::ShiftRight}
                       elsif matches_ascii?(start, "||")
                         {"||", LexTokenKind::Or}
                       elsif matches_ascii?(start, "&&")
                         {"&&", LexTokenKind::And}
                       elsif matches_ascii?(start, "|")
                         {"|", LexTokenKind::Pipe}
                       elsif matches_ascii?(start, "^")
                         {"^", LexTokenKind::BitwiseXor}
                       else
                         case @bytes[start]
                         when 0x3d_u8 then {"=", LexTokenKind::Assign}
                         when 0x21_u8 then {"!", LexTokenKind::Bang}
                         when 0x2b_u8 then {"+", LexTokenKind::Plus}
                         when 0x2d_u8 then {"-", LexTokenKind::Minus}
                         when 0x2a_u8 then {"*", LexTokenKind::Star}
                         when 0x26_u8 then {"&", LexTokenKind::BitwiseAnd}
                         when 0x3c_u8 then {"<", LexTokenKind::Less}
                         when 0x7e_u8 then {"~", LexTokenKind::Tilde}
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
      matches_ascii?(position, "!==") || matches_ascii?(position, "<=>") ||
        matches_ascii?(position, "<<<") || matches_ascii?(position, "<<-") ||
        matches_ascii?(position, ">>>") || matches_ascii?(position, "&**") ||
        matches_ascii?(position, "=>") ||
        matches_ascii?(position, "=~") || matches_ascii?(position, "!~") ||
        (matches_ascii?(position, "**") && !type_pointer_suffix_tokens_enabled?) ||
        matches_ascii?(position, "++") || matches_ascii?(position, "--") ||
        matches_ascii?(position, "|||")
    end

    private def type_pointer_suffix_tokens_enabled? : Bool
      @use.parser_demand? && @context.type_syntax?
    end

    private def scan_integer_or_unsupported(signed : Bool = false) : Nil
      start = @position
      @position += 1 if signed
      digit_start = @position
      while @position < @bytes.size && decimal_digit?(@bytes[@position].to_i32)
        @position += 1
      end

      if @bytes[digit_start] == 0x30_u8 && @position - digit_start > 1
        offending = RawByteRange.new(@revision, digit_start.to_i64, digit_start.to_i64 + 1)
        diagnostic = LexDiagnostic.new(
          LexDiagnosticCode::LeadingZeroInteger,
          "octal constants should be prefixed with 0o",
          offending
        )
        add_error(diagnostic, start, @position)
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

    private def scan_decimal_uint8_literal : Bool
      start = @position
      cursor = start
      while cursor < @bytes.size
        if matches_ascii?(cursor, DecimalUInt8Literal::SUFFIX)
          finish = cursor + DecimalUInt8Literal::SUFFIX.bytesize
          return false if identifier_part_or_end_at?(finish)

          spelling = source_text(start, finish)
          result = DecimalUInt8Literal.inspect(spelling)
          case result.status
          when .valid?
            @position = finish
            add_token(LexTokenKind::IntegerLiteral, spelling, start, finish)
          when .leading_zero?
            body = spelling.byte_slice(0, spelling.bytesize - DecimalUInt8Literal::SUFFIX.bytesize)
            offending_finish = start + (body.starts_with?("0_") ? 2 : 1)
            @position = finish
            diagnostic = LexDiagnostic.new(
              LexDiagnosticCode::LeadingZeroInteger,
              "octal constants should be prefixed with 0o",
              RawByteRange.new(@revision, start.to_i64, offending_finish.to_i64)
            )
            add_error(diagnostic, start, finish)
            @status = LexStatus::LexicalError if @status.complete?
          when .malformed?
            add_integer_error(
              LexDiagnosticCode::MalformedDecimalUInt8,
              "malformed decimal UInt8 literal",
              start,
              start,
              finish
            )
          when .out_of_range?
            add_integer_error(
              LexDiagnosticCode::DecimalUInt8OutOfRange,
              "decimal integer is outside the UInt8 range",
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

    private def scan_decimal_int64_literal(signed : Bool = false) : Bool
      start = @position
      cursor = start + (signed ? 1 : 0)
      while cursor < @bytes.size
        if matches_ascii?(cursor, DecimalInt64Literal::SUFFIX)
          finish = cursor + DecimalInt64Literal::SUFFIX.bytesize
          return false if identifier_part_or_end_at?(finish)

          spelling = source_text(start, finish)
          result = DecimalInt64Literal.inspect(spelling)
          case result.status
          when .valid?
            @position = finish
            add_token(LexTokenKind::IntegerLiteral, spelling, start, finish)
          when .out_of_range?
            add_integer_error(
              LexDiagnosticCode::DecimalInt64OutOfRange,
              "decimal integer is outside the Int64 range",
              start,
              start,
              finish
            )
          when .leading_zero?
            first_digit = start + (signed ? 1 : 0)
            diagnostic = LexDiagnostic.new(
              LexDiagnosticCode::LeadingZeroInteger,
              "octal constants should be prefixed with 0o",
              RawByteRange.new(@revision, first_digit.to_i64, first_digit.to_i64 + 1)
            )
            @position = finish
            add_error(diagnostic, start, finish)
            @status = LexStatus::LexicalError if @status.complete?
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

    private def scan_decimal_bare_int64_literal(signed : Bool = false) : Bool
      start = @position
      cursor = start + (signed ? 1 : 0)
      digit_start = cursor
      while cursor < @bytes.size
        byte = @bytes[cursor]
        break unless decimal_digit?(byte.to_i32) || byte == 0x5f_u8
        cursor += 1
      end
      return false if cursor == digit_start
      return false if numeric_extension_at?(cursor)

      spelling = source_text(start, cursor)
      result = DecimalBareInt64Literal.inspect(spelling)
      case result.status
      when .valid?
        @position = cursor
        add_token(LexTokenKind::IntegerLiteral, spelling, start, cursor)
      when .out_of_range?
        @position = cursor
        add_token(LexTokenKind::IntegerLiteral, spelling, start, cursor)
      when .leading_zero?
        # Preserve the legacy contiguous-leading-zero diagnostic boundary
        # (`01_0` reports `01`). A grouped zero-leading spelling with no
        # contiguous second digit (for example `0_0`) belongs to this scanner.
        return false if digit_start + 1 < cursor && decimal_digit?(@bytes[digit_start + 1].to_i32)

        first_digit = start + (signed ? 1 : 0)
        diagnostic = LexDiagnostic.new(
          LexDiagnosticCode::LeadingZeroInteger,
          "octal constants should be prefixed with 0o",
          RawByteRange.new(@revision, first_digit.to_i64, first_digit.to_i64 + 1)
        )
        @position = cursor
        add_error(diagnostic, start, cursor)
        @status = LexStatus::LexicalError if @status.complete?
      else
        return false
      end
      true
    end

    private def numeric_extension_at?(position : Int32) : Bool
      return false if position >= @bytes.size
      byte = @bytes[position]
      if byte == 0x2e_u8
        # The common range delimiters end the numeric token. Decimal fractions
        # remain opaque to this scanner and are handled by the existing
        # unsupported-syntax boundary.
        return false if matches_ascii?(position, "..")
        # A dot followed by an identifier, tilde method name, or instance
        # variable starts a member suffix, not a decimal fraction. Fractions,
        # trailing dots, and range-like dots remain opaque to this scanner.
        return false if identifier_start_after_dot?(position)
        return false if position + 1 < @bytes.size && @bytes[position + 1] == 0x7e_u8
        return false if instance_variable_start_at?(position + 1)
        return true
      end
      return true if byte.in?(0x3f_u8, 0x5f_u8)
      return true if byte == 0x21_u8 && !(position + 1 < @bytes.size && @bytes[position + 1] == 0x3d_u8)
      return true if ascii_letter?(byte.to_i32)

      codepoint = codepoint_at(position)[0]
      identifier_start?(codepoint)
    end

    private def identifier_start_after_dot?(position : Int32) : Bool
      next_position = position + 1
      next_position < @bytes.size && identifier_start?(codepoint_at(next_position)[0])
    end

    private def instance_variable_start_at?(position : Int32) : Bool
      return false if position < 0 || position + 1 >= @bytes.size
      return false unless @bytes[position] == 0x40_u8
      return false if @bytes[position + 1] == 0x40_u8

      codepoint = codepoint_at(position + 1)[0]
      identifier_start?(codepoint) && codepoint != 0x5f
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

      type_nilability_suffix = @context.type_syntax? && @position < @bytes.size &&
                               @bytes[@position] == 0x3f_u8 && source_text(start, @position).in?("self", "_")
      if @position < @bytes.size && @bytes[@position].in?(0x3f_u8, 0x21_u8) &&
         !(@position + 1 < @bytes.size && @bytes[@position + 1] == 0x3d_u8) &&
         !type_nilability_suffix
        @position += 1
      end

      value = source_text(start, @position)
      kind = if value == "_"
               LexTokenKind::Underscore
             elsif LexerKeywords::KEYWORDS.includes?(value) &&
                   (!identifier_part_or_end_at?(@position) || type_nilability_suffix)
               LexTokenKind::Keyword
             else
               LexTokenKind::Identifier
             end
      add_token(kind, value, start, @position)
    end

    private def scan_unsupported(kind : LexUnsupportedKind) : Nil
      start = @position
      @position = @bytes.size
      @string_frames = LexStringFrameStack.new
      append_candidate(LexScanCandidate.unsupported(kind, start, @position))
      if @status.complete?
        @status = kind.context? ? LexStatus::UnsupportedContext : LexStatus::UnsupportedSyntax
      end
    end

    private def add_token(kind : LexTokenKind, value : String, start : Int32, finish : Int32) : Nil
      append_candidate(LexScanCandidate.token(kind, value, start, finish))
    end

    private def add_trivia(kind : TriviaKind, start : Int32, finish : Int32) : Nil
      append_candidate(LexScanCandidate.trivia(kind, start, finish))
    end

    private def add_error(diagnostic : LexDiagnostic, start : Int32, finish : Int32) : Nil
      append_candidate(LexScanCandidate.error(diagnostic, start, finish))
    end

    private def append_candidate(candidate : LexScanCandidate) : Nil
      raise ArgumentError.new("scan step emitted more than one candidate") if @emitted
      @emitted = candidate
      @history = LexScanHistory.new(candidate, @context, @history)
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
  end
end
