module AdamasV2
  private struct MacroTemplateForVariableSourceFact
    getter name : String
    getter start_byte : Int32
    getter end_byte : Int32

    def initialize(@name : String, @start_byte : Int32, @end_byte : Int32)
    end

    def validates?(node : SyntaxNode) : Bool
      return false unless node.kind.macro_template_for_variable? && node.name == @name &&
                          node.span.start_byte == @start_byte.to_i64 && node.span.end_byte == @end_byte.to_i64

      name_span = node.name_span || return false
      name_span.start_byte == @start_byte.to_i64 && name_span.end_byte == @end_byte.to_i64
    end
  end

  # Immutable scanner facts for one `{% for ... %}` control header. The
  # binder and separator positions come from the existing shared cursor replay,
  # never from candidate AST ranges.
  private struct MacroTemplateForSourceFact
    getter open_start : Int32
    getter variables : Array(MacroTemplateForVariableSourceFact)
    getter comma_spans : Array(Tuple(Int32, Int32))
    getter in_span : Tuple(Int32, Int32)
    getter iterable_start : Int32
    getter iterable_end : Int32
    getter header_close_span : Tuple(Int32, Int32)

    def initialize(
      @open_start : Int32,
      @variables : Array(MacroTemplateForVariableSourceFact),
      @comma_spans : Array(Tuple(Int32, Int32)),
      @in_span : Tuple(Int32, Int32),
      @iterable_start : Int32,
      @iterable_end : Int32,
      @header_close_span : Tuple(Int32, Int32),
    )
    end

    def validates?(
      node : SyntaxNode,
      children : Array(SyntaxNode),
      iterable_consumed_end : Int64?,
    ) : Bool
      return false unless node.kind.macro_template_for? && node.span.start_byte == @open_start.to_i64 &&
                          node.name.nil? && node.name_span.nil? && node.children == children.map(&.ref) &&
                          @variables.size >= 1 && @comma_spans.size == @variables.size - 1 &&
                          children.size == @variables.size + 2

      previous_end = @open_start.to_i64
      @variables.each_with_index do |fact, index|
        child = children[index]?
        return false unless child && fact.validates?(child) && child.span.start_byte >= previous_end
        previous_end = child.span.end_byte
        if index < @comma_spans.size
          comma = @comma_spans[index]
          next_child = children[index + 1]?
          return false unless next_child && comma[0].to_i64 >= previous_end &&
                              comma[1] == comma[0] + 1 && comma[1].to_i64 <= next_child.span.start_byte
        end
      end

      last_variable = @variables.last? || return false
      iterable = children[@variables.size]?
      body = children[@variables.size + 1]?
      return false unless iterable && body && body.kind.macro_template_body? &&
                          iterable.span.start_byte == @iterable_start.to_i64 &&
                          @in_span[0].to_i64 >= last_variable.end_byte.to_i64 &&
                          @in_span[1] == @in_span[0] + 2 && @iterable_start >= @in_span[1] &&
                          iterable.span.start_byte < iterable.span.end_byte &&
                          iterable_consumed_end == @iterable_end.to_i64 &&
                          @header_close_span[0] >= @iterable_end &&
                          @header_close_span[1] == @header_close_span[0] + 2 &&
                          body.span.start_byte == @header_close_span[1].to_i64
      true
    end
  end

  private enum MacroTemplateForHeaderReplayState
    AwaitFor
    FirstVariable
    AfterVariable
    AfterComma
    AwaitIterable
    Complete
  end

  # Small state machine over the same scanner events used to validate macro
  # marker framing. It accepts only the token/trivia transitions measured in
  # Crystal's macro-for header grammar.
  private class MacroTemplateForHeaderReplay
    getter open_start : Int32

    @state : MacroTemplateForHeaderReplayState
    @variables : Array(MacroTemplateForVariableSourceFact)
    @comma_spans : Array(Tuple(Int32, Int32))
    @in_span : Tuple(Int32, Int32)?
    @iterable_start : Int32?
    @iterable_end : Int32?

    def initialize(@open_start : Int32)
      @state = MacroTemplateForHeaderReplayState::AwaitFor
      @variables = [] of MacroTemplateForVariableSourceFact
      @comma_spans = [] of Tuple(Int32, Int32)
      @in_span = nil
      @iterable_start = nil
      @iterable_end = nil
    end

    def consume(candidate : LexScanCandidate) : Bool
      case @state
      when .await_for?
        return false unless candidate.event_kind.token? &&
                            candidate.token_kind.try(&.keyword?) == true && candidate.token_value == "for"
        @state = MacroTemplateForHeaderReplayState::FirstVariable
      when .first_variable?, .after_comma?
        return true if header_space?(candidate)
        return false unless candidate.event_kind.token?
        kind = candidate.token_kind || return false
        return false unless kind.identifier? || kind.keyword? || kind.underscore?
        name = candidate.token_value || return false
        return false if name.empty? || candidate.finish_byte <= candidate.start_byte
        @variables << MacroTemplateForVariableSourceFact.new(name, candidate.start_byte, candidate.finish_byte)
        @state = MacroTemplateForHeaderReplayState::AfterVariable
      when .after_variable?
        return true if header_space?(candidate)
        return false unless candidate.event_kind.token?
        kind = candidate.token_kind || return false
        if kind.comma?
          return false unless candidate.finish_byte == candidate.start_byte + 1
          @comma_spans << {candidate.start_byte, candidate.finish_byte}
          @state = MacroTemplateForHeaderReplayState::AfterComma
        elsif candidate.token_value == "in" && (kind.identifier? || kind.keyword?)
          @in_span = {candidate.start_byte, candidate.finish_byte}
          @state = MacroTemplateForHeaderReplayState::AwaitIterable
        else
          return false
        end
      when .await_iterable?
        return true if header_space?(candidate)
        return false unless expression_start?(candidate)
        @iterable_start = candidate.start_byte
        @iterable_end = candidate.finish_byte
        @state = MacroTemplateForHeaderReplayState::Complete
      when .complete?
        return false
      end
      true
    end

    def complete? : Bool
      @state.complete?
    end

    # Continue tracking the parsed iterable's scanner-owned end until this
    # control frame's exact closing marker. Trivia may trail the expression;
    # any later non-trivia event becomes the authenticated expression end.
    def observe_iterable_event(candidate : LexScanCandidate) : Bool
      return false unless complete?
      return true if candidate.event_kind.trivia?

      case candidate.event_kind
      when .token?
        kind = candidate.token_kind || return false
        return false if kind.macro_control_open? || kind.macro_control_close? ||
                        kind.macro_output_open? || kind.macro_output_close?
      when .string_open?, .string_text?, .string_close?, .interpolation_open?, .interpolation_close?, .macro_variable?,
           .regex_open?, .regex_text?, .regex_close?
        nil
      else
        return false
      end
      @iterable_end = candidate.finish_byte
      true
    end

    def source_fact(close_candidate : LexScanCandidate) : MacroTemplateForSourceFact?
      return nil unless complete? && @variables.size >= 1 && @comma_spans.size == @variables.size - 1
      return nil unless close_candidate.event_kind.token? &&
                        close_candidate.token_kind.try(&.macro_control_close?) == true &&
                        close_candidate.finish_byte == close_candidate.start_byte + 2
      in_span = @in_span || return nil
      iterable_start = @iterable_start || return nil
      iterable_end = @iterable_end || return nil
      return nil unless iterable_end >= iterable_start && close_candidate.start_byte >= iterable_end
      MacroTemplateForSourceFact.new(
        @open_start,
        @variables.dup,
        @comma_spans.dup,
        in_span,
        iterable_start,
        iterable_end,
        {close_candidate.start_byte, close_candidate.finish_byte},
      )
    end

    private def header_space?(candidate : LexScanCandidate) : Bool
      candidate.event_kind.trivia? &&
        (candidate.trivia_kind.try(&.horizontal_space?) == true ||
          candidate.trivia_kind.try(&.line_continuation?) == true)
    end

    private def expression_start?(candidate : LexScanCandidate) : Bool
      case candidate.event_kind
      when .token?
        kind = candidate.token_kind || return false
        !kind.macro_control_open? && !kind.macro_control_close? &&
          !kind.macro_output_open? && !kind.macro_output_close?
      when .string_open?, .macro_variable?
        true
      else
        false
      end
    end
  end
end
