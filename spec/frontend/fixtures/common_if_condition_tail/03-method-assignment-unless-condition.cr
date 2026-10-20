class UnlessConditionAssignmentPin
  def run
    unless local = 1
      local
    else
      0
    end
  end
end
