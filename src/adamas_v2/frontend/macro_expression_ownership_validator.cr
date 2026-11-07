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
      nearest_template_for = Array(Int32).new(@nodes.size, -1)
      nearest_template_for_region = Array(Int32).new(@nodes.size, -1)
      conditional_region_start = Array(Int64).new(@nodes.size, -1_i64)
      conditional_region_end = Array(Int64).new(@nodes.size, -1_i64)
      valid_template_begin = Array(Bool).new(@nodes.size, false)
      valid_template_for = Array(Bool).new(@nodes.size, false)
      @nodes.each_with_index do |node, index|
        next unless node.kind.macro_template_for?
        unless valid_template_for_source?(node)
          raise ArgumentError.new("MacroTemplateFor requires source-authenticated template ownership")
        end
        valid_template_for[index] = true
      end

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
          nearest_template_for[index] = if @nodes[parent].kind.macro_template_for?
                                          parent
                                        else
                                          nearest_template_for[parent]
                                        end
          nearest_template_for_region[index] = if @nodes[parent].kind.macro_template_for?
                                                 index
                                               else
                                                 nearest_template_for_region[parent]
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
        if node.kind.macro_template_body? && !valid_template_body_owner?(index, parent_index, valid_template_begin, valid_template_for)
          raise ArgumentError.new("MacroTemplateBody requires a direct source-authenticated template owner")
        end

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

        for_index = nearest_template_for[index]
        if for_index >= 0
          region_index = nearest_template_for_region[index]
          for_node = @nodes[for_index]
          region = region_index >= 0 ? @nodes[region_index]? : nil
          unless valid_template_for[for_index] && region && for_node.children.includes?(region.not_nil!.ref) &&
                 node.span.start_byte >= region.not_nil!.span.start_byte &&
                 node.span.end_byte <= region.not_nil!.span.end_byte
            raise ArgumentError.new("macro template descendants must remain inside an authenticated for child region")
          end

          body_ref = for_node.children.last?
          if body_ref == region.not_nil!.ref
            next
          end

          interval = @layout.enclosing_macro_marker_interval(node.span.start_byte, node.span.end_byte)
          if interval && interval.open_start == for_node.span.start_byte && interval.open_kind.macro_control_open?
            # The For source fact authenticates the exact header/iterable slot.
            # Nested macro delimiters still use their ordinary wrapper route.
            next
          end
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

    private def valid_template_for_source?(node : SyntaxNode) : Bool
      return false if node.children.size < 3
      children = node.children.map do |ref|
        node_for(ref) || return false
      end
      @layout.valid_macro_template_for_source?(node, children)
    end

    private def valid_template_body_owner?(
      index : Int32,
      parent_index : Array(Int32),
      valid_template_begin : Array(Bool),
      valid_template_for : Array(Bool),
    ) : Bool
      parent = parent_index[index]
      return false if parent < 0

      node = @nodes[index]
      owner = @nodes[parent]
      case owner.kind
      when .macro_def?
        owner.children.size == 2 && owner.children[1]? == node.ref
      when .macro_template_begin?
        valid_template_begin[parent] && owner.children.size == 1 && owner.children.first? == node.ref
      when .macro_template_if?, .macro_template_unless?
        owner.children[1]? == node.ref && valid_template_conditional_source?(owner)
      when .macro_template_for?
        valid_template_for[parent] && owner.children.last? == node.ref
      when .macro_template_else?
        owner.children.size == 1 && owner.children.first? == node.ref &&
          @layout.valid_macro_template_else_source?(owner, node)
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
