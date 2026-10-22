class PrefixLoopProbe
  def missing(flag)
    until flag
      tick
  end
end
