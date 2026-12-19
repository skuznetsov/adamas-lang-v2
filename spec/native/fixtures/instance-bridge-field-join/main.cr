class Counter
  def initialize(@value : ::Int32, @other : ::Int32)
  end

  def local(value : ::Int32) : ::Int32
    result = ::Counter.new(value, 40)
    result.bump(-3)
  end

  def bump(delta : ::Int32) : ::Int32
    if @value > 0
      @value = @value + delta
      @other = @other &+ delta
    else
      @value = @value &- delta
      @other = delta
    end
    if @other > 0
      @value = @value &+ delta
    else
      @value = @value &- delta
    end
    @value
  end
end

owner = Counter.new(7, 40)
puts(owner.local(13))
puts(owner.local(-8))
puts(owner.bump(3))
puts(owner.bump(-5))
puts(owner.local(-2147483648))
