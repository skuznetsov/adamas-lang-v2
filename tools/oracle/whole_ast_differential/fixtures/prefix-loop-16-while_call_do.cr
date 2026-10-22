class PrefixLoopControlsProbe
  def while_call_do(flag)
    while predicate(flag) do
      tick
    end
  end
end
