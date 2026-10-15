class ReturnWhileElsifProbe
  def run : Int32
    value = 0
    while value < 2
      if value == 0
        value = 1
      elsif value == 1
        return value
        # English comment with CRinside and LF at the end
      else
        return 2
      end
    end
    0
  end
end
