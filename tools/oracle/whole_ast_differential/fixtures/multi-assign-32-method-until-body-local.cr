class MultiAssignUntilBodyProbe
  def run(flag)
    until flag
      left, right = 1, 2
    end
    left
    right
  end
end
