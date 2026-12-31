module AdamasV2
  private class SchedulerProgram
    # A candidate is local to one fully checked program. No syntax or
    # effect admission is inferred from the smaller dispatcher.
    private class AwaitElision
      property launches = 0
      property scopes = 0
      getter expanding = Set(NodeRef).new
      getter bodies = {} of NodeRef => SyntaxNode
      property bindings : Hash(String, Value)?
      getter sites = Set(NodeRef).new
      getter typed = Set(NodeRef).new
      getter scoped = Set(NodeRef).new
      getter omitted = Set(NodeRef).new
      property case_limit = Int32::MAX
      property blocker : SchedulerAwaitBlocker?

      def parallel? : Bool
        !sites.empty?
      end
    end

    private class ElisionFallback < Exception
      getter blocker : SchedulerAwaitBlocker

      def initialize(code : Symbol, reason : String)
        super(reason)
        @blocker = SchedulerAwaitBlocker.new(code, reason)
      end
    end

    @private_await = false

    # The ordinary lowering records only checked constructors and stored
    # field projections. A channel call may have the same spelling.
    @record_operations = Set(NodeRef).new

    private def elide_awaits(body, export, modules : ProjectSourceOrigins?, synchronous_entry : Bool) : Nil
      trees = modules ? modules.origins.map(&.tree) : [@tree]
      # A private declaration can shadow contextual await in just one file.
      if trees.any? { |tree| callable_named?("await", tree) }
        @shadowed_await = true
        return
      end
      original = @cases
      elide_serial_awaits(body, export)
      if @cases.same?(original) && @has_scope && !@has_io && !@has_timer && !@has_mux
        elide_worker_awaits(trees, modules, synchronous_entry)
      end
    end

    # Prove the reachable invocation serial before removing any dispatch.
    # Replay observes every PC, task identity and step, even for a constant.
    private def elide_serial_awaits(body : Array(SyntaxNode), export : SyntaxNode?) : Nil
      return unless @params.all? { |_, kind| kind.int? }
      plan = AwaitElision.new
      # Each original body fits on its own. Following calls can make the
      # combined expression much deeper than any one source tree.
      depth = ParseBudget.new.max_ast_depth
      return unless body.all? { |node| serial_node?(node, plan, depth, fresh: false) }
      # Even an uncalled worker can enable completion tickets globally.
      # Require the proof to account for every worker in the unit.
      return if plan.launches == 0 || plan.bodies.size != @worker_definitions.size

      # The original pass checked every worker, including unused ones.
      # Rebuild only the root. An expanded expression can exceed the
      # caller's 64 words even when both original frames fit separately.
      original = @cases
      edges = @local_edges
      @local_edges = {} of Int32 => LocalEdge
      offsets = @profile_offsets
      @profile_offsets = {} of Int32 => Int64 if offsets
      @cases = [] of String
      storage, @storage = @storage, RunStorage.new
      facts = @facts
      @facts = LoweringFacts.new(facts.origins) if facts
      @elision = plan
      begin
        @frame = frame_for(@params, export)
        statements(body, true, export || @tree.resolve(@tree.root))
        if @cases.size > original.size
          facts.try(&.rejected(SchedulerAwaitBlocker.new(:DispatcherGrowth, "serial expansion would enlarge the dispatcher")))
          @cases = original
        end
      rescue fallback : ElisionFallback
        facts.try(&.rejected(fallback.blocker))
        @cases = original
      ensure
        if @cases.same?(original)
          @storage = storage
          @facts = facts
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
      when .var?, .number_literal?, .bool_literal?, .path?
        return true
      when .expressions_paren?
        return node.child_count == 1 && serial_node?(children(node).first, plan, depth, fresh, scalar)
      when .call?
        args = children(node)
        if node.call_form == CallForm::Operator || @record_operations.includes?(node.ref)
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
      when .expressions?, .assign?, .op_assign?, .if?, .unless?, .return?, .nop?
        return children(node).all? { |part| serial_node?(part, plan, depth, fresh) }
      end
      false
    end

    private def serial_await?(call : SyntaxNode, plan : AwaitElision, depth : Int32, scalar : Bool) : Bool
      return false unless call.kind.call? && call.call_form == CallForm::ParenthesizedDirect
      worker = worker_scope[call.name]?
      return false unless worker && worker.async?
      result = worker.task.result_type
      return false unless (result.int? || result.plain_record?) && !worker.task.failure
      return false unless worker.params.all? { |_, kind| kind.int? || kind.bool? }
      plan.launches += 1
      return false if plan.launches >= 64
      return false unless children(call).all? { |arg| serial_node?(arg, plan, depth, fresh: true, scalar: scalar) }

      # Repeated calls in arguments are finite. Only a back edge
      # while expanding the body denotes recursion.
      definition = worker.node.ref
      return false unless plan.expanding.add?(definition)
      return false unless in_source_tree(worker.tree) { serial_body?(worker.node, plan, depth, call.ref) }
      plan.expanding.delete(definition)
      true
    end

    private def serial_body?(node : SyntaxNode, plan : AwaitElision, depth : Int32, site : NodeRef) : Bool
      body = function_body(node)
      unless body.size == 1
        @facts.try { |facts| facts.rejections[site] = SchedulerAwaitBlocker.new(:WorkerBody, "serial substitution requires one expression, found #{body.size} statements in #{node.name}", facts.location(node)) }
        return false
      end
      result = body.first
      scoped = result.kind.call_with_block?
      if scoped
        plan.scoped << node.ref
        header, block = children(result)
        return false unless self.class.scope_call?(header)
        plan.scopes += 1
        return false if plan.scopes > 64
        inner = children(block).flat_map { |part| sequence(part) }
        unless inner.size == 1
          @facts.try { |facts| facts.rejections[site] = SchedulerAwaitBlocker.new(:WorkerBody, "serial substitution requires one expression inside the scope of #{node.name}", facts.location(node)) }
          return false
        end
        result = inner.first
      end
      plan.bodies[node.ref] = result
      serial_node?(result, plan, depth, scoped, scalar: true)
    end

    # A private child takes its parent's place in the FIFO. Its entry
    # jump always runs before the adjacent parent can do an untimed join.
    # The join parks without waking anyone. With no host or listener scan
    # between turns we may drop that dispatch, but no other turn.
    private def elide_worker_awaits(trees : Array(SyntaxTree), modules : ProjectSourceOrigins?, synchronous_entry : Bool) : Nil
      awaited = Set(NodeRef).new
      calls = {} of NodeRef => Worker
      independent = false
      trees.each do |tree|
        scope = worker_scope(tree)
        tree.nodes.each do |node|
          next unless node.kind.call?
          if node.name == "await" && node.child_count == 1 &&
             node.call_form.in?(CallForm::ImplicitArguments, CallForm::ParenthesizedDirect)
            awaited << node.children.first
          elsif node.name == "spawn"
            independent = true
          elsif node.call_form == CallForm::ParenthesizedDirect && (worker = scope[node.name]?) && worker.async?
            calls[node.ref] = worker
          end
        end
      end
      parallel = independent || calls.any? { |ref, _| !awaited.includes?(ref) }
      return unless parallel || @has_failure || calls.any? { |_, worker| worker.task.result_type.plain_record? }

      plan = AwaitElision.new
      inside = Set(NodeRef).new
      @worker_definitions.each { |worker| inside << worker.node.ref }
      trees.each do |tree|
        in_source_tree(tree) { select_awaits(plan, calls, awaited, inside, parallel) }
      end
      return if plan.sites.empty?
      # Retain an entry for every materialized call, even in another file.
      plan.omitted.concat(plan.bodies.keys)
      plan.omitted.concat(plan.typed)
      calls.each { |ref, worker| plan.omitted.delete(worker.node.ref) unless plan.sites.includes?(ref) }

      # Rebuild in isolation. Original diagnostics, capability flags and
      # all dispatcher cases survive a failed attempt, including a full
      # caller frame or excessive duplication at shared call sites.
      plan.case_limit = @cases.size + 64
      candidate = SchedulerProgram.new(@tree, false, plan, profile: !@profile_offsets.nil?)
      candidate.facts = @facts.try { |facts| LoweringFacts.new(facts.origins) }
      begin
        candidate.lower(modules, @module_values, synchronous_entry)
        if candidate.cases.size > plan.case_limit
          raise ElisionFallback.new(:CaseLimit, "private expansion exceeds the 64 additional case limit")
        end
      rescue fallback : ElisionFallback
        @facts.try(&.rejected(fallback.blocker, plan.sites))
        return
      end
      # A successful private rebuild can leave other calls materialized.
      # Keep their trial evidence by operand, never by row number.
      if (previous = @facts) && (current = candidate.facts)
        current.details.merge!(previous.details)
        previous.rejections.each { |ref, blocker| current.detail(ref, blocker) }
      end
      @facts = candidate.facts
      @storage = candidate.storage
      @static_arrays = candidate.static_arrays
      @cases = candidate.cases
      @strings = candidate.strings
      @float_spellings = candidate.float_spellings
      @local_edges = candidate.local_edges
      @profile_offsets = candidate.profile_offsets
      @private_await = true
    end

    # Each arena is child first. Depth indices are local to this file,
    # while caller sites and worker declarations include their arena owner.
    private def select_awaits(plan : AwaitElision, calls, awaited, inside, parallel : Bool) : Nil
      nodes = @tree.nodes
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
        task = calls[node.ref].task
        if task.failure || task.result_type.plain_record?
          unless typed_await?(node, trial, remaining)
            if (facts = @facts) && (blocker = trial.blocker)
              facts.detail(node.ref, blocker)
            end
            next
          end
          plan.typed.concat(trial.typed)
          plan.sites.concat(trial.sites)
        elsif parallel && !worker
          @facts.try do |facts|
            facts.detail(node.ref, SchedulerAwaitBlocker.new(:ParallelEntry,
              "with independent launch sites, private scalar substitution is limited to worker bodies"))
          end
        elsif parallel && worker && serial_await?(node, trial, remaining, scalar: true)
          plan.sites << node.ref
          plan.bodies.merge!(trial.bodies)
          plan.scoped.concat(trial.scoped)
        end
      end
    end

    # Operands are evaluated once, left to right, in the caller. A worker
    # with a single expression can substitute its operands directly, even
    # inside another such expression. Other sites use a fresh child frame.
    private def inline_await(call : SyntaxNode, plan : AwaitElision) : Value
      # Stop duplicating shared bodies as soon as the candidate is too large.
      raise ElisionFallback.new(:CaseLimit, "private expansion exceeds the 64 additional case limit") if @cases.size >= plan.case_limit
      worker = worker_scope[call.name]
      definition = worker.node.ref
      # One declaration may also occur inside a substituted expression.
      # Its parameters there belong to the binding map, not a child frame.
      return inline_typed_await(call, worker) if !plan.bindings && plan.typed.includes?(definition)
      values = children(call).map { |arg| expression(arg) }
      if plan.parallel?
        @storage.body.launch(@cases.size)
        emit("ad_hold_await(r, t);")
        emit("") # The child's first dispatch is always its entry jump.
        if plan.scoped.includes?(definition)
          @storage.body.scope(@cases.size)
          emit("ad_scope_enter(r, t);")
        end
      end
      saved = plan.bindings
      bindings = {} of String => Value
      worker.params.each_with_index { |(param, _), i| bindings[param] = values[i] }
      plan.bindings = bindings
      value = in_source_tree(worker.tree) { expression(plan.bodies[definition]) }
      plan.bindings = saved
      if plan.parallel?
        emit("ad_scope_leave(r, t);") if plan.scoped.includes?(definition)
        emit("ad_finish_await(r, t);")
      end
      value
    end
  end
end
