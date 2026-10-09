module AdamasV2
  # Restricts ProcLiteral to the source-measured expression slots. This does
  # not grant general owner routes to any other expression kind.
  private class ProcLiteralOwnershipValidator
    @layout : SyntaxSourceLayout

    def initialize(@revision : SourceRevision, @nodes : Array(SyntaxNode), @root : NodeRef)
      @layout = SyntaxSourceLayout.new(@revision)
    end

    # ParseSession calls this before publishing an arena. Malformed topology or
    # an unadmitted Proc owner returns the first ProcLiteral for tree-free
    # UnsupportedSyntax reporting.
    def first_unadmitted : SyntaxNode?
      first_related = @nodes.find { |node| proc_literal_node?(node) }
      return nil unless first_related
      return first_related unless valid_tree_routes?

      parents, slots = build_parent_routes
      @nodes.each_with_index do |node, index|
        case node.kind
        when .proc_literal?
          return node unless valid_proc_children?(node) && admitted_owner?(index.to_i32, parents, slots)
        when .proc_literal_arrow?, .proc_literal_parameter?, .proc_literal_body?
          return node unless valid_helper_owner?(index.to_i32, parents, slots)
        end
      end
      nil
    end

    # SyntaxTreeValidator calls this after all refs, source spans, parent
    # counts, reachability, and node shapes have been validated.
    def validate_ownership!(parent_index : Array(Int32)) : Nil
      unless parent_index.size == @nodes.size && valid_tree_routes?
        raise ArgumentError.new("ProcLiteral ownership requires a complete syntax tree")
      end
      slots = parent_slots
      @nodes.each_with_index do |node, index|
        case node.kind
        when .proc_literal?
          unless valid_proc_children?(node) && admitted_owner?(index.to_i32, parent_index, slots)
            raise ArgumentError.new("ProcLiteral is outside an admitted expression owner")
          end
        when .proc_literal_arrow?, .proc_literal_parameter?, .proc_literal_body?
          unless valid_helper_owner?(index.to_i32, parent_index, slots)
            raise ArgumentError.new("ProcLiteral helper nodes require their exact ProcLiteral parent and slot")
          end
        end
      end
    end

    private def proc_literal_node?(node : SyntaxNode) : Bool
      node.kind.in?(SyntaxNodeKind::ProcLiteral, SyntaxNodeKind::ProcLiteralArrow,
        SyntaxNodeKind::ProcLiteralParameter, SyntaxNodeKind::ProcLiteralBody)
    end

    private def valid_helper_owner?(index : Int32, parents : Array(Int32), slots : Array(Int32)) : Bool
      return false if index < 0 || index >= @nodes.size
      node = @nodes[index]?
      return false unless node && node.kind.in?(SyntaxNodeKind::ProcLiteralArrow,
                            SyntaxNodeKind::ProcLiteralParameter, SyntaxNodeKind::ProcLiteralBody)
      parent_index = parents[index]?
      slot = slots[index]?
      return false unless parent_index && parent_index >= 0 && slot && slot >= 0
      parent = @nodes[parent_index]?
      return false unless parent && parent.kind.proc_literal? && valid_proc_children?(parent)
      refs = parent.children
      return false unless refs[slot]? == node.ref

      case node.kind
      when .proc_literal_arrow?
        slot == 0 && refs.first? == node.ref
      when .proc_literal_parameter?
        slot > 0 && slot < refs.size - 1
      when .proc_literal_body?
        slot == refs.size - 1 && refs.last? == node.ref
      else
        false
      end
    end

    private def valid_tree_routes? : Bool
      return false unless valid_root?

      root_index = @root.index.to_i32
      parent_counts = Array(Int32).new(@nodes.size, 0)
      @nodes.each_with_index do |node, index|
        return false unless node.ref.index == index.to_i64 && node.ref.owner == @root.owner

        node.children.each do |ref|
          return false unless ref.owner == @root.owner && ref.index >= 0 && ref.index < @nodes.size.to_i64
          child_index = ref.index.to_i32
          return false unless @nodes[child_index].ref == ref
          parent_counts[child_index] += 1
          return false if parent_counts[child_index] > 1
        end
      end
      return false unless parent_counts[root_index] == 0 && parent_counts.each_with_index.all? do |count, index|
                            index == root_index || count == 1
                          end

      reachable = Array(Bool).new(@nodes.size, false)
      pending = [root_index]
      until pending.empty?
        index = pending.pop
        next if reachable[index]

        reachable[index] = true
        @nodes[index].children.each { |ref| pending << ref.index.to_i32 }
      end
      reachable.all?
    end

    private def valid_root? : Bool
      return false if @nodes.empty? || @root.index < 0 || @root.index >= @nodes.size.to_i64
      index = @root.index.to_i32
      index == @nodes.size - 1 && @nodes[index].ref == @root
    end

    private def build_parent_routes : Tuple(Array(Int32), Array(Int32))
      parents = Array(Int32).new(@nodes.size, -1)
      slots = Array(Int32).new(@nodes.size, -1)
      @nodes.each_with_index do |node, parent|
        node.children.each_with_index do |ref, slot|
          child = ref.index.to_i32
          parents[child] = parent.to_i32
          slots[child] = slot.to_i32
        end
      end
      {parents, slots}
    end

    private def parent_slots : Array(Int32)
      slots = Array(Int32).new(@nodes.size, -1)
      @nodes.each_with_index do |node, parent|
        node.children.each_with_index do |ref, slot|
          child = ref.index.to_i32
          slots[child] = slot.to_i32 if child >= 0 && child < slots.size
        end
      end
      slots
    end

    private def admitted_owner?(index : Int32, parents : Array(Int32), slots : Array(Int32)) : Bool
      return false if index < 0 || index >= @nodes.size
      return true if @nodes[index].ref == @root
      return false if has_proc_ancestor?(index, parents) || has_call_block_ancestor?(index, parents)

      parent_index = parents[index]?
      slot = slots[index]?
      return false unless parent_index && parent_index >= 0 && slot && slot >= 0
      parent = @nodes[parent_index]?
      return false unless parent && parent.children[slot]? == @nodes[index].ref

      return true if parent.kind == SyntaxNodeKind::Expressions &&
                     (parent_index.to_i64 == @root.index || method_body_expressions?(parent_index, parents))
      return true if parent.kind.method_body? &&
                     direct_method_body_expression?(parent_index, slots[index], index, parents)

      return false unless parent.kind.call?
      case parent.call_form
      when CallForm::ParenthesizedDirect
        slot < parent.children.size
      when CallForm::ReceiverParenthesized
        slot > 0 && slot < parent.children.size
      else
        false
      end
    end

    private def has_proc_ancestor?(index : Int32, parents : Array(Int32)) : Bool
      ancestor = parents[index]?
      while ancestor && ancestor >= 0
        return true if @nodes[ancestor].kind.proc_literal?
        ancestor = parents[ancestor]?
      end
      false
    end

    private def has_call_block_ancestor?(index : Int32, parents : Array(Int32)) : Bool
      ancestor = parents[index]?
      while ancestor && ancestor >= 0
        kind = @nodes[ancestor].kind
        return true if kind.call_with_block? || kind.block?
        ancestor = parents[ancestor]?
      end
      false
    end

    private def method_body_expressions?(expressions_index : Int32, parents : Array(Int32)) : Bool
      method_body_index = parents[expressions_index]?
      return false unless method_body_index && method_body_index >= 0
      method_body = @nodes[method_body_index]?
      expressions = @nodes[expressions_index]?
      return false unless method_body && expressions && method_body.kind.method_body? &&
                          method_body.children.size == 1 && method_body.children.first == expressions.ref

      method_def_index = parents[method_body_index]?
      return false unless method_def_index && method_def_index >= 0
      ReceiverFreeNominalMethodOwnerValidator.new(@nodes, @layout).valid?(method_def_index, parents, true)
    end

    private def direct_method_body_expression?(
      method_body_index : Int32,
      slot : Int32,
      expression_index : Int32,
      parents : Array(Int32),
    ) : Bool
      method_body = @nodes[method_body_index]?
      expression = @nodes[expression_index]?
      return false unless method_body && expression && method_body.children.size == 1 && slot == 0 &&
                          method_body.children.first == expression.ref
      method_def_index = parents[method_body_index]?
      return false unless method_def_index && method_def_index >= 0
      ReceiverFreeNominalMethodOwnerValidator.new(@nodes, @layout).valid?(method_def_index, parents, true)
    end

    private def valid_proc_children?(node : SyntaxNode) : Bool
      refs = node.children
      return false if refs.size < 3
      return false unless ref_resolves_to_kind?(refs.first, SyntaxNodeKind::ProcLiteralArrow)
      return false unless ref_resolves_to_kind?(refs.last, SyntaxNodeKind::ProcLiteralBody)

      body = resolve_ref(refs.last)
      return false unless body && body.children.size == 1

      names = [] of String
      valid_parameters = refs[1...-1].all? do |ref|
        parameter = resolve_ref(ref)
        next false unless parameter && parameter.kind.proc_literal_parameter? && parameter.children.size == 1

        name = parameter.name
        next false unless name && !names.includes?(name)
        names << name

        restriction = resolve_ref(parameter.children.first)
        next false unless restriction
        case restriction.kind
        when .path?
          valid_path_node?(restriction)
        when .nilable_type?
          type_children = restriction.children
          if type_children.size == 1
            path = resolve_ref(type_children.first)
            path ? valid_path_node?(path) : false
          else
            false
          end
        else
          false
        end
      end
      valid_parameters && names.size == refs.size - 2 &&
        valid_body_expression_tree?(body.children.first, names)
    end

    private def valid_body_expression_tree?(root_ref : NodeRef, parameter_names : Array(String)) : Bool
      node = resolve_ref(root_ref)
      return false unless node
      case node.kind
      when .var?
        node.children.empty? && parameter_names.includes?(node.name.to_s)
      when .number_literal?
        node.children.empty?
      when .call?
        if node.call_form == CallForm::Operator && node.name == "+" && node.children.size == 2
          node.children.all? do |child|
            valid_arithmetic_expression_tree?(child, parameter_names)
          end
        else
          valid_parameter_forwarding_call?(node, parameter_names)
        end
      else
        false
      end
    end

    # A forwarding call is admitted only as the entire body expression. The
    # recursive arithmetic corridor deliberately contains no ordinary calls.
    private def valid_arithmetic_expression_tree?(ref : NodeRef, parameter_names : Array(String)) : Bool
      pending = [ref]
      until pending.empty?
        current = pending.pop
        node = resolve_ref(current)
        return false unless node

        case node.kind
        when .var?
          return false unless node.children.empty? && parameter_names.includes?(node.name.to_s)
        when .number_literal?
          return false unless node.children.empty?
        when .call?
          return false unless node.call_form == CallForm::Operator && node.name == "+" && node.children.size == 2
          node.children.each { |child| pending << child }
        else
          return false
        end
      end
      true
    end

    private def valid_parameter_forwarding_call?(node : SyntaxNode, parameter_names : Array(String)) : Bool
      name = node.name
      name_span = node.name_span
      return false unless node.call_form == CallForm::ParenthesizedDirect && name && !name.empty? && name_span
      return false if Lexer::KEYWORDS.includes?(name) || !@layout.valid_identifier_spelling?(name, allow_suffix: false)
      return false unless @layout.span_matches?(name_span, name)

      arguments = node.children
      return false unless arguments.size == parameter_names.size
      arguments.each_with_index.all? do |ref, index|
        argument = resolve_ref(ref)
        next false unless argument
        argument.kind.var? && argument.children.empty? && argument.name == parameter_names[index]?
      end
    end

    private def ref_resolves_to_kind?(ref : NodeRef, kind : SyntaxNodeKind) : Bool
      node = resolve_ref(ref)
      return false unless node
      node.kind == kind
    end

    private def resolve_ref(ref : NodeRef) : SyntaxNode?
      return nil unless ref.owner == @root.owner && ref.index >= 0 && ref.index < @nodes.size.to_i64
      node = @nodes[ref.index.to_i32]?
      node if node && node.ref == ref
    end

    private def valid_path_node?(node : SyntaxNode) : Bool
      return false unless node.kind.path? && !node.children.empty?

      node.children.all? do |ref|
        segment = resolve_ref(ref)
        next false unless segment
        segment.kind.path_segment? && segment.children.empty?
      end
    end
  end
end
