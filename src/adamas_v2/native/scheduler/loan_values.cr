module AdamasV2
  private class SchedulerProgram
    private alias LoanScalar = Int32 | Bool
    private alias LoanValues = Hash(String, LoanScalar?)

    private class Frame
      property loan_root : Array(SyntaxNode)?
      getter(loan_reads) { {} of NodeRef => LoanScalar }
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
          @outer.each_key { |name| common[name] = nil unless common[name]? == values[name]? }
        else
          @common = values
        end
      end

      def finish : Nil
        return unless common = @common
        @outer.each_key { |name| @outer[name] = common[name]? }
      end
    end

    private def loan_arm_exit(node : SyntaxNode, scan : LoanScan, join : LoanJoin?, restored = NO_LOANS) : LoanFlow
      flow = loan_mentions(node, scan)
      if join && flow.includes?(LoanFlow::Fallthrough) && (values = scan.values)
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
          values[name] = nil
        end
      end
      node.children.each { |ref| forget_loan_writes(@tree.resolve(ref), values) }
    end

    private def loan_comparison(node : SyntaxNode, entry : LoanValues?) : Bool?
      return unless node.call_form == CallForm::Operator && node.child_count == 2 &&
                    node.name.in?("==", "!=", "<", "<=", ">", ">=")
      a = loan_scalar(@tree.resolve(node.children.first), entry)
      b = loan_scalar(@tree.resolve(node.children.last), entry)
      return if a.nil? || b.nil?
      return a == b if node.name == "=="
      return a != b if node.name == "!="
      return unless a.is_a?(Int32) && b.is_a?(Int32)
      case node.name
      when "<"  then a < b
      when "<=" then a <= b
      when ">"  then a > b
      when ">=" then a >= b
      end
    end
  end
end
