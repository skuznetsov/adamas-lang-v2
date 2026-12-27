module AdamasV2
  private class SchedulerProgram
    # A candidate is local to one fully checked program. No syntax or
    # effect admission is inferred from the smaller dispatcher.
    private class AwaitElision
      property launches = 0
      property scopes = 0
      getter expanding = Set(String).new
      getter bodies = {} of String => SyntaxNode
      property bindings : Hash(String, Value)?
    end

    private class ElisionFrameFull < Exception
    end

    @elision : AwaitElision?

    # Prove the reachable invocation serial before removing any dispatch.
    # Replay observes every PC, task identity and step, even for a constant.
    private def elide_serial_awaits(body : Array(SyntaxNode), export : SyntaxNode?) : Nil
      return unless @params.all? { |_, kind| kind.int? }
      return if @name == "await" || @workers.has_key?("await")
      plan = AwaitElision.new
      # Each original body fits on its own. Following calls can make the
      # combined expression much deeper than any one source tree.
      depth = ParseBudget.new.max_ast_depth
      return unless body.all? { |node| serial_node?(node, plan, depth, fresh: false) }
      # Even an uncalled worker can enable completion tickets globally.
      # Require the proof to account for every worker in the unit.
      return if plan.launches == 0 || plan.bodies.size != @workers.size

      # The original pass checked every worker, including unused ones.
      # Rebuild only the root. An expanded expression can exceed the
      # caller's 64 words even when both original frames fit separately.
      original = @cases
      @cases = [] of String
      @elision = plan
      begin
        @frame = frame_for(@params, export)
        statements(body, true, export || @tree.resolve(@tree.root))
        @cases = original if @cases.size > original.size
      rescue ElisionFrameFull
        @cases = original
      ensure
        @elision = nil
      end
    end

    # Count the expanded call tree, not distinct definitions. At most 63
    # children plus the root, and at most 64 live lexical scopes. A loop
    # may repeat only launches owned by a scope entered on that iteration.
    # Charging both sides of a branch is deliberately conservative.
    private def serial_node?(node : SyntaxNode, plan : AwaitElision, depth : Int32, fresh : Bool, scalar = false) : Bool
      return false if depth <= 0
      depth -= 1
      case node.kind
      when .var?, .number_literal?
        return true
      when .expressions_paren?
        return node.child_count == 1 && serial_node?(children(node).first, plan, depth, fresh, scalar)
      when .call?
        args = children(node)
        if node.call_form == CallForm::Operator
          return args.all? { |arg| serial_node?(arg, plan, depth, fresh, scalar) }
        end
        return false unless fresh && node.name == "await" && args.size == 1 &&
                            node.call_form.in?(CallForm::ImplicitArguments, CallForm::ParenthesizedDirect)
        return serial_await?(args.first, plan, depth, scalar)
      end
      return false if scalar
      case node.kind
      when .call_with_block?
        header, block = children(node)
        return false unless self.class.scope_call?(header)
        plan.scopes += 1
        return false if plan.scopes > 64
        return children(block).all? { |part| serial_node?(part, plan, depth, fresh: true) }
      when .while?, .until?
        return children(node).all? { |part| serial_node?(part, plan, depth, fresh: false) }
      when .expressions?, .assign?, .op_assign?, .if?, .unless?, .return?, .nop?, .bool_literal?
        return children(node).all? { |part| serial_node?(part, plan, depth, fresh) }
      end
      false
    end

    private def serial_await?(call : SyntaxNode, plan : AwaitElision, depth : Int32, scalar : Bool) : Bool
      return false unless call.kind.call? && call.call_form == CallForm::ParenthesizedDirect &&
                          @tree.adamas_async_worker?(call.name)
      name = call.name.not_nil!
      worker = @workers[name]
      return false if worker.task.failure || !worker.params.all? { |_, kind| kind.int? }
      plan.launches += 1
      return false if plan.launches >= 64
      return false unless children(call).all? { |arg| serial_node?(arg, plan, depth, fresh: true, scalar: scalar) }

      # Repeated calls in arguments are finite. Only a back edge
      # while expanding the body denotes recursion.
      return false unless plan.expanding.add?(name)
      body = function_body(worker.node)
      return false unless body.size == 1
      result = body.first
      scoped = result.kind.call_with_block?
      if scoped
        header, block = children(result)
        return false unless self.class.scope_call?(header)
        plan.scopes += 1
        return false if plan.scopes > 64
        inner = children(block).flat_map { |part| sequence(part) }
        return false unless inner.size == 1
        result = inner.first
      end
      plan.bodies[name] = result
      return false unless serial_node?(result, plan, depth, scoped, scalar: true)
      plan.expanding.delete(name)
      true
    end

    # Operands are evaluated once, left to right, in the caller. A worker
    # can only read its parameters and produce a checked scalar expression.
    # No assignment or suspension can invalidate those words.
    private def inline_await(call : SyntaxNode, plan : AwaitElision) : Value
      name = call.name.not_nil!
      worker = @workers[name]
      values = children(call).map { |arg| expression(arg) }
      saved = plan.bindings
      bindings = {} of String => Value
      worker.params.each_with_index { |(param, _), i| bindings[param] = values[i] }
      plan.bindings = bindings
      value = expression(plan.bodies[name])
      plan.bindings = saved
      value
    end
  end
end
