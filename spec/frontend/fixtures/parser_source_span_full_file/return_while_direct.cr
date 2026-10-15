class ReturnWhileDirectProbe
  def run : Int32
    value = 0
    while value < 2
      value = value + 1
      return value
    end
    # English comment with CRinside and LF at the end
    0
  end
end
