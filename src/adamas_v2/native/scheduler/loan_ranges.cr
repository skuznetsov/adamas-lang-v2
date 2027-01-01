module AdamasV2
  private class SchedulerProgram
    private alias LoanScalar = Int32 | Bool
    private alias LoanFact = LoanScalar | LoanRange | LoanExcept

    # A failed equality alone says nothing about a union's current tag.
    private record LoanExcept, value : LoanScalar

    # Closed signed bounds with at most one missing interior point.
    # A second exclusion may forget the first, never a feasible value.
    private record LoanRange, low : Int32 = Int32::MIN, high : Int32 = Int32::MAX, hole : Int32? = nil do
      def excludes?(value : Int32) : Bool
        value < low || value > high || value == hole
      end

      def constrain(op : String, value : Int32) : LoanFact?
        lo, hi, skip = low.to_i64, high.to_i64, hole
        case op
        when "<"  then hi = Math.min(hi, value.to_i64 - 1)
        when "<=" then hi = Math.min(hi, value.to_i64)
        when ">"  then lo = Math.max(lo, value.to_i64 + 1)
        when ">=" then lo = Math.max(lo, value.to_i64)
        when "!=" then skip = value unless excludes?(value)
        end
        lo += 1 if skip == lo
        hi -= 1 if skip == hi
        return if lo > hi
        return lo.to_i32 if lo == hi
        LoanRange.new(lo.to_i32, hi.to_i32, skip && lo < skip < hi ? skip : nil)
      end
    end

    private def loan_bounds(value : LoanFact?) : LoanRange
      case value
      when LoanRange then value
      when Int32     then LoanRange.new(value, value)
      when LoanExcept
        # A missing endpoint changes the extrema used for ordering.
        case skip = value.value.as?(Int32)
        when Int32::MIN then LoanRange.new(low: Int32::MIN + 1)
        when Int32::MAX then LoanRange.new(high: Int32::MAX - 1)
        else                 LoanRange.new(hole: skip)
        end
      else LoanRange.new
      end
    end

    private def loan_equal(a : LoanFact?, b : LoanFact?) : Bool?
      return if a.nil? || b.nil?
      return a == b if a.is_a?(LoanScalar) && b.is_a?(LoanScalar)
      return false if a.is_a?(LoanExcept) && a.value == b
      return false if b.is_a?(LoanExcept) && b.value == a
      return false if a.is_a?(LoanRange) && b.is_a?(Int32) && a.excludes?(b)
      return false if b.is_a?(LoanRange) && a.is_a?(Int32) && b.excludes?(a)
      return false if a.is_a?(LoanRange) && b.is_a?(LoanRange) && (a.high < b.low || b.high < a.low)
    end

    private def loan_relation(node : SyntaxNode, values : LoanValues) : Bool?
      return unless node.call_form == CallForm::Operator && node.child_count == 2
      return unless predicate = LoanOrder.for_operator(node.name)
      return unless a = loan_variable(@tree.resolve(node.children.first))
      return unless b = loan_variable(@tree.resolve(node.children.last))
      values.order(a, b).test(predicate)
    end

    private def loan_comparison(node : SyntaxNode, entry : LoanValues?) : Bool?
      return unless node.call_form == CallForm::Operator && node.child_count == 2
      op = node.name
      return unless op.in?("==", "!=", "<", "<=", ">", ">=")
      relation = entry ? loan_relation(node, entry) : @frame.loan_reads[node.ref]?.as?(Bool)
      return relation unless relation.nil?
      a = loan_fact(@tree.resolve(node.children.first), entry)
      b = loan_fact(@tree.resolve(node.children.last), entry)
      if op.in?("==", "!=")
        equal = loan_equal(a, b)
        return equal.nil? ? nil : equal == (op == "==")
      end
      # Ordered comparisons require Int32 on both sides in lowering.
      left, right = loan_bounds(a), loan_bounds(b)
      left, right = right, left if op.in?(">", ">=")
      if op.in?("<", ">")
        return true if left.high < right.low
        return false if left.low >= right.high
      else
        return true if left.high <= right.low
        return false if left.low > right.high
      end
    end

    private def loan_variable(node : SyntaxNode) : String?
      while node.kind.expressions_paren? && node.child_count == 1
        node = @tree.resolve(node.children.first)
      end
      node.name if node.kind.var?
    end

    private SWAP_LOAN_COMPARISON   = {"<" => ">", "<=" => ">=", ">" => "<", ">=" => "<="}
    private NEGATE_LOAN_COMPARISON = {"<" => ">=", "<=" => ">", ">" => "<=", ">=" => "<", "==" => "!=", "!=" => "=="}

    private def refine_loan_comparison(node : SyntaxNode, values : LoanValues, truth : Bool) : Nil
      return unless node.call_form == CallForm::Operator && node.child_count == 2
      op = node.name
      return unless op && (predicate = LoanOrder.for_operator(op))
      left, right = children(node)
      if (a = loan_variable(left)) && (b = loan_variable(right))
        values.relate(a, b, truth ? predicate : (LoanOrder::All ^ predicate))
      end
      value = loan_fact(right, values)
      unless value.is_a?(LoanScalar)
        value = loan_fact(left, values)
        return unless value.is_a?(LoanScalar)
        left = right
        op = SWAP_LOAN_COMPARISON.fetch(op, op)
      end
      return unless name = loan_variable(left)
      op = NEGATE_LOAN_COMPARISON[op] unless truth
      old = values[name]?
      return if old.is_a?(LoanScalar)
      if value.is_a?(Bool) && op.in?("==", "!=") && values.predicate(name)
        # Only a Boolean result makes disequality imply the opposite bit.
        refine_loan_flag(name, values, op == "==" ? value : !value)
      elsif op == "=="
        values[name] = value
      elsif op == "!=" && !old.is_a?(LoanRange)
        values[name] = LoanExcept.new(value)
      elsif value.is_a?(Int32)
        values[name] = loan_bounds(old).constrain(op, value)
      end
    end

    # Only necessary conditions may enter the selected continuation.
    # The other two Boolean polarities would require a disjunction.
    private def refine_loan_test(node : SyntaxNode, values : LoanValues, truth : Bool) : Nil
      case node.kind
      when .var?
        refine_loan_flag(node.name.not_nil!, values, truth)
      when .expressions_paren?
        refine_loan_test(@tree.resolve(node.children.first), values, truth) if node.child_count == 1
      when .not?
        refine_loan_test(@tree.resolve(node.children.first), values, !truth)
      when .and?, .or?
        if node.kind.and? == truth
          node.children.each { |ref| refine_loan_test(@tree.resolve(ref), values, truth) }
        end
      when .call?
        refine_loan_comparison(node, values, truth)
      end
    end

    private def loan_branch(scan : LoanScan, test : SyntaxNode, truth : Bool) : LoanScan
      return scan unless values = scan.values.try(&.fork)
      refine_loan_test(test, values, truth)
      scan.copy_with(values: values)
    end
  end
end
