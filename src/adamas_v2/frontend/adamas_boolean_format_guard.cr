module AdamasV2
  private class AdamasBooleanFormatGuard
    # Cumulative byte shift at each old operator's exclusive end.
    def initialize(@offsets : Array(Tuple(Int64, Int64)))
    end

    def equivalent?(original : SyntaxTree, formatted : SyntaxTree) : Bool
      return false unless original.node_count == formatted.node_count

      candidate_nodes = formatted.nodes
      original.nodes.each_with_index do |before, index|
        after = candidate_nodes[index]
        return false unless same_node?(before, after)
        return false unless original.if_chain_member?(before.ref) == formatted.if_chain_member?(after.ref) &&
                            original.receiver_brace_postfix_control_member?(before.ref) == formatted.receiver_brace_postfix_control_member?(after.ref) &&
                            original.assignment_rhs_if_member?(before.ref) == formatted.assignment_rhs_if_member?(after.ref) &&
                            original.named_call_argument_member?(before.ref) == formatted.named_call_argument_member?(after.ref)
      end
      true
    end

    private def same_node?(before : SyntaxNode, after : SyntaxNode) : Bool
      return false unless before.kind == after.kind && before.name == after.name && before.value == after.value &&
                          before.call_form == after.call_form && before.path_is_absolute == after.path_is_absolute &&
                          before.is_struct == after.is_struct && before.is_abstract == after.is_abstract &&
                          before.visibility == after.visibility && before.integer_literal == after.integer_literal &&
                          before.float_literal == after.float_literal && before.regex_options == after.regex_options
      return false unless before.children.map(&.index) == after.children.map(&.index) &&
                          same_span?(before.span, after.span) && same_span?(before.name_span, after.name_span) &&
                          same_span?(before.end_span, after.end_span) && same_span?(before.header_span, after.header_span)

      before_assignment = before.multi_assignment_layout
      after_assignment = after.multi_assignment_layout
      before_label = before.external_parameter_name
      after_label = after.external_parameter_name
      before_assignment.try(&.target_count) == after_assignment.try(&.target_count) &&
        same_span?(before_assignment.try(&.assignment_span), after_assignment.try(&.assignment_span)) &&
        before_label.try(&.name) == after_label.try(&.name) &&
        same_span?(before_label.try(&.span), after_label.try(&.span)) &&
        same_parameters?(before.block_parameters, after.block_parameters)
    end

    private def same_parameters?(before : Array(BlockParameterMetadata), after : Array(BlockParameterMetadata)) : Bool
      return false unless before.size == after.size

      before.each_with_index do |parameter, index|
        candidate = after[index]
        return false unless parameter.tuple? == candidate.tuple? && same_span?(parameter.source_span, candidate.source_span)
        if parameter.tuple?
          return false unless same_parameters?(parameter.children, candidate.children)
        else
          return false unless parameter.name == candidate.name
        end
      end
      true
    end

    private def same_span?(before : SourceSpan?, after : SourceSpan?) : Bool
      return after.nil? unless before
      return false unless after

      shifted_byte(before.start_byte) == after.start_byte && shifted_byte(before.end_byte) == after.end_byte
    end

    private def shifted_byte(offset : Int64) : Int64?
      index = @offsets.bsearch_index { |entry| entry.first > offset } || @offsets.size
      # An endpoint inside the old token cannot be projected through the edit.
      next_edit = @offsets[index]?
      return nil if next_edit && next_edit.first - 1 == offset

      index == 0 ? offset : offset + @offsets[index - 1].last
    end
  end
end
