class ReturnWhileNestedProbe
  def run : Int32
    value = 0
    while value < 2
      if value == 0
        value = value + 1
        while value < 2
          return value
        end
      else
        return value
      end
    end
    0
  end
end
