class IsAPredicateGroupingAndPostfix
  def parenthesized_receiver(value)
    (value).is_a?(Item)
  end

  def parenthesized_predicate(value)
    (value.is_a?(Item))
  end

  def nil_postfix(value)
    value.is_a?(Item).nil?
  end

  def ordinary_suffix(value)
    value.is_a?(Item).to_s
  end
end
