class MultiAssignNestedIfWhileBodyProbe
  def run(flag)
    if flag
      while flag
        left, right = 1, 2
      end
    end
    left
    right
  end
end
