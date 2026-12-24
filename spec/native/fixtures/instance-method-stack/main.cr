class Counter
  def initialize(@value : ::Int32, @tag : ::Int32)
  end

  def read(delta : ::Int32) : ::Int32
    @value &+ delta
  end

  def compute(value : ::Int32) : ::Int32
    first = ::Counter.new(value, 7)
    same = first
    second = ::Counter.new(7, value)
    second.read(2)
    same.read(1)
  end
end

owner = Counter.new(0, 0)
puts(owner.compute(10))
puts(owner.compute(20))
puts(owner.compute(2147483647))
