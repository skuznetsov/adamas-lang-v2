class Cell
  def initialize(@value : ::Int32)
  end

  def add(delta : ::Int32) : ::Int32
    @value + delta
  end
end

def puts(value : ::Int32)
end

first = Cell.new(7)
puts(first.add(3))
