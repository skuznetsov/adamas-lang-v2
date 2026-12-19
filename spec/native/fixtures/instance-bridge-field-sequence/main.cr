class Counter
  def initialize(@value : ::Int32)
  end

  def local(value : ::Int32) : ::Int32
    result = ::Counter.new(value)
    result.bump(3)
  end

  def bump(delta : ::Int32) : ::Int32
    @value + delta
    @value = @value &+ delta
    @value = @value + delta
    @value &- delta
  end
end

owner = Counter.new(7)
puts(owner.local(13))
puts(owner.bump(3))
puts(owner.bump(5))
puts(owner.local(17))
