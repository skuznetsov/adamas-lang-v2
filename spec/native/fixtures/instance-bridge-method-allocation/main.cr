class Counter
  def initialize(@value : ::Int32)
  end

  def fresh(value : ::Int32) : ::Counter
    result = ::Counter.new(value)
    result
  end

  def bump(delta : ::Int32) : ::Int32
    @value + delta
  end
end

owner = Counter.new(7)
first = owner.fresh(11)
bridge = Counter.new(23)
second = owner.fresh(37)
puts(first.bump(1))
puts(second.bump(1))
puts(bridge.bump(1))
