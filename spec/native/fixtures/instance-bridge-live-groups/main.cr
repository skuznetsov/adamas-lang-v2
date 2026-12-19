class Counter
  def initialize(@value : ::Int32, @other : ::Int32)
  end

  def local(value : ::Int32) : ::Int32
    a = ::Counter.new(value, 40)
    left = a
    left.step(3)
    b = ::Counter.new(value, 40)
    right = b
    mirror = right
    mirror.step(-2)
    again = left
    again.shift(4)
    right.shift(17)
    a.read(1)
  end

  def step(delta : ::Int32) : ::Int32
    if @value > 0
      @value = @value + delta
    else
      @value = @value &- delta
    end
    @other
  end

  def shift(delta : ::Int32) : ::Int32
    @value = @value &+ delta
    @other
  end

  def read(delta : ::Int32) : ::Int32
    @value + delta
  end
end

owner = Counter.new(7, 40)
puts(owner.local(7))
puts(owner.local(-8))
puts(owner.read(1))
other = Counter.new(20, 40)
puts(other.read(1))
puts(owner.read(1))
