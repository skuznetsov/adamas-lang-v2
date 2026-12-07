class Counter
  def initialize(@value : ::Int32)
  end

  def local(value : ::Int32) : ::Int32
    result = ::Counter.new(value)
    result.bump(1)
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
puts(owner.local(13))
first = owner.fresh(11)
bridge = Counter.new(23)
puts(owner.local(17))
second = owner.fresh(37)
puts(first.bump(1))
puts(second.bump(1))
puts(bridge.bump(1))
