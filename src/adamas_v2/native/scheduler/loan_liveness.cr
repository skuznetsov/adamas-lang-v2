require "./loan_values"

module AdamasV2
  private class SchedulerProgram
    # Continuations contain only names of loans already in scope. A
    # statement list refines its normal successor independently in each
    # arm. A loop and a scope also supply their non-local jump targets.
    private record LoanEdges, after = [] of String, on_break = [] of String,
      on_next = [] of String, on_cancel = [] of String

    private class Frame
      property loan_edges = LoanEdges.new
      property named_loans = {} of String => Array(Int32)

      # Anonymous consumers (including an iterator cursor) and helper
      # inputs stay pinned even if all source-level names become dead.
      property? pinned_pool = false
      property pinned_slots = Set(Int32).new

      def borrowed? : Bool
        pinned_pool? || !pinned_slots.empty? || !named_loans.empty?
      end

      def borrowed_slot?(slot : Int32) : Bool
        pinned_slots.includes?(slot) || named_loans.any? { |_, slots| slots.includes?(slot) }
      end

      def borrowed_pool? : Bool
        pinned_pool? || named_loans.any? { |_, slots| slots.empty? }
      end
    end

    private def scope_cancel?(node : SyntaxNode) : Bool
      return false unless node.kind.call? && node.name == "cancel" && node.child_count == 1 &&
                          node.call_form.in?(CallForm::Receiver, CallForm::ReceiverParenthesized)
      base = @tree.resolve(node.children.first)
      base.kind.call? && base.name == "scope" && base.child_count == 0 && base.call_form == CallForm::Implicit
    end

    private NO_LOANS = [] of String

    # The only transfers a containing statement can turn back into
    # fallthrough are a loop break and a task scope cancellation.
    # Return, failure and next have no such local continuation.
    @[Flags]
    private enum LoanFlow
      Fallthrough
      LoopBreak
      Cancel
    end

    private record LoanScan, index : Int32, last : Hash(String, Int32),
      edges : LoanEdges, shadowed : Array(String), values : LoanValues? = nil

    include MatchPatternBindings

    private def node_for(ref : NodeRef) : SyntaxNode
      @tree.resolve(ref)
    end

    # A bare ok, error or cancelled binds a name on a scalar or enum,
    # but can be a tag on a task result. Only trust types visible here.
    private def plain_loan_subject?(subject : SyntaxNode, shadowed : Array(String)) : Bool
      case subject.kind
      when .number_literal?, .bool_literal?, .variant_application?, .path?
        true
      when .var?
        name = subject.name.not_nil!
        return false if shadowed.includes?(name)
        return false unless binding = @frame.locals[name]?
        kind = binding.kind
        kind.int? || kind.bool? || (!kind.variants.empty? && !kind.settled? && kind.outcome.nil?)
      when .expressions_paren?
        subject.child_count == 1 && plain_loan_subject?(@tree.resolve(subject.children.first), shadowed)
      else
        false
      end
    end

    private def loan_arm_shadows(patterns : Array(SyntaxNode), shadowed : Array(String), plain : Bool) : Array(String)
      names = shadowed.dup
      patterns.each do |pattern|
        next if !plain && pattern.child_count == 0 && pattern.name.in?("ok", "error", "cancelled")
        each_match_pattern_leaf(pattern) do |_, name|
          names << name if name
        end
      end
      names
    end

    # Unknown tests retain both paths. Even a known result can have
    # evaluated operands. The use walk below records them separately.
    private def loan_truth(node : SyntaxNode, entry : LoanValues? = nil) : Bool?
      case node.kind
      when .var?
        value = loan_fact(node, entry)
        # Direct condition operands must be Bool. A comparison with
        # true or false, in contrast, can also test a tagged union.
        if value.is_a?(LoanExcept) && value.value.is_a?(Bool)
          !value.value
        else
          value.as?(Bool)
        end
      when .call?
        loan_comparison(node, entry)
      when .bool_literal?
        node.value == "true"
      when .expressions_paren?
        loan_truth(@tree.resolve(node.children.first), entry) if node.child_count == 1
      when .not?
        value = loan_truth(@tree.resolve(node.children.first), entry)
        !value unless value.nil?
      when .and?, .or?
        shortcut = node.kind.or?
        left = loan_truth(@tree.resolve(node.children.first), entry)
        return shortcut if left == shortcut
        right = loan_truth(@tree.resolve(node.children.last), entry)
        return shortcut if right == shortcut
        right unless left.nil?
      end
    end

    private def loan_fact(node : SyntaxNode, entry : LoanValues? = nil) : LoanFact?
      case node.kind
      when .var?
        entry ? loan_local_fact(node.name.not_nil!, entry) : @frame.loan_reads[node.ref]?
      when .number_literal?
        node.integer_literal.try(&.int32_value)
      when .expressions_paren?
        loan_fact(@tree.resolve(node.children.first), entry) if node.child_count == 1
      else
        loan_truth(node, entry)
      end
    end

    # An unfamiliar pattern keeps both the arm and fallback reachable.
    private def loan_pattern_match(value : LoanFact?, patterns : Array(SyntaxNode)) : Bool?
      return if value.nil?
      unknown = false
      patterns.each do |pattern|
        return true if pattern.kind.wildcard_pattern? || pattern.kind.var?
        equal = loan_equal(value, loan_fact(pattern))
        return true if equal
        unknown = true if equal.nil?
      end
      false unless unknown
    end

    private def loan_match_mentions(node : SyntaxNode, scan : LoanScan) : LoanFlow
      subject = @tree.resolve(node.children.first)
      loan_mentions(subject, scan)
      value = loan_fact(subject)
      # The value walk can start inside a nested scope. Its current
      # locals need not be the subject's bindings.
      plain = scan.values.nil? && plain_loan_subject?(subject, scan.shadowed)
      flow = LoanFlow::None
      join = scan.values.try { |values| LoanJoin.new(values) }
      node.children.skip(1).each do |ref|
        arm = @tree.resolve(ref)
        inner = scan.copy_with(values: scan.values.try(&.fork))
        unless arm.kind.when_arm?
          flow |= loan_arm_exit(arm, inner, join)
          next
        end
        header, body = children(arm)
        patterns = children(header)
        guard = header.value == "guard" ? patterns.pop? : nil
        matched = loan_pattern_match(value, patterns)
        next if matched == false
        bound = loan_arm_shadows(patterns, NO_LOANS, plain)
        inner = inner.copy_with(shadowed: scan.shadowed + bound)
        masked = NO_LOANS
        if values = inner.values
          if patterns.size == 1 && (name = loan_variable(subject))
            literal = loan_fact(patterns.first)
            if literal.is_a?(Bool)
              refine_loan_flag(name, values, literal)
            elsif literal.is_a?(Int32)
              values[name] = literal
            end
          end
          masked = loan_arm_shadows(patterns, NO_LOANS, true)
          masked.each { |name| values.forget(name) }
        end
        loan_mentions(guard, inner) if guard
        passes = guard ? loan_truth(guard) : true
        next if passes == false
        refine_loan_test(guard, values, true) if guard && values
        flow |= loan_arm_exit(body, inner, join, bound, masked)
        break if matched && passes
      end
      join.try &.finish
      # Lowering checks exhaustiveness, including guard failure.
      flow
    end

    private def loan_block_mentions(node : SyntaxNode, scan : LoanScan) : LoanFlow
      header, body = children(node)
      loop_test = node.kind.while? || node.kind.until?
      repeats = loop_test || listen_call?(header) || self.class.each_call?(header) || awaited_record_call(header)
      if repeats && (values = scan.values)
        # A zero-trip proof uses the entry state exactly once. Otherwise
        # even the header must be correct on every subsequent iteration.
        skipped = loop_test && loan_truth(header, values) == node.kind.until?
        forget_loan_writes(body, values) unless skipped
      end
      # The contextual selector in "on message do" can be a Var. A
      # loop test named on(message) still evaluates its argument.
      unless node.kind.call_with_block? && listener_call?(header, "on") &&
             header.child_count == 1 && message_selector?(@tree.resolve(header.children.first))
        loan_mentions(header, scan)
      end
      if repeats
        # Lowering installs local targets when it indexes the body.
        # A listener or iterator can drain without delivering an item.
        enters = loan_truth(header) if loop_test
        enters = !enters if node.kind.until? && !enters.nil?
        return LoanFlow::Fallthrough if enters == false
        edges = scan.edges.copy_with(on_break: NO_LOANS, on_next: NO_LOANS)
        inner = scan.copy_with(edges: edges, values: scan.values.try(&.fork))
        if loop_test && (body_values = inner.values)
          refine_loan_test(header, body_values, node.kind.while?)
        end
        body_flow = loan_mentions(body, inner)
        flow = body_flow & LoanFlow::Cancel
        flow |= LoanFlow::Fallthrough if enters.nil? || body_flow.includes?(LoanFlow::LoopBreak)
        flow
      elsif task_scope_call?(header)
        edges = scan.edges.copy_with(on_cancel: NO_LOANS)
        inner = scan.copy_with(edges: edges, values: scan.values.try(&.fork))
        flow = loan_mentions(body, inner)
        if flow.includes?(LoanFlow::Cancel)
          scan.values.try { |values| forget_loan_writes(body, values) }
          flow |= LoanFlow::Fallthrough
        elsif (outer = scan.values) && (normal = inner.values)
          outer.project(normal)
        end
        flow & ~LoanFlow::Cancel
      else
        # A child return cannot terminate its parent. Sibling on arms
        # are alternate deliveries, even if the first always exits.
        values = scan.values.try(&.fork) if listener_call?(header, "on")
        LoanFlow::Fallthrough | loan_mentions(body, scan.copy_with(values: values))
      end
    end

    private def loan_mentions(node : SyntaxNode, scan : LoanScan) : LoanFlow
      case node.kind
      when .while?, .until?, .call_with_block?
        return loan_block_mentions(node, scan)
      when .case?
        return loan_match_mentions(node, scan) if node.value == "match"
      when .if?, .unless?
        test, yes, no = children(node)
        loan_mentions(test, scan)
        truth = loan_truth(test)
        join = scan.values.try { |values| LoanJoin.new(values) }
        flow = LoanFlow::None
        yes, no = no, yes if node.kind.unless?
        unless truth == false
          flow |= loan_arm_exit(yes, loan_branch(scan, test, true), join)
        end
        unless truth == true
          flow |= loan_arm_exit(no, loan_branch(scan, test, false), join)
        end
        join.try &.finish
        return flow
      when .and?, .or?
        left, right = children(node)
        loan_mentions(left, scan)
        loan_mentions(right, loan_branch(scan, left, node.kind.and?)) unless loan_truth(left) == node.kind.or?
        return LoanFlow::Fallthrough
      when .expressions?, .block?, .when_body?, .else_arm?
        if node.kind.block? && !node.block_parameters.empty?
          bound = node.block_parameters.reject(&.discard?).map(&.name)
          scan.values.try { |values| bound.each { |name| values.forget(name) } }
          scan = scan.copy_with(shadowed: scan.shadowed + bound)
        end
        flow = LoanFlow::Fallthrough
        node.children.each do |ref|
          break unless flow.includes?(LoanFlow::Fallthrough)
          flow = (flow & ~LoanFlow::Fallthrough) | loan_mentions(@tree.resolve(ref), scan)
        end
        return flow
      when .var?
        name = node.name.not_nil!
        scan.last[name] = scan.index unless scan.shadowed.includes?(name)
        if values = scan.values
          # Parameters first seen in a test also participate in its join.
          values[name] = nil unless values.has_key?(name)
          value = loan_local_fact(name, values)
          @frame.loan_reads[node.ref] = value unless value.nil?
        end
      when .next?
        # Jumps use the destination bindings even when hidden here.
        scan.edges.on_next.each { |name| scan.last[name] = scan.index }
        return LoanFlow::None
      when .break?
        scan.edges.on_break.each { |name| scan.last[name] = scan.index }
        return LoanFlow::LoopBreak
      end
      if scope_cancel?(node)
        scan.edges.on_cancel.each { |name| scan.last[name] = scan.index }
        return LoanFlow::Cancel
      end
      # Operands are consumed before the transfer. Wrappers such as
      # position = try await ... must carry outward cancellations.
      flow = LoanFlow::Fallthrough
      node.children.each { |ref| flow |= loan_mentions(@tree.resolve(ref), scan) }
      if values = scan.values
        if node.kind.call?
          result = loan_relation(node, values)
          @frame.loan_reads[node.ref] = result unless result.nil?
        elsif node.kind.assign? || node.kind.op_assign?
          target, rhs = children(node)
          if target.kind.var?
            value = loan_fact(rhs) if node.kind.assign?
            source = loan_variable(rhs) if node.kind.assign?
            test = loan_predicate(rhs, values) if node.kind.assign?
            values.assign(target.name.not_nil!, value, source, test)
          end
        end
      end
      node.kind.return? || node.kind.failure_return? ? LoanFlow::None : flow
    end

    # A sparse last-statement index avoids copying a live set for every
    # expression. Build it lazily, once per list that has a named loan.
    private def loan_ends(nodes : Array(SyntaxNode), edges : LoanEdges) : Hash(String, Int32)
      if root = @frame.loan_root
        @frame.loan_root = nil
        index_loan_values(root)
      end
      last = {} of String => Int32
      # Re-indexing an arm starts inside its already resolved bindings.
      # Loans require fresh locals, so none can rebind a pattern name.
      shadowed = @pattern_bindings.flat_map(&.to_a)
      nodes.each_with_index do |node, i|
        flow = loan_mentions(node, LoanScan.new(i, last, edges, shadowed))
        return last unless flow.includes?(LoanFlow::Fallthrough)
      end
      edges.after.each { |name| last[name] = nodes.size }
      last
    end

    private def enter_loan_statement(last : Hash(String, Int32), index : Int32, edges : LoanEdges) : Nil
      # Keep the whole consumer, including all later operands and any
      # suspension. Never subtract a slot shared by two independent loans.
      live = @frame.named_loans
      live.reject! { |name, _| (last[name]? || -1) < index }
      @frame.loan_edges = edges.copy_with(after: live.keys.select { |name| last[name] > index })
    end
  end
end
