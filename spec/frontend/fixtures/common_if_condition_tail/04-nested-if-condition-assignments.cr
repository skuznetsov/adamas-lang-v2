class NestedIfConditionAssignmentPin
  def run
    if outer = if inner = 1
      inner
    else
      0
    end
      outer
    else
      0
    end
  end
end
