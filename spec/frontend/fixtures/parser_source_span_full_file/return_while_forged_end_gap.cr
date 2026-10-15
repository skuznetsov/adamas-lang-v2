class ReturnWhileForgedEndGapProbe
  def run : Int32
    while true
      while true
        return 1
      end
    end
    2
  end
end
