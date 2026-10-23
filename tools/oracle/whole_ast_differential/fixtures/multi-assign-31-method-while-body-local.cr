class MultiAssignWhileBodyProbe
  def run(flag)
    while flag
      left, right = 1, 2
    end
    left
    right
  end
end
