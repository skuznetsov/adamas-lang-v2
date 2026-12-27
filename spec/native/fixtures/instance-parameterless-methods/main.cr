class Counter
  def initialize(@value : ::Int32, @step : ::Int32)
  end

  def value : ::Int32
    @value
  end

  # The same name with a parameter is another method.
  def value(scale : ::Int32) : ::Int32
    @value * scale
  end

  def advance : ::Int32
    @value += @step
    @step = -@step if @value > 10 || @value < 0
    @value
  end

  def drain : ::Int32
    total = 0
    while @value > 0
      total += @value
      @value -= 1
    end
    total
  end

  def halvings : ::Int32
    count = 0
    while true
      return count if @value == 0
      @value >>= 1
      count += 1
    end
  end

  def limit : ::Int32
    2147483647
  end

  def reset(value : ::Int32) : ::Int32
    @value = value
  end

  def fresh(value : ::Int32) : ::Int32
    other = ::Counter.new(value, 4)
    other.advance
    other.advance
    other.advance
  end

  def spare(value : ::Int32) : ::Counter
    other = ::Counter.new(value, 1)
    other.advance
    other
  end
end

counter = ::Counter.new(3, 4)
puts(counter.value)
puts(counter.value)
puts(counter.value(-5))
puts(counter.advance)
puts(counter.advance)
puts(counter.advance + counter.advance)
puts((counter.value))
puts(counter.drain)
puts(counter.value)
puts(counter.reset(1000))
puts(counter.halvings)
puts(counter.limit)
puts(counter.fresh(1))
puts(counter.fresh(9))
other = counter.spare(7)
puts(other.value)
puts(counter.spare(other.advance).advance)
puts(other.spare(other.value).spare(20).value)
