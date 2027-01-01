module AdamasV2
  private class SchedulerProgram
    # A proof about a sampled Bool, never another runtime evaluation.
    # Copies share the defining occurrence, independent of the old carrier.
    private record LoanPredicate, ref : NodeRef, inputs : Array(String), cost : Int32, inverted : Bool = false

    private def loan_predicate(node : SyntaxNode, values : LoanValues) : LoanPredicate?
      root = node
      inverted = false
      while (root.kind.expressions_paren? || root.kind.not?) && root.child_count == 1
        inverted = !inverted if root.kind.not?
        root = @tree.resolve(root.children.first)
      end
      if root.kind.var? && (original = values.predicate(root.name.not_nil!))
        return original.copy_with(inverted: original.inverted != inverted)
      end
      return unless root.kind.call? || root.kind.and? || root.kind.or? || (root.kind.var? && inverted)
      inputs = [] of String
      return unless cost = loan_predicate_cost(root, values, inputs, 64)
      LoanPredicate.new(root.ref, inputs, cost, inverted)
    end

    # Count both uses of a shared input. A chain of repeated conjunctions
    # otherwise expands exponentially. A write can only remove a link
    # before this predicate is discarded, so the bound cannot grow.
    private def loan_predicate_cost(node : SyntaxNode, values : LoanValues, inputs : Array(String), budget : Int32) : Int32?
      return if budget < 1
      case node.kind
      when .var?
        name = node.name.not_nil!
        inputs << name unless inputs.includes?(name)
        cost = 1 + (values.predicate(name).try(&.cost) || 0)
        return cost <= budget ? cost : nil
      when .bool_literal?, .number_literal?
        return 1
      when .call?
        return unless node.call_form == CallForm::Operator && node.child_count == 2 && LoanOrder.for_operator(node.name)
      when .and?, .or?
        return unless node.child_count == 2
      when .not?, .expressions_paren?
        return unless node.child_count == 1
      else
        return
      end
      cost = 1
      node.children.each do |ref|
        return unless child = loan_predicate_cost(@tree.resolve(ref), values, inputs, budget - cost)
        cost += child
      end
      cost
    end

    private def loan_local_fact(name : String, values : LoanValues) : LoanFact?
      fact = values[name]?
      return fact unless fact.nil?
      return unless test = values.predicate(name)
      # The defining operands' read snapshots belong to the old path.
      truth = loan_truth(@tree.resolve(test.ref), values)
      truth != test.inverted unless truth.nil?
    end

    private def refine_loan_flag(name : String, values : LoanValues, truth : Bool) : Nil
      values[name] = truth
      if test = values.predicate(name)
        refine_loan_test(@tree.resolve(test.ref), values, truth != test.inverted)
      end
    end
  end
end
