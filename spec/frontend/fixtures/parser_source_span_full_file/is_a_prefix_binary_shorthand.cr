class IsAPredicatePrefixAndBinary
  def prefix(value)
    !value.is_a?(Item)
  end

  def binary(value, flag)
    value.is_a?(Item) && flag
  end
end
