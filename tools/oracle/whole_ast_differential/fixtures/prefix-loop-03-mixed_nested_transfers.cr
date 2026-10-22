class PrefixLoopProbe
  def nested(flag_a, flag_b)
    while flag_a
      until flag_b
        break
      end
      next
    end
  end
end
