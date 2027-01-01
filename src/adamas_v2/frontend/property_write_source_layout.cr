module AdamasV2
  # Authenticates the source corridor for a receiver property assignment.
  # The Call name includes the setter `=`, while name_span owns only the
  # complete selector identifier.
  private class PropertyWriteSourceLayoutValidator
    def initialize(
      @revision : SourceRevision,
      @layout : SyntaxSourceLayout,
      @nodes : Array(SyntaxNode),
    )
    end

    def valid?(node : SyntaxNode, receiver : SyntaxNode, value : SyntaxNode) : Bool
      name = node.name
      selector_span = node.name_span
      return false unless node.kind.call? && node.call_form == CallForm::PropertyWrite &&
                          name && name.bytesize > 1 && name.ends_with?("=") && selector_span

      selector = name.byte_slice(0, name.bytesize - 1)
      return false unless @layout.valid_method_selector_spelling?(selector) &&
                          selector_span.end_byte - selector_span.start_byte == selector.bytesize.to_i64

      selector_span.validate_for!(@revision)
      return false unless @layout.identifier_token_at?(
                            selector_span.start_byte, selector_span.end_byte, selector
                          )

      return false unless node.value.nil? && node.integer_literal.nil? && node.float_literal.nil? &&
                          !node.path_is_absolute && !node.is_struct && !node.is_abstract &&
                          node.visibility.nil? && node.end_span.nil? && node.header_span.nil? &&
                          node.multi_assignment_layout.nil? && node.external_parameter_name.nil? &&
                          node.block_parameters.empty? &&
                          node.span.start_byte == receiver.span.start_byte &&
                          node.span.end_byte == value.span.end_byte &&
                          receiver.span.start_byte < receiver.span.end_byte &&
                          value.span.start_byte < value.span.end_byte

      receiver_end = @layout.expression_consumed_end(receiver, @nodes)
      return false unless receiver_end && receiver_end >= receiver.span.end_byte &&
                          receiver_end < selector_span.start_byte

      dot = @layout.skip_complete_syntax_trivia(receiver_end, selector_span.start_byte)
      return false unless dot && dot < selector_span.start_byte &&
                          @layout.operator_token_at?(dot, dot + 1, ".") &&
                          @layout.skip_complete_syntax_trivia(dot + 1, selector_span.start_byte) == selector_span.start_byte

      equals = @layout.skip_complete_syntax_trivia(selector_span.end_byte, value.span.start_byte)
      return false unless equals && equals < value.span.start_byte &&
                          @layout.line_terminator_free?(selector_span.end_byte, equals) &&
                          @layout.operator_token_at?(equals, equals + 1, "=") &&
                          @layout.skip_complete_syntax_trivia(equals + 1, value.span.start_byte) == value.span.start_byte

      !!@layout.expression_consumed_end(value, @nodes)
    end

    @revision : SourceRevision
    @layout : SyntaxSourceLayout
    @nodes : Array(SyntaxNode)
  end
end
