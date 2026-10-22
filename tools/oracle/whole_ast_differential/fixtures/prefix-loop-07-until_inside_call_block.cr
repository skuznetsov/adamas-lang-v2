class PrefixLoopProbe
  def inside_block(items, stop)
    items.each do |item|
      until stop
        next
      end
    end
  end
end
