class PrefixLoopControlsProbe
  def until_call_do(flag)
    until predicate(flag) do
      tick
    end
  end
end
