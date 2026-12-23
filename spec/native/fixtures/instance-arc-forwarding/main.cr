class Counter
  def initialize(@value : ::Int32)
  end

  def keep(other : ::Counter) : ::Counter
    self
  end

  def pick(other : ::Counter) : ::Counter
    other
  end

  def read(delta : ::Int32) : ::Int32
    @value &+ delta
  end
end

first = Counter.new(11)
second = Counter.new(37)
selected = first.keep(second).pick(second).keep(first)
saved = selected
puts(saved.read(1))
puts(first.read(2))
