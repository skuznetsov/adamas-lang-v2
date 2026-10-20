class PlacementProbe
  def probe(items : Array(Int32), value : Int32, ready : Bool) : Bool
    ready || items[0] = value
  end
end
