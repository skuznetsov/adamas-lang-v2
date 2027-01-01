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

    # A nested statement occupies one index. Its own reads and the uses
    # after it already cover its local head and exit. Only jumps leaving
    # that statement can add an enclosing target here. Lowering installs
    # the actual targets again when indexing the body as a separate list.
    private def nested_loan_edges(node : SyntaxNode, header : SyntaxNode, edges : LoanEdges) : LoanEdges
      if node.kind.while? || node.kind.until? || listen_call?(header) ||
         self.class.each_call?(header) || awaited_record_call(header)
        # Every admitted receiver.each block is a byte or CSV loop.
        edges.copy_with(on_break: NO_LOANS, on_next: NO_LOANS)
      elsif task_scope_call?(header)
        edges.copy_with(on_cancel: NO_LOANS)
      else
        edges
      end
    end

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

    private def loan_match_mentions(node : SyntaxNode, index : Int32, last : Hash(String, Int32),
                                    edges : LoanEdges, shadowed : Array(String)) : Nil
      subject = @tree.resolve(node.children.first)
      loan_mentions(subject, index, last, edges, shadowed)
      plain = plain_loan_subject?(subject, shadowed)
      node.children.skip(1).each do |ref|
        arm = @tree.resolve(ref)
        unless arm.kind.when_arm?
          loan_mentions(arm, index, last, edges, shadowed)
          next
        end
        header, body = children(arm)
        patterns = children(header)
        guard = patterns.pop? if header.value == "guard"
        names = loan_arm_shadows(patterns, shadowed, plain)
        loan_mentions(guard, index, last, edges, names) if guard
        loan_mentions(body, index, last, edges, names)
      end
    end

    private def loan_mentions(node : SyntaxNode, index : Int32, last : Hash(String, Int32),
                              edges : LoanEdges, shadowed : Array(String)) : Nil
      if node.kind.while? || node.kind.until? || node.kind.call_with_block?
        header, body = children(node)
        # The contextual selector in "on message do" can be a Var in
        # the tree. Other headers still evaluate their operands outside
        # the parameter scope, including a loop test named on(message).
        unless node.kind.call_with_block? && listener_call?(header, "on") &&
               header.child_count == 1 && message_selector?(@tree.resolve(header.children.first))
          loan_mentions(header, index, last, edges, shadowed)
        end
        loan_mentions(body, index, last, nested_loan_edges(node, header, edges), shadowed)
        return
      elsif node.kind.case? && node.value == "match"
        return loan_match_mentions(node, index, last, edges, shadowed)
      elsif node.kind.block? && !node.block_parameters.empty?
        shadowed = shadowed + node.block_parameters.reject(&.discard?).map(&.name)
      elsif node.kind.var?
        name = node.name.not_nil!
        last[name] = index unless shadowed.includes?(name)
      elsif node.kind.next?
        # All jump targets refer to bindings at their destination, even
        # when those names are hidden at the jump site.
        edges.on_next.each { |name| last[name] = index }
      elsif node.kind.break?
        edges.on_break.each { |name| last[name] = index }
      elsif scope_cancel?(node)
        edges.on_cancel.each { |name| last[name] = index }
      end
      node.children.each { |ref| loan_mentions(@tree.resolve(ref), index, last, edges, shadowed) }
    end

    # A cancellation can bypass the final statement from any earlier
    # branch, including a loop or handler. Only another task scope
    # catches it before it reaches this scope's normal successor.
    private def cancels_loan_scope?(node : SyntaxNode) : Bool
      return true if scope_cancel?(node)
      return false if node.kind.call_with_block? && task_scope_call?(@tree.resolve(node.children.first))
      node.children.any? { |ref| cancels_loan_scope?(@tree.resolve(ref)) }
    end

    # A loop body has no implicit backedge when every arm transfers
    # control. Keep indexing the explicit jumps and all their operands.
    # Accepted matches are exhaustive, including the guard-failure path.
    private def loan_list_exit?(node : SyntaxNode) : Bool
      case node.kind
      when .return?, .failure_return?, .break?, .next?
        true
      when .expressions?, .when_arm?, .when_body?, .else_arm?, .block?
        node.child_count > 0 && loan_list_exit?(@tree.resolve(node.children.last))
      when .call_with_block?
        header, body = children(node)
        task_scope_call?(header) && loan_list_exit?(body) && !cancels_loan_scope?(body)
      when .if?, .unless?
        _, yes, no = children(node)
        loan_list_exit?(yes) && loan_list_exit?(no)
      when .case?
        node.value == "match" && node.children[1..].all? { |arm| loan_list_exit?(@tree.resolve(arm)) }
      else
        scope_cancel?(node)
      end
    end

    # A sparse last-statement index avoids copying a live set for every
    # expression. Build it lazily, once per list that has a named loan.
    private def loan_ends(nodes : Array(SyntaxNode), edges : LoanEdges) : Hash(String, Int32)
      last = {} of String => Int32
      # Re-indexing an arm starts inside its already resolved bindings.
      # Loans require fresh locals, so none can rebind a pattern name.
      shadowed = @pattern_bindings.flat_map(&.to_a)
      nodes.each_with_index { |node, i| loan_mentions(node, i, last, edges, shadowed) }
      unless loan_list_exit?(nodes.last)
        edges.after.each { |name| last[name] = nodes.size }
      end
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
