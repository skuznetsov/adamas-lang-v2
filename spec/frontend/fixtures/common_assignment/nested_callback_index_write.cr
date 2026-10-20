class ProbeNestedCallbacks
  def write(items : Array(Int32), keys : Array(Int32), parents : Array(Int32)) : Int32
    items.each do |item|
      keys.each do |index|
        parents[index] = item
      end
    end
    1
  end
end
