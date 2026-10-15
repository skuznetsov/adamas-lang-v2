class ReturnWhileNonfinalMethodProbe
  def run : Int32
    while true
      return 1
    end
  end

  def helper : Int32
    2
  end
end
