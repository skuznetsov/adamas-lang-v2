module AdamasV2
  # Private cursor used by both the public eager Lexer facade and future
  # parser-directed scanning. Lookahead is immutable until consume commits it.
  private class LexScanCursor
    @revision : SourceRevision
    @engine : LexScanEngine
    @owner_token : LexScanOwner
    @checkpoint : LexScanCheckpoint
    @use : LexScanUse
    @cached_step : LexScanStep?
    @cached_context : LexScanContext?
    @cached_base : LexScanCheckpoint?

    def initialize(
      @revision : SourceRevision,
      @use : LexScanUse = LexScanUse::LegacyProjection,
      start_byte : Int32 = 0,
    )
      raise ArgumentError.new("invalid UTF-8 revisions cannot enter the source-span scanner") unless @revision.valid_utf8?
      raise ArgumentError.new("scan cursor start is outside the source revision") unless start_byte.in?(0..@revision.byte_size)
      @engine = LexScanEngine.new(@revision, @use)
      @owner_token = LexScanOwner.new
      @checkpoint = LexScanCheckpoint.new(
        @owner_token,
        @revision.id,
        start_byte,
        LexStatus::Complete,
        nil
      )
      @cached_step = nil
      @cached_context = nil
      @cached_base = nil
    end

    def checkpoint : LexScanCheckpoint
      @checkpoint
    end

    def peek(context : LexScanContext) : LexScanCandidate?
      return nil if @checkpoint.position > @revision.byte_size
      return nil if @checkpoint.terminal_string_error?
      return nil if @checkpoint.status.unsupported_syntax?
      if template = @checkpoint.macro_template_state
        if limit = template.scan_limit_end_byte
          return nil if @checkpoint.position >= limit
        end
      end
      return nil if @checkpoint.position == @revision.byte_size && @checkpoint.string_frames.empty?
      return @cached_step.not_nil!.candidate if cached_for?(context)

      step = @engine.scan_step(@checkpoint, context)
      @cached_step = step
      @cached_context = context
      @cached_base = @checkpoint
      step.candidate
    end

    def peek(decision : LexScanDecision) : LexScanCandidate?
      peek(LexScanContext.new(decision))
    end

    def consume(context : LexScanContext) : LexScanCandidate?
      candidate = peek(context)
      return nil unless candidate

      step = @cached_step || raise ArgumentError.new("scan cursor lost its keyed lookahead")
      unless @cached_context == context && @cached_base.try(&.same?(@checkpoint))
        raise ArgumentError.new("scan cursor lookahead key changed before commit")
      end

      @checkpoint = step.checkpoint
      clear_cache
      candidate
    end

    def consume(decision : LexScanDecision) : LexScanCandidate?
      consume(LexScanContext.new(decision))
    end

    def restore(checkpoint : LexScanCheckpoint) : Nil
      # Validate both capabilities before mutating cursor state.
      checkpoint.validate_for!(@owner_token, @revision)
      @checkpoint = checkpoint
      clear_cache
    end

    # Moves over source that another owner frames, such as the text of a macro.
    # Such text is not code, so no token starts or ends inside it.
    def skip_to(position : Int32) : Nil
      raise ArgumentError.new("scan cursor can only skip forward") unless position.in?(@checkpoint.position..@revision.byte_size)
      raise ArgumentError.new("scan cursor cannot skip out of an open literal") unless @checkpoint.string_frames.empty?
      @checkpoint = LexScanCheckpoint.new(@owner_token, @revision.id, position, LexStatus::Complete, nil)
      clear_cache
    end

    def enter_macro_template(
      expected_end_end_byte : Int32? = nil,
      scan_limit_end_byte : Int32? = nil,
    ) : Nil
      raise ArgumentError.new("macro template mode requires parser-demand scanning") unless @use.parser_demand?
      raise ArgumentError.new("macro template mode is already active") if @checkpoint.macro_template_state
      if finish = expected_end_end_byte
        raise ArgumentError.new("macro template end bound is outside the source revision") unless finish.in?((@checkpoint.position + 3)..@revision.byte_size)
      end
      if limit = scan_limit_end_byte
        raise ArgumentError.new("macro template scan limit is outside the source revision") unless limit.in?((@checkpoint.position + 3)..@revision.byte_size)
        if expected = expected_end_end_byte
          raise ArgumentError.new("macro template expected end exceeds its scan limit") if expected > limit
        end
      end
      state = LexMacroTemplateState.enter(expected_end_end_byte, @checkpoint.string_frames, @checkpoint.macro_frames, scan_limit_end_byte)
      @checkpoint = @checkpoint.with_macro_template_state(state)
      clear_cache
    end

    def push_macro_template_control(kind : LexMacroTemplateControlKind) : Nil
      state = @checkpoint.macro_template_state || raise ArgumentError.new("macro template mode is not active")
      updated = state.push(kind, @checkpoint.string_frames, @checkpoint.macro_frames)
      @checkpoint = @checkpoint.with_macro_template_state(updated)
      clear_cache
    end

    def push_macro_template_variable(open_byte : Int32) : Nil
      state = @checkpoint.macro_template_state || raise ArgumentError.new("macro template mode is not active")
      raise ArgumentError.new("macro variable opener is not the committed source position") unless open_byte + 1 == @checkpoint.position
      raise ArgumentError.new("macro variable frame requires an empty wrapper stack") unless @checkpoint.macro_frames.empty?
      frames = @checkpoint.macro_frames.push(LexMacroFrameKind::Variable, open_byte, current_interpolation_opening_byte)
      @checkpoint = @checkpoint.with_macro_template_state(state, macro_frames: frames)
      clear_cache
    end

    def next_macro_template_arm(kind : LexMacroTemplateControlKind) : Nil
      state = @checkpoint.macro_template_state || raise ArgumentError.new("macro template mode is not active")
      frame = state.active_control(kind)
      updated = state.next_arm(kind)
      @checkpoint = @checkpoint.with_macro_template_state(updated, frame.string_seed, frame.macro_seed)
      clear_cache
    end

    def pop_macro_template_control(kind : LexMacroTemplateControlKind) : Nil
      state = @checkpoint.macro_template_state || raise ArgumentError.new("macro template mode is not active")
      frame = state.active_control(kind)
      updated = state.pop(kind)
      @checkpoint = @checkpoint.with_macro_template_state(updated, frame.string_seed, frame.macro_seed)
      clear_cache
    end

    def leave_macro_template : Nil
      state = @checkpoint.macro_template_state || raise ArgumentError.new("macro template mode is not active")
      raise ArgumentError.new("macro template end has not been consumed") unless state.end_seen
      raise ArgumentError.new("macro template control stack is not empty") unless state.controls_empty?
      raise ArgumentError.new("macro wrapper stack is not empty at macro template end") unless @checkpoint.macro_frames.empty?
      raise ArgumentError.new("macro template end does not match the authenticated source boundary") unless state.end_matches_expected?
      @checkpoint = @checkpoint.with_macro_template_state(nil, state.entry_string_frames, state.entry_macro_frames)
      clear_cache
    end

    # Standalone template controls finish at a scanner-authenticated `%}`
    # token, rather than at the special bare-end event used by MacroDef.
    # Keep the MacroDef exit contract above unchanged.
    def leave_macro_template_control(close_span : SourceSpan) : Nil
      raise ArgumentError.new("macro template mode requires parser-demand scanning") unless @use.parser_demand?
      state = @checkpoint.macro_template_state || raise ArgumentError.new("macro template mode is not active")
      close_span.validate_for!(@revision)
      raise ArgumentError.new("macro template control close must be exactly two bytes") unless close_span.end_byte - close_span.start_byte == 2
      raise ArgumentError.new("macro template control close does not match the source spelling") unless @revision.byte_at(close_span.start_byte) == 0x25_u8 && @revision.byte_at(close_span.start_byte + 1) == 0x7d_u8
      raise ArgumentError.new("macro template control close was not the last committed token") unless @checkpoint.position.to_i64 == close_span.end_byte

      previous = @checkpoint.history.try(&.candidate) || raise ArgumentError.new("macro template control close has no scanner history")
      raise ArgumentError.new("macro template control close was not scanner-authenticated") unless previous.event_kind.token? && previous.token_kind.try(&.macro_control_close?) == true &&
                                                                                                   previous.start_byte.to_i64 == close_span.start_byte && previous.finish_byte.to_i64 == close_span.end_byte
      raise ArgumentError.new("macro template control stack is not empty") unless state.controls_empty?
      raise ArgumentError.new("macro declaration end cannot exit a template control") if state.end_seen
      if expected_end = state.expected_end_end_byte
        raise ArgumentError.new("macro template control close does not match its expected boundary") unless close_span.end_byte == expected_end.to_i64
      end
      if limit = state.scan_limit_end_byte
        raise ArgumentError.new("macro template control close exceeds its scan limit") if close_span.end_byte > limit.to_i64
      end
      raise ArgumentError.new("macro template lexical mode is not balanced") unless state.lexical.mode.code? && !state.lexical.host_interpolation_active?
      raise ArgumentError.new("macro template string stack is not balanced") unless @checkpoint.string_frames.same?(state.entry_string_frames)
      raise ArgumentError.new("macro template wrapper stack is not balanced") unless @checkpoint.macro_frames.same?(state.entry_macro_frames)
      raise ArgumentError.new("macro template scan is not complete") unless @checkpoint.status.complete? && !@checkpoint.terminal_string_error?

      @checkpoint = @checkpoint.with_macro_template_state(nil, state.entry_string_frames, state.entry_macro_frames)
      clear_cache
    end

    # Error recovery must preserve the original parser failure. This operation
    # is deliberately total and cannot raise while unwinding a typed abort.
    def abort_macro_template : Nil
      state = @checkpoint.macro_template_state
      return unless state
      @checkpoint = @checkpoint.with_macro_template_state(nil, state.entry_string_frames, state.entry_macro_frames)
      clear_cache
    end

    def publish : LexedRevision
      LexedRevision.from_scan_checkpoint(@revision, @checkpoint)
    end

    private def cached_for?(context : LexScanContext) : Bool
      step = @cached_step
      cached_context = @cached_context
      base = @cached_base
      !step.nil? && cached_context == context && !base.nil? && base.not_nil!.same?(@checkpoint)
    end

    private def clear_cache : Nil
      @cached_step = nil
      @cached_context = nil
      @cached_base = nil
    end

    private def current_interpolation_opening_byte : Int32?
      if frame = @checkpoint.string_frames.top?
        frame.opening_byte if frame.mode.interpolation_code?
      end
    end
  end
end
