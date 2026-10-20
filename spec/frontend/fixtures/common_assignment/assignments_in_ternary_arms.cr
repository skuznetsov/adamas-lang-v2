class PlacementProbe
  def probe(items : Array(Int32), value : Int32, ready : Bool) : Int32
    ready ? items[0] = value : items[1] = value
  end
end
