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
      (@nodes.size - 1).downto(0) do |index|
        parent = parent_index[index]
        if parent >= 0
          nearest_macro_ancestor[index] = if macro_wrapper?(@nodes[parent])
                                            parent
                                          else
                                            nearest_macro_ancestor[parent]
                                          end
        end

        node = @nodes[index]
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
  end
end
