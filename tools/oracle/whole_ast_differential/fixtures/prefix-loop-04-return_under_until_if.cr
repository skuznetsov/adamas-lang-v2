class PrefixLoopProbe
  def result(stop, choose)
    until stop
      if choose
        return 1
      else
        return 2
      end
    end
  end
end
