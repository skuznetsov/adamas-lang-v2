class MultiAssignIfBodyProbe
  def run(flag)
    if flag
      left, right = 1, 2
    end
    left
    right
  end
end
