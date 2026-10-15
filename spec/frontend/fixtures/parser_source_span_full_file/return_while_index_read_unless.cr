class ReturnWhileIndexReadUnlessProbe
  def run(entries : Array(Int32), position : Int32, skip : Bool) : Int32
    while position < entries.size
      unless skip
        return entries[position]
      end
      position += 1
    end
    0
  end
end
