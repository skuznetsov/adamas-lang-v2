class PrefixLoopControlsProbe
  def proc_reset(outer)
    while outer
      callback = -> { break; next }
    end
  end
end
