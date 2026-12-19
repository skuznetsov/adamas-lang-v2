class Counter
  def initialize(@value : ::Int32, @other : ::Int32)
  end

  def local(value : ::Int32) : ::Int32
    obj = ::Counter.new(value, 40)
    obj.step(3)
    obj.step(-2)
    obj.shift(4)
    obj.read(1)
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

  def other(delta : ::Int32) : ::Int32
    @other + delta
  end
end

owner = Counter.new(7, 40)
puts(owner.local(7))
puts(owner.local(-8))
puts(owner.step(3))
puts(owner.shift(-5))
puts(owner.read(1))
puts(owner.other(2))
