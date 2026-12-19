class Counter
  def initialize(@value : ::Int32, @other : ::Int32)
  end

  def local(value : ::Int32) : ::Int32
    obj = ::Counter.new(value, 40)
    first = obj
    first.step(3)
    second = first
    obj.step(-2)
    second.shift(4)
    third = obj
    third.read(1)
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
puts(owner.step(3))
puts(owner.shift(-5))
puts(owner.read(1))
other = Counter.new(20, 40)
puts(other.read(1))
puts(owner.read(1))
