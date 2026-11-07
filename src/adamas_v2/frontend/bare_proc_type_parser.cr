module AdamasV2
  private struct BareProcTypeResult
    getter type_ref : NodeRef
    getter is_proc_type : Bool

    def initialize(@type_ref : NodeRef, @is_proc_type : Bool)
    end

    def proc_type? : Bool
      @is_proc_type
    end
  end

  # Shared arrow Proc grammar. Callers own type atoms and their context-specific
  # trivia rules; this parser owns the common comma, arrow, output, and node
  # construction sequence.
  private class BareProcTypeParser
    @session : ParseSession

    def initialize(@session : ParseSession)
    end

    def parse(
      first_input : NodeRef?,
      comma_boundary : Proc(Bool),
      token_after_input : Proc(NodeRef, Int32, ParseToken?),
      input_after_comma : Proc(Int64, Int32, NodeRef),
      output_after_arrow : Proc(ParseToken, NodeRef?),
      missing_arrow_message : String = "expected '->' after Proc inputs",
    ) : BareProcTypeResult
      inputs = [] of NodeRef
      inputs << first_input.not_nil! if first_input

      loop do
        delimiter = if input = inputs.last?
                      token_after_input.call(input, inputs.size)
                    else
                      @session.current_token
                    end

        unless delimiter
          if inputs.size == 1
            return BareProcTypeResult.new(inputs.first, false)
          end

          item = @session.current_item
          span = item ? item.span : @session.eof_span
          @session.reject(span, ParseIssueCode::ExpectedExpression, "expected a Proc input or '->'")
        end

        if delimiter.kind.proc_arrow?
          arrow = delimiter
          @session.consume_item
          output = output_after_arrow.call(arrow)
          return BareProcTypeResult.new(build(inputs, arrow, output), true)
        end

        if delimiter.kind.comma? && !comma_boundary.call
          comma = delimiter
          @session.consume_item
          following = input_after_comma.call(comma.span.end_byte, inputs.size)
          inputs << following
          next
        end

        if inputs.size == 1
          return BareProcTypeResult.new(inputs.first, false)
        end

        @session.reject(delimiter.span, ParseIssueCode::UnexpectedToken, missing_arrow_message)
      end
    end

    def build_parenthesized(
      inputs : Array(NodeRef),
      opener : ParseToken,
      closing : ParseToken,
      arrow : ParseToken,
      output : NodeRef?,
    ) : NodeRef
      unless opener.kind.left_paren? && closing.kind.right_paren? && arrow.kind.proc_arrow? &&
             opener.span.start_byte < closing.span.start_byte && closing.span.end_byte <= arrow.span.start_byte
        raise ArgumentError.new("parenthesized ProcType requires ordered source delimiters")
      end

      empty_inputs_at = inputs.empty? ? closing.span.start_byte : nil
      build(inputs, arrow, output, proc_start: opener.span.start_byte, empty_inputs_at: empty_inputs_at)
    end

    def build_grouped(
      inputs : Array(NodeRef),
      opener : ParseToken,
      closing : ParseToken,
      arrow : ParseToken,
      output : NodeRef?,
    ) : NodeRef
      unless opener.kind.left_paren? && closing.kind.right_paren? && arrow.kind.proc_arrow? &&
             opener.span.start_byte < arrow.span.start_byte && arrow.span.end_byte <= closing.span.start_byte &&
             output.try { |ref| @session.span_for(ref).end_byte <= closing.span.start_byte } != false
        raise ArgumentError.new("grouped ProcType requires ordered source delimiters")
      end

      proc_type = build(inputs, arrow, output)
      @session.append(
        SyntaxNodeKind::GroupedType,
        @session.source_span(opener.span.start_byte, closing.span.end_byte),
        children: [proc_type]
      )
    end

    private def build(
      inputs : Array(NodeRef),
      arrow : ParseToken,
      output : NodeRef?,
      proc_start : Int64? = nil,
      empty_inputs_at : Int64? = nil,
    ) : NodeRef
      unless arrow.kind.proc_arrow?
        raise ArgumentError.new("ProcType requires its source arrow token")
      end

      inputs_start = inputs.first?.try { |ref| @session.span_for(ref).start_byte } || empty_inputs_at || arrow.span.start_byte
      inputs_end = inputs.last?.try { |ref| @session.span_for(ref).end_byte } || inputs_start
      inputs_ref = @session.append(
        SyntaxNodeKind::ProcTypeInputs,
        @session.source_span(inputs_start, inputs_end),
        children: inputs
      )
      proc_end = output.try { |ref| @session.span_for(ref).end_byte } || arrow.span.end_byte
      children = [inputs_ref] of NodeRef
      children << output.not_nil! if output
      @session.append(
        SyntaxNodeKind::ProcType,
        @session.source_span(proc_start || inputs_start, proc_end),
        children: children,
        header_span: arrow.span
      )
    end
  end

  private struct ProcTypePolicy
    getter allow_bare_proc : Bool
    getter allow_grouped_proc : Bool
    getter comma_boundary : Proc(Bool)
    getter allow_parenthesized_proc_inputs : Bool

    def initialize(
      @allow_bare_proc : Bool,
      @allow_grouped_proc : Bool,
      @comma_boundary : Proc(Bool),
      @allow_parenthesized_proc_inputs : Bool = false,
    )
    end

    def grouped_child : ProcTypePolicy
      ProcTypePolicy.new(true, true, -> { false })
    end

    def proc_input : ProcTypePolicy
      ProcTypePolicy.new(false, @allow_grouped_proc, -> { false })
    end

    def proc_output : ProcTypePolicy
      ProcTypePolicy.new(false, @allow_grouped_proc, @comma_boundary)
    end
  end
end
