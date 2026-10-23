class MultiAssignUnlessBodyProbe
  def run(flag)
    unless flag
      left, right = 1, 2
    end
    left
    right
  end
end
