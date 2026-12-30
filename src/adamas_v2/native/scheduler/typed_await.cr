module AdamasV2
  private class SchedulerProgram
    # Keep the first failing node across nested worker and module boundaries.
    # Diagnosing a rejected trial must never grant eligibility to a caller.
    private def reject_typed_await(plan : AwaitElision, node : SyntaxNode, code : Symbol, reason : String) : Bool
      if facts = @facts
        plan.blocker ||= SchedulerAwaitBlocker.new(code, reason, facts.location(node))
      end
      false
    end

    # The original pass has already checked every pattern, argument and
    # failure domain. Prove separately that the child cannot expose its
    # identity, start independent work or suspend outside this chain.
    private def typed_await?(call : SyntaxNode, plan : AwaitElision, depth : Int32) : Bool
      return reject_typed_await(plan, call, :ExpansionDepth, "typed expansion exceeds the depth budget") unless depth > 0
      return reject_typed_await(plan, call, :IndirectOperand, "the nested await operand is not a direct worker call") unless call.kind.call? && call.call_form == CallForm::ParenthesizedDirect
      worker = worker_scope[call.name]?
      return reject_typed_await(plan, call, :IndirectOperand, "the nested call is not an async worker") unless worker && worker.async?
      result = worker.task.result_type
      return reject_typed_await(plan, call, :TypedResult, "this result and failure shape has no private typed lowering") unless result.plain_record? || (result.int? && worker.task.failure)
      return reject_typed_await(plan, call, :TypedArguments, "private typed calls require integer or boolean parameters") unless worker.params.all? { |_, kind| kind.int? || kind.bool? }
      plan.launches += 1
      return reject_typed_await(plan, call, :LaunchLimit, "typed expansion would exceed 63 child launches") if plan.launches >= 64
      return false unless children(call).all? { |arg| typed_node?(arg, plan, depth - 1) }
      definition = worker.node.ref
      return reject_typed_await(plan, call, :RecursiveChain, "a worker is already active in this expansion") unless plan.expanding.add?(definition)
      in_source_tree(worker.tree) do
        return false unless function_body(worker.node).all? { |part| typed_node?(part, plan, depth - 1) }
      end
      plan.expanding.delete(definition)
      plan.typed << definition
      plan.sites << call.ref
      true
    end

    private def typed_node?(node : SyntaxNode, plan : AwaitElision, depth : Int32) : Bool
      return reject_typed_await(plan, node, :ExpansionDepth, "typed expansion exceeds the depth budget") if depth <= 0
      depth -= 1
      case node.kind
      when .var?, .number_literal?, .bool_literal?, .nop?, .path?
        return true
      when .call?
        args = children(node)
        if node.call_form == CallForm::Operator || @record_operations.includes?(node.ref)
          return args.all? { |arg| typed_node?(arg, plan, depth) }
        end
        unless node.name == "await" && args.size == 1 &&
               node.call_form.in?(CallForm::ImplicitArguments, CallForm::ParenthesizedDirect)
          return reject_typed_await(plan, node, :TypedOperation, "the call to #{node.name} is outside the private typed subset")
        end
        return typed_await?(args.first, plan, depth)
      when .call_with_block?
        header, block = children(node)
        return reject_typed_await(plan, node, :TypedOperation, "only a lexical scope block can be expanded here") unless self.class.scope_call?(header)
        plan.scopes += 1
        return reject_typed_await(plan, node, :ScopeLimit, "typed expansion would exceed 64 scopes") if plan.scopes > 64
        return children(block).all? { |part| typed_node?(part, plan, depth) }
      when .when_header?
        # Only the guard is an expression. Pattern constructors bind names.
        return node.value != "guard" || typed_node?(children(node).last, plan, depth)
      when .expressions?, .expressions_paren?, .assign?, .op_assign?, .return?, .if?, .unless?,
           .failure_return?, .variant_application?, .try_propagation?, .case?, .when_arm?,
           .when_body?, .else_arm?, .not?, .and?, .or?
        return children(node).all? { |part| typed_node?(part, plan, depth) }
      end
      reject_typed_await(plan, node, :TypedOperation, "#{node.kind} is outside the private typed subset")
    end

    # Allocate only the outcome in the caller. The child's temporary slots
    # start above it and can be reused after observation. A fresh frame keeps
    # lexical unwinding, parameter writes and pattern names local to the child.
    private def inline_typed_await(call : SyntaxNode, worker : Worker) : Value
      values = children(call).map_with_index { |arg, i| typed_value(arg, worker.params[i][1]) }
      success = worker.task.result_type
      error = worker.task.failure
      kind = error ? outcome_type(error, success) : success
      dst = allocate(call, kind)
      target = AwaitTarget.new(dst, [] of Int32)
      parent = @frame
      patterns = @pattern_bindings
      @pattern_bindings = [] of Set(String)
      @frame = Frame.new(slots: parent.slots)
      @frame.typed_result = true
      @frame.result_type = success
      @frame.failure = error
      @frame.await_target = target
      setup = worker.params.map_with_index do |(name, type), i|
        slot = allocate(call, type)
        @frame.locals[name] = Local.new(slot, type)
        assign_value(slot, values[i])
      end
      @storage.body.launch(@cases.size)
      hold = error ? "ad_hold_typed_await(r, t, #{dst});" : "ad_hold_await(r, t);"
      emit("#{hold} #{setup.join(" ")}")
      emit("") # Child entry jump, as for an ordinary worker.
      in_source_tree(worker.tree) { statements(function_body(worker.node), true, worker.node) }
      @frame = parent
      @pattern_bindings = patterns

      # Keep the observation on its own turn. Cancellation after completion
      # must still report this child's unobserved failure at scope release.
      target.exits.each { |pc| @cases[pc] = "t->pc = #{@cases.size}; #{@cases[pc]}" }
      emit("ad_observe_join(r, t, t->v[#{dst}], #{dst}, #{success.width}, #{error.width});") if error
      frame_value(dst, kind)
    end

    private def complete_worker(value : Value | String, unwind = "") : Nil
      value = Value.new(value, Kind::Int) if value.is_a?(String)
      if target = @frame.helper_return
        return complete_helper(target, value, false)
      end
      if target = @frame.await_target
        # The first word of a fallible outcome still holds the private ID.
        # Snapshot the whole value in this completion turn before scratch
        # is reused. Infallible calls resume directly at the continuation.
        dst = target.slot + (@frame.failure ? 1 : 0)
        target.exits << @cases.size
        @cases << "#{unwind}#{assign_value(dst, value)} ad_finish_await(r, t);"
      elsif value.kind.width == 1
        @cases << "#{unwind}ad_finish(r, t, #{value.code});"
      else
        @cases << "#{pack(value)}#{unwind}ad_finish_value(r, t, buffer, #{value.kind.width});"
      end
    end
  end
end
