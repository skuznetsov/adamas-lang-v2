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

    def initialize(@revision : SourceRevision, @use : LexScanUse = LexScanUse::LegacyProjection)
      raise ArgumentError.new("invalid UTF-8 revisions cannot enter the source-span scanner") unless @revision.valid_utf8?
      @engine = LexScanEngine.new(@revision, @use)
      @owner_token = LexScanOwner.new
      @checkpoint = LexScanCheckpoint.new(
        @owner_token,
        @revision.id,
        0,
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
  end
end
