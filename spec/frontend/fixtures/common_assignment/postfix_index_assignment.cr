class ProbePostfix
  def write(items : Array(Int32), value : Int32, ready : Bool) : Int32
    items[0] = value if ready
    value
  end
end
