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

        # Macro declarations have their own framed template source grammar.
        # Their embedded expressions are still validated by the ordinary
        # node-shape pass; the old expression-wrapper ancestry rule applies
        # only to standalone MacroExpression nodes.
        next if nearest_macro_definition[index] >= 0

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

    private def node_for(ref : NodeRef) : SyntaxNode?
      node = @nodes[ref.index.to_i32]?
      node if node && node.ref == ref
    end
  end
end
