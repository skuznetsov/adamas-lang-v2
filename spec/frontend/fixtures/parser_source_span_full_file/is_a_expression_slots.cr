class IsAPredicateExpressionSlots
  def body_value(value)
    value.is_a?(Item)
  end

  def return_value(value)
    return value.is_a?(Item)
  end

  def call_argument(value)
    consume(value.is_a?(Item))
  end

  def assignment_value(value)
    result = value.is_a?(Item)
    result
  end

  def if_condition(value)
    if value.is_a?(Item)
      true
    else
      false
    end
  end

  def unless_condition(value)
    unless value.is_a?(Item)
      false
    else
      true
    end
  end
end
