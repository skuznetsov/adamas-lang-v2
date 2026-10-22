class PrefixLoopControlsProbe
  def until_variable_do(flag)
    until flag do
      tick
    end
  end
end
