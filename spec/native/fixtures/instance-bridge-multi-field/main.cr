class Counter
  def initialize(@left : ::Int32, @right : ::Int32)
  end

  def local(value : ::Int32) : ::Int32
    result = ::Counter.new(value, 40)
    result.bump(3)
  end

  def bump(delta : ::Int32) : ::Int32
    @right = @right &+ delta
    @left = @left + delta
    @right = @right + delta
    @left = @left &+ delta
    @right &- delta
  end

  def left(delta : ::Int32) : ::Int32
    @left + delta
  end
end

owner = Counter.new(7, 29)
puts(owner.local(13))
puts(owner.bump(3))
puts(owner.left(1))
puts(owner.bump(5))
puts(owner.left(1))
puts(owner.local(17))
