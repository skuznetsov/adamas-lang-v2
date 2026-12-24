class Counter
  def initialize(@value : ::Int32)
  end

  def advance(delta : ::Int32) : ::Int32
    @value = @value &+ delta
    @value
  end

  def read(delta : ::Int32) : ::Int32
    @value &+ delta
  end
end

class Holder
  def initialize(@item : ::Counter)
  end

  def item(unused : ::Int32) : ::Counter
    @item
  end
end

counter = Counter.new(2147483647)
other = Counter.new(100)
holder = Holder.new(counter)
selected = holder.item(0)
aliased = selected
puts(aliased.advance(1))
puts(counter.advance(2))
result = 0
::Thread.new { result = holder.item(0).read(3) }.join
puts(result)
puts(aliased.advance(4))
puts(holder.item(0).read(5))
puts(other.advance(7))
