class ProbeIfBody
  def write(items : Array(Int32), value : Int32, ready : Bool) : Int32
    if ready
      items[0] = value
    else
      value
    end
  end
end
