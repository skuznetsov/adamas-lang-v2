module AdamasV2
  # Parser-facing event values intentionally have no LexItemId. They are
  # demand-scanned views; public IDs remain exclusive to complete Lexer output.
  private class ParseToken
    getter span : SourceSpan
    getter kind : LexTokenKind
    getter value : String

    @revision_id : SourceRevisionId

    def initialize(@span : SourceSpan, @kind : LexTokenKind, @value : String, @revision_id : SourceRevisionId)
    end

    def same_occurrence?(other : ParseToken) : Bool
      @revision_id == other.@revision_id &&
        @span.start_byte == other.span.start_byte &&
        @span.end_byte == other.span.end_byte &&
        @kind == other.kind && @value == other.value
    end

    def left_brace? : Bool
      @kind.left_brace?
    end

    def right_brace? : Bool
      @kind.right_brace?
    end

    def fat_arrow? : Bool
      @kind.fat_arrow?
    end
  end

  private class ParseTrivia
    getter span : SourceSpan
    getter kind : TriviaKind

    def initialize(@span : SourceSpan, @kind : TriviaKind)
    end
  end

  private class ParseUnsupported
    getter span : SourceSpan
    getter kind : LexUnsupportedKind

    def initialize(@span : SourceSpan, @kind : LexUnsupportedKind)
    end
  end

  private class ParseLexError
    getter span : SourceSpan
    getter diagnostic : LexDiagnostic

    def initialize(@span : SourceSpan, @diagnostic : LexDiagnostic)
    end
  end

  private class ParseStringOpen
    getter span : SourceSpan

    def initialize(@span : SourceSpan)
    end
  end

  private class ParseStringText
    getter span : SourceSpan

    def initialize(@span : SourceSpan)
    end
  end

  private class ParseInterpolationOpen
    getter span : SourceSpan

    def initialize(@span : SourceSpan)
    end
  end

  private class ParseInterpolationClose
    getter span : SourceSpan

    def initialize(@span : SourceSpan)
    end
  end

  private class ParseStringClose
    getter span : SourceSpan

    def initialize(@span : SourceSpan)
    end
  end

  private class ParseRegexOpen
    getter span : SourceSpan

    def initialize(@span : SourceSpan)
    end
  end

  private class ParseRegexText
    getter span : SourceSpan

    def initialize(@span : SourceSpan)
    end
  end

  private class ParseRegexClose
    getter span : SourceSpan
    getter options : String

    def initialize(@span : SourceSpan, @options : String)
    end
  end

  private class ParseMacroTemplateText
    getter span : SourceSpan

    def initialize(@span : SourceSpan)
    end
  end

  private class ParseMacroTemplateEnd
    getter span : SourceSpan

    def initialize(@span : SourceSpan)
    end
  end

  private class ParseMacroVariable
    getter span : SourceSpan
    getter name : String
    getter name_span : SourceSpan
    getter indexed : Bool

    def initialize(@span : SourceSpan, @name : String, @name_span : SourceSpan, @indexed : Bool)
    end
  end

  private alias ParseEvent = ParseToken | ParseTrivia | ParseUnsupported | ParseLexError |
                             ParseStringOpen | ParseStringText | ParseInterpolationOpen |
                             ParseInterpolationClose | ParseStringClose |
                             ParseRegexOpen | ParseRegexText | ParseRegexClose |
                             ParseMacroTemplateText | ParseMacroTemplateEnd | ParseMacroVariable

  private struct ParseBufferedEvent
    getter event : ParseEvent
    getter before : LexScanCheckpoint
    getter after : LexScanCheckpoint

    def initialize(@event : ParseEvent, @before : LexScanCheckpoint, @after : LexScanCheckpoint)
    end
  end

  # A per-parse demand cursor over the shared production scanner. Lookahead
  # buffers private events and checkpoints but never allocates public IDs.
  private class TokenCursor
    @revision : SourceRevision
    @scan : LexScanCursor
    @buffer : Array(ParseBufferedEvent)
    @head : Int32
    @committed : LexScanCheckpoint
    @context : LexScanContext

    def initialize(@revision : SourceRevision)
      @scan = LexScanCursor.new(@revision, LexScanUse::ParserDemand)
      @buffer = [] of ParseBufferedEvent
      @head = 0
      @committed = @scan.checkpoint
      @context = LexScanContext.new(LexScanDecision::Legacy)
    end

    def context : LexScanContext
      @context
    end

    def decision : LexScanDecision
      @context.base_decision
    end

    def committed_checkpoint : LexScanCheckpoint
      @committed
    end

    def buffer_head : Int32
      @head
    end

    def with_decision(decision : LexScanDecision, &block : -> T) : T forall T
      with_context(@context.with_base_decision(decision)) do
        yield
      end
    end

    def with_ternary_delimiters(&block : -> T) : T forall T
      with_context(@context.with_ternary_delimiters) do
        yield
      end
    end

    def with_brace_call_block_tokens(&block : -> T) : T forall T
      with_context(@context.with_brace_call_block_tokens) do
        yield
      end
    end

    def with_floor_division_tokens(&block : -> T) : T forall T
      with_context(@context.with_floor_division_tokens) do
        yield
      end
    end

    def with_multiplicative_tokens(&block : -> T) : T forall T
      with_context(@context.with_multiplicative_tokens) do
        yield
      end
    end

    def with_symbol_literals(&block : -> T) : T forall T
      with_context(@context.with_symbol_literals) do
        yield
      end
    end

    def with_common_brace_fat_arrow_tokens(&block : -> T) : T forall T
      with_context(@context.with_common_brace_fat_arrow_tokens) do
        yield
      end
    end

    def with_regex_operand(&block : -> T) : T forall T
      with_context(@context.with_regex_operand) do
        yield
      end
    end

    def enter_macro_template(
      expected_end_end_byte : Int32? = nil,
      scan_limit_end_byte : Int32? = nil,
    ) : Nil
      prepare_checkpoint_transition
      @scan.enter_macro_template(expected_end_end_byte, scan_limit_end_byte)
      @committed = @scan.checkpoint
    end

    def push_macro_template_control(kind : LexMacroTemplateControlKind) : Nil
      prepare_checkpoint_transition
      @scan.push_macro_template_control(kind)
      @committed = @scan.checkpoint
    end

    def next_macro_template_arm(kind : LexMacroTemplateControlKind) : Nil
      prepare_checkpoint_transition
      @scan.next_macro_template_arm(kind)
      @committed = @scan.checkpoint
    end

    def pop_macro_template_control(kind : LexMacroTemplateControlKind) : Nil
      prepare_checkpoint_transition
      @scan.pop_macro_template_control(kind)
      @committed = @scan.checkpoint
    end

    def push_macro_template_variable(open_byte : Int32) : Nil
      prepare_checkpoint_transition
      @scan.push_macro_template_variable(open_byte)
      @committed = @scan.checkpoint
    end

    def leave_macro_template : Nil
      prepare_checkpoint_transition
      @scan.leave_macro_template
      @committed = @scan.checkpoint
    end

    def leave_macro_template_control(close_span : SourceSpan) : Nil
      prepare_checkpoint_transition
      @scan.leave_macro_template_control(close_span)
      @committed = @scan.checkpoint
    end

    # Keep typed parser failures intact even if an internal cursor invariant is
    # already damaged while unwinding.
    def abort_macro_template : Nil
      begin
        @scan.restore(@committed)
        @buffer = @buffer[0...@head]
        @scan.abort_macro_template
        @committed = @scan.checkpoint
      rescue Exception
        nil
      end
    end

    def with_context(context : LexScanContext, &block : -> T) : T forall T
      previous = @context
      switch_context(context)
      begin
        yield
      ensure
        switch_context(previous)
      end
    end

    def select_decision(decision : LexScanDecision) : Nil
      select_context(@context.with_base_decision(decision))
    end

    def select_context(context : LexScanContext) : Nil
      switch_context(context) unless @context == context
    end

    def current_item : ParseEvent?
      skip_horizontal_and_comments
      raw_item_at(0)
    end

    def current_token : ParseToken?
      current_item.as?(ParseToken)
    end

    def consume_item : ParseEvent
      item = current_item || raise ArgumentError.new("cannot consume at end of input")
      advance_raw(1)
      item
    end

    def raw_item_at(offset : Int32) : ParseEvent?
      return nil if offset < 0
      buffered_at(@head + offset).try(&.event)
    end

    def peek_after_ignored(offset : Int32) : ParseEvent?
      return nil if offset < 0
      position = offset
      while item = raw_item_at(position)
        if ignored_trivia?(item)
          position += 1
        else
          return item
        end
      end
      nil
    end

    def skip_horizontal_and_comments : Nil
      while item = raw_item_at(0)
        if ignored_trivia?(item)
          advance_raw(1)
        else
          break
        end
      end
    end

    def advance_raw(count : Int32) : Nil
      raise ArgumentError.new("raw cursor advancement must be nonnegative") if count < 0
      count.times do
        entry = buffered_at(@head)
        break unless entry
        @committed = entry.after
        @head += 1
      end
      compact_buffer
    end

    private def buffered_at(index : Int32) : ParseBufferedEvent?
      return nil if index < @head
      while @buffer.size <= index
        before = @scan.checkpoint
        candidate = @scan.consume(@context)
        return nil unless candidate
        after = @scan.checkpoint
        @buffer << ParseBufferedEvent.new(to_event(candidate), before, after)
      end
      @buffer[index]?
    end

    private def to_event(candidate : LexScanCandidate) : ParseEvent
      span = SourceSpan.new(@revision, candidate.start_byte.to_i64, candidate.finish_byte.to_i64)
      case candidate.event_kind
      when .token?
        ParseToken.new(span, candidate.token_kind.not_nil!, candidate.token_value.not_nil!, @revision.id)
      when .trivia?
        ParseTrivia.new(span, candidate.trivia_kind.not_nil!)
      when .unsupported?
        ParseUnsupported.new(span, candidate.unsupported_kind.not_nil!)
      when .error?
        ParseLexError.new(span, candidate.diagnostic.not_nil!)
      when .string_open?
        ParseStringOpen.new(span)
      when .string_text?
        ParseStringText.new(span)
      when .interpolation_open?
        ParseInterpolationOpen.new(span)
      when .interpolation_close?
        ParseInterpolationClose.new(span)
      when .string_close?
        ParseStringClose.new(span)
      when .regex_open?
        ParseRegexOpen.new(span)
      when .regex_text?
        ParseRegexText.new(span)
      when .regex_close?
        options = candidate.token_value || raise ArgumentError.new("regex close event has no option sequence")
        ParseRegexClose.new(span, options)
      when .macro_template_text?
        ParseMacroTemplateText.new(span)
      when .macro_template_end?
        ParseMacroTemplateEnd.new(span)
      when .macro_variable?
        name = candidate.token_value || raise ArgumentError.new("macro variable event has no name")
        name_start = candidate.start_byte + 1
        name_end = name_start + name.bytesize
        name_span = SourceSpan.new(@revision, name_start.to_i64, name_end.to_i64)
        ParseMacroVariable.new(span, name, name_span, candidate.finish_byte > name_end)
      else
        raise ArgumentError.new("unknown private scan candidate kind")
      end
    end

    private def switch_context(context : LexScanContext) : Nil
      if entry = @buffer[@head]?
        raise ArgumentError.new("unconsumed scan suffix does not begin at the committed checkpoint") unless entry.before.same?(@committed)
      else
        raise ArgumentError.new("scanner checkpoint differs from committed cursor state") unless @scan.checkpoint.same?(@committed)
      end

      while @buffer.size > @head
        @buffer.pop
      end
      @scan.restore(@committed)
      @context = context
    end

    private def prepare_checkpoint_transition : Nil
      switch_context(@context)
    end

    private def ignored_trivia?(item : ParseEvent) : Bool
      if trivia = item.as?(ParseTrivia)
        trivia.kind.horizontal_space? || trivia.kind.comment?
      else
        false
      end
    end

    private def compact_buffer : Nil
      if @head >= 1024 && @head * 2 >= @buffer.size
        @buffer = @buffer[@head..]
        @head = 0
      end
    end
  end
end
