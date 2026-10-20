class ProbeHashDefault
  def build : Hash(Int32, Array(Int32))
    Hash(Int32, Array(Int32)).new do |nodes, key|
      nodes[key] = [] of Int32
    end
  end
end
