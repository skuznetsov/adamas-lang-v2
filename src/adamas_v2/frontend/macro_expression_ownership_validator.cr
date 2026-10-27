module AdamasV2
  # Prevents immutable trees from dropping a macro wrapper while retaining a
  # node whose source belongs to that wrapper's body.
  private class MacroExpressionOwnershipValidator
    def initialize(@layout : SyntaxSourceLayout, @nodes : Array(SyntaxNode))
    end

    def validate_ownership!(parent_index : Array(Int32)) : Nil
      unless @layout.macro_marker_scan_complete?
        raise ArgumentError.new("macro ownership requires a complete scanner pass")
      end

      nearest_macro_ancestor = Array(Int32).new(@nodes.size, -1)
      nearest_macro_definition = Array(Int32).new(@nodes.size, -1)
      nearest_template_begin = Array(Int32).new(@nodes.size, -1)
      nearest_template_conditional = Array(Int32).new(@nodes.size, -1)
      conditional_region_start = Array(Int64).new(@nodes.size, -1_i64)
      conditional_region_end = Array(Int64).new(@nodes.size, -1_i64)
      valid_template_begin = Array(Bool).new(@nodes.size, false)
      (@nodes.size - 1).downto(0) do |index|
        parent = parent_index[index]
        if parent >= 0
          nearest_macro_ancestor[index] = if macro_wrapper?(@nodes[parent])
                                            parent
                                          else
                                            nearest_macro_ancestor[parent]
                                          end
          nearest_macro_definition[index] = if @nodes[parent].kind.macro_def?
                                              parent
                                            else
                                              nearest_macro_definition[parent]
                                            end
          nearest_template_begin[index] = if @nodes[parent].kind.macro_template_begin?
                                            parent
                                          else
                                            nearest_template_begin[parent]
                                          end
          if @nodes[parent].kind.in?(SyntaxNodeKind::MacroTemplateIf, SyntaxNodeKind::MacroTemplateUnless)
            nearest_template_conditional[index] = parent
            conditional_region_start[index] = @nodes[index].span.start_byte
            conditional_region_end[index] = @nodes[index].span.end_byte
          else
            nearest_template_conditional[index] = nearest_template_conditional[parent]
            conditional_region_start[index] = conditional_region_start[parent]
            conditional_region_end[index] = conditional_region_end[parent]
          end
        end

        node = @nodes[index]
        if node.kind.macro_template_begin?
          valid_template_begin[index] = valid_template_begin_source?(node)
          unless valid_template_begin[index]
            raise ArgumentError.new("MacroTemplateBegin requires source-authenticated template ownership")
          end
          next
        end

        begin_index = nearest_template_begin[index]
        if begin_index >= 0
          begin_node = @nodes[begin_index]
          body = begin_node.children.first?.try { |ref| node_for(ref) }
          unless valid_template_begin[begin_index] && body &&
                 node.span.start_byte >= body.span.start_byte && node.span.end_byte <= body.span.end_byte
            raise ArgumentError.new("macro template descendants must remain inside their authenticated begin body")
          end
          next
        end

        conditional_index = nearest_template_conditional[index]
        if conditional_index >= 0
          unless node.span.start_byte >= conditional_region_start[index] &&
                 node.span.end_byte <= conditional_region_end[index]
            raise ArgumentError.new("conditional descendants must remain inside their exact source branch")
          end
          next
        end

        # Macro declarations have their own framed template source grammar.
        # Their embedded expressions are still validated by the ordinary
        # node-shape pass; the old expression-wrapper ancestry rule applies
        # only to standalone MacroExpression nodes.
        next if nearest_macro_definition[index] >= 0

        if node.kind.in?(SyntaxNodeKind::MacroTemplateIf, SyntaxNodeKind::MacroTemplateUnless)
          unless valid_template_conditional_source?(node)
            raise ArgumentError.new("macro template conditionals require source-authenticated ownership")
          end
          next
        end

        interval = @layout.enclosing_macro_marker_interval(node.span.start_byte, node.span.end_byte)
        next unless interval

        expected_wrapper_kind = case interval.open_kind
                                when .macro_control_open?
                                  SyntaxNodeKind::MacroExpression
                                when .macro_output_open?
                                  SyntaxNodeKind::MacroOutputExpression
                                else
                                  raise ArgumentError.new("macro interval has an invalid opening marker")
                                end

        ancestor_index = nearest_macro_ancestor[index]
        ancestor = ancestor_index >= 0 ? @nodes[ancestor_index] : nil
        owned = false
        if ancestor
          owned = ancestor.kind == expected_wrapper_kind &&
                  ancestor.span.start_byte == interval.open_start &&
                  ancestor.span.end_byte == interval.close_end
        end

        unless owned
          raise ArgumentError.new("macro-contained syntax nodes require their exact source wrapper ancestor")
        end
      end
    end

    private def macro_wrapper?(node : SyntaxNode) : Bool
      node.kind.macro_expression? || node.kind.macro_output_expression?
    end

    private def valid_template_begin_source?(node : SyntaxNode) : Bool
      return false unless node.children.size == 1

      body = node_for(node.children.first)
      if body && body.kind.macro_template_body?
        @layout.valid_macro_template_begin_source?(node, body)
      else
        false
      end
    end

    private def valid_template_conditional_source?(node : SyntaxNode) : Bool
      condition = node.children[0]?.try { |ref| node_for(ref) }
      body = node.children[1]?.try { |ref| node_for(ref) }
      alternate = node.children[2]?.try { |ref| node_for(ref) }
      return false unless condition && body && node.children.size.in?(2..3)
      return false if node.children.size == 3 && alternate.nil?

      @layout.valid_macro_template_conditional_source?(node, condition.not_nil!, body.not_nil!, alternate)
    end

    private def node_for(ref : NodeRef) : SyntaxNode?
      node = @nodes[ref.index.to_i32]?
      node if node && node.ref == ref
    end
  end
end
