class PlacementProbe
  def probe(items : Array(Int32), value : Int32, other : Int32, ready : Bool) : Int32
    items[0] = ready ? value : other
  end
end
