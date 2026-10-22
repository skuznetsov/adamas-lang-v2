class PrefixLoopConditionAssignmentProbe
  def while_condition : Bool
    while selected = false
      selected
    end
    selected
  end
  def until_condition : Bool
    until selected = false
      selected
    end
    selected
  end
end
