class IsAPredicateParenthesizedTypes
  def simple(value)
    value.is_a?(Item)
  end

  def qualified(value)
    value.is_a?(Parent::Item)
  end

  def global_path(value)
    value.is_a?(::Item)
  end

  def generic(value)
    value.is_a?(Array(Item))
  end

  def union(value)
    value.is_a?(Item | Other)
  end

  def nullable(value)
    value.is_a?(Item?)
  end
end
