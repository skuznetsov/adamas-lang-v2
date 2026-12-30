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
      getter sites = Set(NodeRef).new
      getter typed = Set(String).new
      getter scoped = Set(String).new
      getter omitted = Set(String).new
      property case_limit = Int32::MAX

      def parallel? : Bool
        !sites.empty?
      end
    end

    private class ElisionFallback < Exception
    end

    @private_await = false

    # Prove the reachable invocation serial before removing any dispatch.
    # Replay observes every PC, task identity and step, even for a constant.
    private def elide_serial_awaits(body : Array(SyntaxNode), export : SyntaxNode?) : Nil
      return unless @params.all? { |_, kind| kind.int? }
      return if @name == "await" || worker_scope.has_key?("await")
      plan = AwaitElision.new
      # Each original body fits on its own. Following calls can make the
      # combined expression much deeper than any one source tree.
      depth = ParseBudget.new.max_ast_depth
      return unless body.all? { |node| serial_node?(node, plan, depth, fresh: false) }
      # Even an uncalled worker can enable completion tickets globally.
      # Require the proof to account for every worker in the unit.
      return if plan.launches == 0 || plan.bodies.size != worker_scope.size

      # The original pass checked every worker, including unused ones.
      # Rebuild only the root. An expanded expression can exceed the
      # caller's 64 words even when both original frames fit separately.
      original = @cases
      edges = @local_edges
      @local_edges = {} of Int32 => LocalEdge
      offsets = @profile_offsets
      @profile_offsets = {} of Int32 => Int64 if offsets
      @cases = [] of String
      @elision = plan
      begin
        @frame = frame_for(@params, export)
        statements(body, true, export || @tree.resolve(@tree.root))
        @cases = original if @cases.size > original.size
      rescue ElisionFallback
        @cases = original
      ensure
        if @cases.same?(original)
          @local_edges = edges
          @profile_offsets = offsets
        end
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
      worker = worker_scope[name]
      return false if !worker.task.result_type.int? || worker.task.failure || !worker.params.all? { |_, kind| kind.int? }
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
        plan.scoped << name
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

    # A private child takes its parent's place in the FIFO. Its entry
    # jump always runs before the adjacent parent can do an untimed join.
    # The join parks without waking anyone. With no host or listener scan
    # between turns we may drop that dispatch, but no other turn.
    private def elide_worker_awaits : Nil
      return if @name == "await" || worker_scope.has_key?("await")
      nodes = @tree.nodes
      awaited = Set(NodeRef).new
      calls = {} of NodeRef => String
      independent = false
      nodes.each do |node|
        next unless node.kind.call?
        if node.name == "await" && node.child_count == 1 &&
           node.call_form.in?(CallForm::ImplicitArguments, CallForm::ParenthesizedDirect)
          awaited << node.children.first
        elsif @tree.adamas_async_worker?(node.name) && node.call_form == CallForm::ParenthesizedDirect
          calls[node.ref] = node.name.not_nil!
        elsif node.name == "spawn"
          independent = true
        end
      end
      parallel = independent || calls.any? { |ref, _| !awaited.includes?(ref) }
      return unless parallel || @has_failure

      # The arena is child first. Propagate worker ownership and the
      # remaining depth from each real call site, including spawn blocks.
      plan = AwaitElision.new
      inside = Set(NodeRef).new
      worker_scope.each_value { |worker| inside << worker.node.ref }
      depth = Array.new(nodes.size, ParseBudget.new.max_ast_depth)
      nodes.reverse_each do |node|
        remaining = depth[node.ref.index.to_i] - 1
        worker = inside.includes?(node.ref)
        if node.kind.call_with_block?
          header, block = children(node)
          inside << block.ref if header.name.in?("spawn", "then")
        end
        node.children.each do |ref|
          depth[ref.index.to_i] = remaining
          inside << ref if worker
        end
        next unless remaining > 0 && calls.has_key?(node.ref) && awaited.includes?(node.ref)
        trial = AwaitElision.new
        if worker_scope[calls[node.ref]].task.failure
          next unless typed_await?(node, trial, remaining)
          plan.typed.concat(trial.typed)
          plan.sites.concat(trial.sites)
        elsif parallel && worker && serial_await?(node, trial, remaining, scalar: true)
          plan.sites << node.ref
          plan.bodies.merge!(trial.bodies)
          plan.scoped.concat(trial.scoped)
        end
      end
      return if plan.sites.empty?
      # A stored handle or an unoptimized call still needs its own entry.
      plan.omitted.concat(plan.bodies.keys)
      plan.omitted.concat(plan.typed)
      calls.each { |ref, name| plan.omitted.delete(name) unless plan.sites.includes?(ref) }

      # Rebuild in isolation. Original diagnostics, capability flags and
      # all dispatcher cases survive a failed attempt, including a full
      # caller frame or excessive duplication at shared call sites.
      plan.case_limit = @cases.size + 64
      candidate = SchedulerProgram.new(@tree, false, plan, profile: !@profile_offsets.nil?)
      candidate.lower
      return if candidate.cases.size > plan.case_limit
      @cases = candidate.cases
      @local_edges = candidate.local_edges
      @profile_offsets = candidate.profile_offsets
      @private_await = true
    rescue ElisionFallback
      return
    end

    # Operands are evaluated once, left to right, in the caller. A worker
    # can only read its parameters and produce a checked scalar expression.
    # No assignment or suspension can invalidate those words.
    private def inline_await(call : SyntaxNode, plan : AwaitElision) : Value
      # Stop duplicating shared bodies as soon as the candidate is too large.
      raise ElisionFallback.new if @cases.size >= plan.case_limit
      name = call.name.not_nil!
      worker = worker_scope[name]
      return inline_typed_await(call, worker) if worker.task.failure
      values = children(call).map { |arg| expression(arg) }
      if plan.parallel?
        emit("ad_hold_await(r, t);")
        emit("") # The child's first dispatch is always its entry jump.
        emit("ad_scope_enter(r, t);") if plan.scoped.includes?(name)
      end
      saved = plan.bindings
      bindings = {} of String => Value
      worker.params.each_with_index { |(param, _), i| bindings[param] = values[i] }
      plan.bindings = bindings
      value = expression(plan.bodies[name])
      plan.bindings = saved
      if plan.parallel?
        emit("ad_scope_leave(r, t);") if plan.scoped.includes?(name)
        emit("ad_finish_await(r, t);")
      end
      value
    end
  end
end
