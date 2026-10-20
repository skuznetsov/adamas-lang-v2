class PlacementProbe
  def sink(value : Int32) : Int32
    value
  end

  def probe(items : Array(Int32), value : Int32) : Int32
    sink(items[0] = value)
  end
end
