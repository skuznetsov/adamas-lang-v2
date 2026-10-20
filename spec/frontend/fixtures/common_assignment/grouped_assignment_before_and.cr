class PlacementProbe
  def probe(items : Array(Int32), value : Int32, ready : Bool) : Bool
    (items[0] = value) && ready
  end
end
