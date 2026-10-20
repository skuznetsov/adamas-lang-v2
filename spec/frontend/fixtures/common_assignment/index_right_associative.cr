class ProbeIndexRightAssociative
  def assign(items : Array(Int32), value : Int32) : Int32
    items[0] = items[1] = value
    value
  end
end
