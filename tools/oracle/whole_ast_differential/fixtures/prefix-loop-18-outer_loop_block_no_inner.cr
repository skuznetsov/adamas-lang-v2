class PrefixLoopControlsProbe
  def block_reset(outer, items)
    while outer
      items.each do |item|
        break
        next
      end
    end
  end
end
