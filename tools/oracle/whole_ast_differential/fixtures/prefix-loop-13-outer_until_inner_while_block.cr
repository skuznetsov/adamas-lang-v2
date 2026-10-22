class PrefixLoopControlsProbe
  def outer_until_inner_while(items, outer, inner)
    until outer
      items.each do |item|
        while inner
          break
          next
        end
      end
    end
  end
end
