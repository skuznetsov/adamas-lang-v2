class ReturnWhileIndexReadUngrantProbe
  def run(values : Array(Int32), before_index : Int32, safe_index : Int32) : Int32?
    before = values[before_index]
    while safe_index < values.size
      safe_value = values[safe_index]?
      return 0
    end
    nil
  end
end
