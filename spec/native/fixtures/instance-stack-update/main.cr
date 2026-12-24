class Counter
  def initialize(@value : ::Int32)
  end

  def advance(delta : ::Int32) : ::Int32
    @value = @value &+ delta
    @value
  end
end

counter = Counter.new(2147483647)
aliased = counter
other = Counter.new(100)
puts(aliased.advance(1))
puts(aliased.advance(2))
puts(counter.advance(4))
puts(other.advance(7))
