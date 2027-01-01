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

    # Record a use on an exit edge even when the operand is absent (next,
    # break or cancellation). Nested control flow can conservatively add
    # mentions, never erase one. A shadowed outer name stays protected
    # when it will be observed again after the arm.
    private def loan_mentions(node : SyntaxNode, index : Int32, last : Hash(String, Int32), edges : LoanEdges) : Nil
      if node.kind.var?
        last[node.name.not_nil!] = index
      elsif node.kind.next?
        edges.on_next.each { |name| last[name] = index }
      elsif node.kind.break?
        edges.on_break.each { |name| last[name] = index }
      elsif scope_cancel?(node)
        edges.on_cancel.each { |name| last[name] = index }
      end
      node.children.each { |ref| loan_mentions(@tree.resolve(ref), index, last, edges) }
    end

    # A sparse last-statement index avoids copying a live set for every
    # expression. Build it lazily, once per list that has a named loan.
    private def loan_ends(nodes : Array(SyntaxNode), edges : LoanEdges) : Hash(String, Int32)
      last = {} of String => Int32
      nodes.each_with_index { |node, i| loan_mentions(node, i, last, edges) }
      final = nodes.last
      unless final.kind.return? || final.kind.failure_return? || final.kind.break? || final.kind.next? || scope_cancel?(final)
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
