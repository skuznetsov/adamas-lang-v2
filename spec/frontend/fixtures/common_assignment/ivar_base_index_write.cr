class ProbeIvarBase
  def write(index : Int32, value : Int32) : Int32
    @items[index] = value
  end
end
