class Cell
  def initialize(@value : ::Int32)
  end

  def add(delta : ::Int32) : ::Int32
    @value + delta
  end

  def add(delta : ::Int32) : ::Int32
    @value + delta + 1
  end
end
