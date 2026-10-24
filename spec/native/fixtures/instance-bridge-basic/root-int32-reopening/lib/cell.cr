class Cell
  def initialize(@value : ::Int32)
  end

  def add(delta : ::Int32) : ::Int32
    @value + delta
  end
end
