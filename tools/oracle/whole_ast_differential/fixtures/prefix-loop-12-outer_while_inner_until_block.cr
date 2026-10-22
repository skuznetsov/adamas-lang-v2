class PrefixLoopControlsProbe
  def outer_while_inner_until(items, outer, inner)
    while outer
      items.each do |item|
        until inner
          break
          next
        end
      end
    end
  end
end
