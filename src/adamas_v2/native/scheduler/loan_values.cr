require "./loan_ranges"
require "./loan_relations"
require "./loan_predicates"

module AdamasV2
  private class SchedulerProgram
    private class Frame
      property loan_root : Array(SyntaxNode)?
      getter(loan_reads) { {} of NodeRef => LoanFact }
    end

    # Run the same control-flow walk once from task entry on first demand.
    # List indexing can start inside a match or loop long after assignment.
    # Save the value at each read, never the final value of its spelling.
    private def index_loan_values(nodes : Array(SyntaxNode)) : Nil
      scan = LoanScan.new(0, {} of String => Int32, LoanEdges.new, NO_LOANS, LoanValues.new)
      nodes.each do |node|
        break unless loan_mentions(node, scan).includes?(LoanFlow::Fallthrough)
      end
    end

    # Only bindings visible before a branch can escape it. A nil value
    # denotes an existing local whose current value is unknown.
    private class LoanJoin
      @common : LoanValues?

      def initialize(@outer : LoanValues)
      end

      def add(values : LoanValues, restored : Array(String)) : Nil
        restored.each { |name| values[name] = @outer[name]? }
        if common = @common
          @outer.each_key { |name| common[name] = merge(common[name]?, values[name]?) }
          common.merge_relations(values)
        else
          @common = values
        end
      end

      # Keep the smallest interval covering both continuations. In
      # particular, a nested split need not erase its enclosing bound.
      private def merge(a : LoanFact?, b : LoanFact?) : LoanFact?
        return a if a == b
        return unless a.is_a?(Int32 | LoanRange) && b.is_a?(Int32 | LoanRange)
        lo = Math.min(a.is_a?(Int32) ? a : a.low, b.is_a?(Int32) ? b : b.low)
        hi = Math.max(a.is_a?(Int32) ? a : a.high, b.is_a?(Int32) ? b : b.high)
        LoanRange.new(lo, hi)
      end

      def finish : Nil
        return unless common = @common
        @outer.project(common)
      end
    end

    private def loan_arm_exit(node : SyntaxNode, scan : LoanScan, join : LoanJoin?, restored = NO_LOANS, masked = NO_LOANS) : LoanFlow
      flow = loan_mentions(node, scan)
      if join && flow.includes?(LoanFlow::Fallthrough) && (values = scan.values)
        # A possible binder may also be an outcome tag. Neither its
        # refined inner value nor the old outer value is safe to export.
        masked.each { |name| values.forget(name) }
        join.add(values, restored)
      end
      flow
    end

    # Invalidate *before* visiting a repeated test or any handler.
    # Looking only at reachable writes under the initial values is circular.
    # A cancelled scope can also skip an arbitrary suffix of its writes.
    private def forget_loan_writes(node : SyntaxNode, values : LoanValues) : Nil
      if node.kind.assign? || node.kind.op_assign?
        target = @tree.resolve(node.children.first)
        if target.kind.var? && (name = target.name) && values.has_key?(name)
          values.forget(name)
        end
      end
      node.children.each { |ref| forget_loan_writes(@tree.resolve(ref), values) }
    end
  end
end
