module AdamasV2
  # A structural route fact for one parenthesized call with direct named
  # arguments inside the already-supported Proc-body expression family. It
  # authenticates exact child slots up to a ProcLiteralBody statement and the
  # body's exact ProcLiteral parent; it does not authenticate source argument
  # spellings or grant the ProcLiteral its outer owner.
  private struct ProcBodyNamedCallOwnerFact
    getter call_index : Int32
    getter body_index : Int32
    getter proc_literal_index : Int32

    private def initialize(
      @call_index : Int32,
      @body_index : Int32,
      @proc_literal_index : Int32,
    )
    end

    def self.authenticate(
      nodes : Array(SyntaxNode),
      layout : SyntaxSourceLayout,
      call_index : Int32,
      parents : Array(Int32),
      slots : Array(Int32),
      call_shape_cache : Hash(Int32, Bool),
    ) : ProcBodyNamedCallOwnerFact?
      return nil unless parents.size == nodes.size && slots.size == nodes.size &&
                        valid_index?(call_index, nodes.size)

      call = nodes[call_index]?
      return nil unless call && call.ref.index == call_index.to_i64 && call.kind.call? &&
                        cached_named_call_shape?(nodes, layout, call_index, call_shape_cache)

      current_index = call_index
      depth = 0
      while depth < nodes.size
        depth += 1
        parent_index = parents[current_index]?
        return nil unless parent_index && valid_index?(parent_index, nodes.size)

        parent = nodes[parent_index]?
        child = nodes[current_index]?
        return nil unless parent && child && parent.ref.index == parent_index.to_i64 &&
                          child.ref.index == current_index.to_i64 &&
                          child_edge?(parent, child, slots[current_index]?)

        if parent.kind.proc_literal_body?
          proc_index = parents[parent_index]?
          return nil unless proc_index && valid_index?(proc_index, nodes.size)
          proc_literal = nodes[proc_index]?
          return nil unless proc_literal && proc_literal.ref.index == proc_index.to_i64 &&
                            proc_literal_body_edge?(nodes, parents, proc_index, parent_index, parent)

          return new(call_index, parent_index, proc_index)
        end

        return nil unless admitted_expression_edge?(
                            nodes,
                            layout,
                            parents,
                            slots,
                            call_shape_cache,
                            parent_index,
                            current_index,
                            parent,
                            child
                          )
        current_index = parent_index
      end

      nil
    end

    private def self.named_call_shape?(nodes : Array(SyntaxNode), layout : SyntaxSourceLayout, call : SyntaxNode) : Bool
      form = call.call_form
      return false unless form
      offset = case form
               when .parenthesized_direct?
                 0
               when .receiver_parenthesized?
                 1
               else
                 return false
               end
      return false if call.children.size <= offset
      if offset == 1
        receiver = resolve(nodes, call.children.first)
        return false if receiver && receiver.kind.path? && receiver.path_is_absolute
      end

      found_named = false
      call.children.each_with_index.all? do |ref, slot|
        child = resolve(nodes, ref)
        next false unless child
        next false if child.kind.named_argument? && slot < offset
        next true unless child.kind.named_argument?

        found_named = true
        valid_named_argument_shell?(nodes, layout, child)
      end && found_named
    end

    private def self.valid_named_argument_shell?(
      nodes : Array(SyntaxNode),
      layout : SyntaxSourceLayout,
      argument : SyntaxNode,
    ) : Bool
      name = argument.name
      key = argument.name_span
      return false unless argument.kind.named_argument? && argument.children.size == 1 && name && key
      value = resolve(nodes, argument.children.first)
      return false unless value
      layout.valid_identifier_spelling?(name) && layout.span_matches?(key, name) &&
        argument.span.start_byte == key.start_byte && argument.span.end_byte == value.span.end_byte &&
        value.span.start_byte > key.end_byte
    end

    private def self.admitted_expression_edge?(
      nodes : Array(SyntaxNode),
      layout : SyntaxSourceLayout,
      parents : Array(Int32),
      slots : Array(Int32),
      call_shape_cache : Hash(Int32, Bool),
      parent_index : Int32,
      child_index : Int32,
      parent : SyntaxNode,
      child : SyntaxNode,
    ) : Bool
      slot = slots[child_index]?
      return false unless slot && slot >= 0 && parent.children[slot]? == child.ref &&
                          span_contains?(parent, child)

      case parent.kind
      when .call?
        admitted_call_child?(nodes, layout, parent, slot)
      when .named_argument?
        slot == 0 && parent.children.size == 1 && valid_named_argument_shell?(nodes, layout, parent) &&
          parent.children.first? == child.ref && direct_named_call_parent?(
          nodes,
          layout,
          parents,
          slots,
          call_shape_cache,
          parent_index,
          parent
        )
      when .assign?
        slot == 1 && parent.children.size == 2 &&
          valid_proc_local_target?(nodes, layout, parents, slots, parent_index, parent)
      when .expressions_paren?
        slot == 0 && parent.children.size == 1
      when .and?, .or?
        slot < 2 && parent.children.size == 2
      when .not?
        slot == 0 && parent.children.size == 1
      when .ternary?
        slot < 3 && parent.children.size == 3
      when .nilable_cast?, .is_a_predicate?
        slot == 0 && parent.children.size == 2 && type_child?(nodes, parent.children[1])
      when .cast?
        slot == 0 && parent.children.size == 2 && common_type_child?(nodes, parent.children[1])
      when .read_instance_var?, .nil_predicate?
        slot < parent.children.size
      else
        false
      end
    end

    private def self.admitted_call_child?(
      nodes : Array(SyntaxNode),
      layout : SyntaxSourceLayout,
      call : SyntaxNode,
      slot : Int32,
    ) : Bool
      form = call.call_form
      return false unless form
      offset = case form
               when .parenthesized_direct?, .implicit_arguments?, .operator?, .index_read?, .index_read_safe?
                 0
               when .receiver_parenthesized?, .receiver?
                 1
               else
                 return false
               end
      return false if slot >= call.children.size
      child = resolve(nodes, call.children[slot])
      return false unless child
      if child.kind.named_argument?
        return false unless slot >= offset && valid_named_argument_shell?(nodes, layout, child)
      elsif slot == 0 && call.call_form.try(&.receiver_parenthesized?) == true
        # This bounded route admits relative Path receivers and ordinary
        # receiver expressions, but not absolute-path calls.
        return false if child.kind.path? && child.path_is_absolute
      end

      # Receiver slots are ordinary expression ancestors too. The offset only
      # reserves that slot from direct NamedArgument membership.
      true
    end

    private def self.direct_named_call_parent?(
      nodes : Array(SyntaxNode),
      layout : SyntaxSourceLayout,
      parents : Array(Int32),
      slots : Array(Int32),
      call_shape_cache : Hash(Int32, Bool),
      argument_index : Int32,
      argument : SyntaxNode,
    ) : Bool
      call_index = parents[argument_index]?
      argument_slot = slots[argument_index]?
      return false unless call_index && valid_index?(call_index, nodes.size)
      call = nodes[call_index]?
      return false unless call && call.kind.call? && argument_slot && argument_slot >= 0 &&
                          call.children[argument_slot]? == argument.ref
      cached_named_call_shape?(nodes, layout, call_index, call_shape_cache)
    end

    private def self.valid_proc_local_target?(
      nodes : Array(SyntaxNode),
      layout : SyntaxSourceLayout,
      parents : Array(Int32),
      slots : Array(Int32),
      assignment_index : Int32,
      assignment : SyntaxNode,
    ) : Bool
      body_index = parents[assignment_index]?
      return false unless body_index && valid_index?(body_index, nodes.size)
      body = nodes[body_index]?
      assignment_slot = slots[assignment_index]?
      return false unless body && body.kind.proc_literal_body? && assignment_slot && assignment_slot >= 0 &&
                          body.children[assignment_slot]? == assignment.ref

      target_ref = assignment.children.first?
      return false unless target_ref
      target = resolve(nodes, target_ref)
      return false unless target
      target_slot = slots[target.ref.index.to_i32]?
      return false unless target_slot == 0
      name = target.try(&.name)
      !!(assignment.children[0]? == target.ref &&
        target.kind.var? && target.children.empty? && name && name != "_" &&
        ContextualNameGrammar.local_binding_name?(name) && layout.valid_identifier_spelling?(name, allow_suffix: false) &&
        layout.span_matches?(target.span, name) && parents[target.ref.index.to_i32]? == assignment_index)
    end

    private def self.proc_literal_body_edge?(
      nodes : Array(SyntaxNode),
      parents : Array(Int32),
      proc_index : Int32,
      body_index : Int32,
      body : SyntaxNode,
    ) : Bool
      proc_literal = nodes[proc_index]?
      return false unless proc_literal && proc_literal.kind.proc_literal? && proc_literal.children.size >= 2 &&
                          proc_literal.children.last? == body.ref && parents[body_index]? == proc_index
      arrow = resolve(nodes, proc_literal.children.first)
      !!(arrow && arrow.kind.proc_literal_arrow?)
    end

    private def self.type_child?(nodes : Array(SyntaxNode), ref : NodeRef) : Bool
      type = resolve(nodes, ref)
      !!(type && (type.kind.path? || type.kind.nilable_type?))
    end

    private def self.common_type_child?(nodes : Array(SyntaxNode), ref : NodeRef) : Bool
      type = resolve(nodes, ref)
      !!(type && type.kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::GenericType,
        SyntaxNodeKind::NilableType, SyntaxNodeKind::GroupedType, SyntaxNodeKind::UnionType,
        SyntaxNodeKind::TypeOf))
    end

    private def self.span_contains?(parent : SyntaxNode, child : SyntaxNode) : Bool
      parent.span.start_byte <= child.span.start_byte && child.span.end_byte <= parent.span.end_byte
    end

    private def self.child_edge?(parent : SyntaxNode, child : SyntaxNode, slot : Int32?) : Bool
      !!(slot && slot >= 0 && parent.children[slot]? == child.ref)
    end

    private def self.cached_named_call_shape?(
      nodes : Array(SyntaxNode),
      layout : SyntaxSourceLayout,
      call_index : Int32,
      cache : Hash(Int32, Bool),
    ) : Bool
      return cache[call_index] if cache.has_key?(call_index)
      call = nodes[call_index]?
      result = !!(call && call.kind.call? && named_call_shape?(nodes, layout, call))
      cache[call_index] = result
      result
    end

    private def self.valid_index?(index : Int32, size : Int32) : Bool
      index >= 0 && index < size
    end

    private def self.resolve(nodes : Array(SyntaxNode), ref : NodeRef) : SyntaxNode?
      return nil if ref.index < 0 || ref.index >= nodes.size.to_i64
      node = nodes[ref.index.to_i32]?
      node if node && node.ref == ref
    end
  end
end
