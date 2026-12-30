module AdamasV2
  private class SchedulerProgram
    # The original pass has already checked every pattern, argument and
    # failure domain. Prove separately that the child cannot expose its
    # identity, start independent work or suspend outside this chain.
    private def typed_await?(call : SyntaxNode, plan : AwaitElision, depth : Int32) : Bool
      return false unless depth > 0 && call.kind.call? && call.call_form == CallForm::ParenthesizedDirect
      worker = worker_scope[call.name]?
      return false unless worker && worker.async?
      return false unless worker.task.result_type.int? && worker.task.failure && worker.params.all? { |_, kind| kind.int? || kind.bool? }
      plan.launches += 1
      return false if plan.launches >= 64
      return false unless children(call).all? { |arg| typed_node?(arg, plan, depth - 1) }
      definition = worker.node.ref
      return false unless plan.expanding.add?(definition)
      in_source_tree(worker.tree) do
        return false unless function_body(worker.node).all? { |part| typed_node?(part, plan, depth - 1) }
      end
      plan.expanding.delete(definition)
      plan.typed << definition
      plan.sites << call.ref
      true
    end

    private def typed_node?(node : SyntaxNode, plan : AwaitElision, depth : Int32) : Bool
      return false if depth <= 0
      depth -= 1
      case node.kind
      when .var?, .number_literal?, .bool_literal?, .nop?, .path?
        return true
      when .call?
        args = children(node)
        if node.call_form == CallForm::Operator
          return args.all? { |arg| typed_node?(arg, plan, depth) }
        end
        return false unless node.name == "await" && args.size == 1 &&
                            node.call_form.in?(CallForm::ImplicitArguments, CallForm::ParenthesizedDirect)
        return typed_await?(args.first, plan, depth)
      when .call_with_block?
        header, block = children(node)
        return false unless self.class.scope_call?(header)
        plan.scopes += 1
        return false if plan.scopes > 64
        return children(block).all? { |part| typed_node?(part, plan, depth) }
      when .when_header?
        # Only the guard is an expression. Pattern constructors bind names.
        return node.value != "guard" || typed_node?(children(node).last, plan, depth)
      when .expressions?, .expressions_paren?, .assign?, .op_assign?, .return?, .if?, .unless?,
           .failure_return?, .variant_application?, .try_propagation?, .case?, .when_arm?,
           .when_body?, .else_arm?, .not?, .and?, .or?
        return children(node).all? { |part| typed_node?(part, plan, depth) }
      end
      false
    end

    # Allocate only the outcome in the caller. The child's temporary slots
    # start above it and can be reused after observation. A fresh frame keeps
    # lexical unwinding, parameter writes and pattern names local to the child.
    private def inline_typed_await(call : SyntaxNode, worker : Worker) : Value
      values = children(call).map_with_index { |arg, i| typed_value(arg, worker.params[i][1]) }
      error = worker.task.failure.not_nil!
      kind = outcome_type(error)
      dst = allocate(call, kind)
      target = AwaitTarget.new(dst, [] of Int32)
      parent = @frame
      patterns = @pattern_bindings
      @pattern_bindings = [] of Set(String)
      @frame = Frame.new(slots: parent.slots)
      @frame.typed_result = true
      @frame.failure = error
      @frame.await_target = target
      setup = worker.params.map_with_index do |(name, type), i|
        slot = allocate(call, type)
        @frame.locals[name] = Local.new(slot, type)
        assign_value(slot, values[i])
      end
      emit("ad_hold_typed_await(r, t, #{dst}); #{setup.join(" ")}")
      emit("") # Child entry jump, as for an ordinary worker.
      in_source_tree(worker.tree) { statements(function_body(worker.node), true, worker.node) }
      @frame = parent
      @pattern_bindings = patterns

      # Keep the observation on its own turn. Cancellation after completion
      # must still report this child's unobserved failure at scope release.
      target.exits.each { |pc| @cases[pc] = "t->pc = #{@cases.size}; #{@cases[pc]}" }
      emit("ad_observe_join(r, t, t->v[#{dst}], #{dst}, 1, #{error.width});")
      frame_value(dst, kind)
    end

    private def complete_worker(value : Value, unwind = "") : Nil
      if target = @frame.helper_return
        return complete_helper(target, value, false)
      end
      return complete_worker(value.code, unwind) if value.kind.width == 1
      @cases << "#{pack(value)}#{unwind}ad_finish_value(r, t, buffer, #{value.kind.width});"
    end

    private def complete_worker(value : String, unwind = "") : Nil
      if target = @frame.await_target
        target.exits << @cases.size
        @cases << "#{unwind}t->v[#{target.slot + 1}] = #{value}; ad_finish_await(r, t);"
      else
        @cases << "#{unwind}ad_finish(r, t, #{value});"
      end
    end
  end
end
