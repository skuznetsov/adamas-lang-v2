class IsAPredicateReceiverLayouts
  def local(value)
    value.is_a?(Item)
  end

  def instance_variable
    @value.is_a?(Item)
  end

  def call_result
    value_factory.is_a?(Item)
  end

  def method_call_result
    value.wrapper.is_a?(Item)
  end

  def spaced_receiver(value)
    value .is_a? ( Item )
  end

  def multiline_type(value)
    value.is_a?(
      # The type may be laid out inside the measured parentheses.
      Item
    )
  end
end
