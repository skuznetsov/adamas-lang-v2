class ProbeIndexWriteRhs
  def write(items : Array(Int32), value : Int32) : Int32
    result = items[0] = value
    result
  end
end
