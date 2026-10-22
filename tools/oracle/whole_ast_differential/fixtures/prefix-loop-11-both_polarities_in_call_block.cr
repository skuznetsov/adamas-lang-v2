class PrefixLoopControlsProbe
  def both_in_block(items, first, second)
    items.each do |item|
      while first
        next
      end
      until second
        next
      end
    end
  end
end
