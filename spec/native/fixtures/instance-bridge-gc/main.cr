class Counter
  def initialize(@value : ::Int32)
  end

  def bump(delta : ::Int32) : ::Int32
    @value + delta
  end
end

first = Counter.new(11)
second = Counter.new(37)
owner = Counter.new(0)
puts(owner.bump(1))
