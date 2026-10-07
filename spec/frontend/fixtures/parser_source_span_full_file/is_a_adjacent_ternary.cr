class IsAPredicateAdjacentTernary
  def predicate_ternary(value)
    value.is_a?(Item) ? true : false
  end

  def ordinary_ternary(flag)
    flag ? true : false
  end
end
