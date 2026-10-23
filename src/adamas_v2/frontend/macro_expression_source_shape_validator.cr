module AdamasV2
  # Authenticates the immutable wrapper against the scanner-indexed delimiters
  # and keeps its single expression body inside the exact source corridor.
  private class MacroExpressionSourceShapeValidator
    def initialize(
      @revision : SourceRevision,
      @layout : SyntaxSourceLayout,
      @nodes : Array(SyntaxNode),
    )
    end

    def validate!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      unless (node.kind.macro_expression? || node.kind.macro_output_expression?) &&
             children.size == 1 && node.children.size == 1 && node.children.first == children.first.ref &&
             no_wrapper_metadata?(node)
        raise ArgumentError.new("macro expression wrappers require one child and no unrelated metadata")
      end

      body = children.first
      unless valid_wrapper_source?(node, body) && valid_body_role?(node, body)
        raise ArgumentError.new("macro expression wrapper requires one mode-correct, source-owned body")
      end

      unless valid_body_descendants?(body, node.span.start_byte + 2, node.span.end_byte - 2)
        raise ArgumentError.new("macro expression body contains an unrepresented or out-of-body node")
      end
    end

    private def no_wrapper_metadata?(node : SyntaxNode) : Bool
      node.name.nil? && node.value.nil? && node.integer_literal.nil? && node.call_form.nil? &&
        node.name_span.nil? && !node.path_is_absolute && !node.is_struct && !node.is_abstract &&
        node.visibility.nil? && node.end_span.nil? && node.header_span.nil? &&
        node.block_parameters.empty? && node.multi_assignment_layout.nil?
    end

    private def valid_wrapper_source?(node : SyntaxNode, body : SyntaxNode) : Bool
      node.span.validate_for!(@revision)
      body.span.validate_for!(@revision)
      return false unless node.span.start_byte < node.span.end_byte

      open_start = node.span.start_byte
      open_end = open_start + 2
      close_end = node.span.end_byte
      close_start = close_end - 2
      return false unless open_end <= close_start

      open_kind, close_kind = if node.kind.macro_expression?
                                {LexTokenKind::MacroControlOpen, LexTokenKind::MacroControlClose}
                              else
                                {LexTokenKind::MacroOutputOpen, LexTokenKind::MacroOutputClose}
                              end

      return false unless @layout.valid_macro_marker_token?(open_start, open_end, open_kind) &&
                          @layout.valid_macro_marker_token?(close_start, close_end, close_kind) &&
                          @layout.valid_macro_marker_pair?(open_start, open_end, close_start, close_end, open_kind, close_kind)

      body_start = open_end
      body_end = close_start
      return false if @layout.contains_macro_marker?(body_start, body_end)
      return false unless body.span.start_byte >= body_start && body.span.end_byte <= body_end

      consumed_end = @layout.expression_consumed_end(body, @nodes)
      return false unless consumed_end && body.span.end_byte <= consumed_end && consumed_end <= body_end
      return false unless @layout.skip_complete_syntax_trivia(body_start, body.span.start_byte) == body.span.start_byte

      if node.kind.macro_expression?
        @layout.skip_complete_control_separators(consumed_end, body_end) == body_end
      else
        @layout.skip_complete_syntax_trivia(consumed_end, body_end) == body_end
      end
    end

    private def valid_body_role?(wrapper : SyntaxNode, body : SyntaxNode) : Bool
      if wrapper.kind.macro_output_expression?
        return false if body.kind.nop? || body.kind.expressions?
        return ordinary_expression_body?(body) || body.kind.assign? || body.kind.control_transfer?
      end

      if body.kind.nop?
        return body.span.start_byte == body.span.end_byte &&
          body.span.start_byte == wrapper.span.end_byte - 2
      end

      if body.kind.expressions?
        return false if body.children.size < 2
        return body.children.all? do |child_ref|
          child = node_for(child_ref)
          if child
            ordinary_expression_body?(child) || child.kind.assign? || child.kind.control_transfer?
          else
            false
          end
        end
      end

      ordinary_expression_body?(body) || body.kind.assign? || body.kind.control_transfer?
    end

    private def ordinary_expression_body?(node : SyntaxNode) : Bool
      SyntaxNodeExpressionValidator.ordinary_expression_kind?(node.kind)
    end

    private def valid_body_descendants?(body : SyntaxNode, body_start : Int64, body_end : Int64) : Bool
      pending = [body.ref.index.to_i32]

      until pending.empty?
        index = pending.pop
        return false unless index >= 0 && index < @nodes.size

        node = @nodes[index]
        return false unless node.ref.index == index.to_i64 &&
                            node.span.start_byte >= body_start && node.span.end_byte <= body_end

        # A real @type atom depends on macro-definition state that this tree
        # does not carry. A receiver field read named @type remains ordinary.
        return false if node.kind.instance_variable? && node.name == "@type"

        if node.kind.call? && node.call_form == CallForm::Implicit && node.children.empty?
          name_span = node.name_span
          return false if name_span && node.span.start_byte == name_span.start_byte &&
                          node.span.end_byte == name_span.end_byte
        end

        node.children.each do |child_ref|
          child = node_for(child_ref)
          return false unless child
          pending << child.ref.index.to_i32
        end
      end

      true
    end

    private def node_for(ref : NodeRef) : SyntaxNode?
      node = @nodes[ref.index.to_i32]?
      node if node && node.ref == ref
    end
  end
end
