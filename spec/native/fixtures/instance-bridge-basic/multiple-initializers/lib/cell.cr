class Cell
  def initialize(@value : ::Int32)
  end

  def initialize(@value : ::Int32, @extra : ::Int32)
  end

  def add(delta : ::Int32) : ::Int32
    @value + delta
  end
end
