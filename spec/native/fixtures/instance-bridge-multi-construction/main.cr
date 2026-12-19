class Pair
  def initialize(@left : ::Int32, @right : ::Int32)
  end

  def left(delta : ::Int32) : ::Int32
    @left + delta
  end
end

first = Pair.new(7, 7)
second = Pair.new(7, 29)
puts(first.left(1))
puts(second.left(1))
