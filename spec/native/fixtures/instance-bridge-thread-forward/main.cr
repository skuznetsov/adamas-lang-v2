class Payload
  def initialize(@value : ::Int32)
  end

  def fresh(value : ::Int32) : ::Payload
    child = ::Payload.new(value)
    child
  end

  def pick(other : ::Payload) : ::Payload
    self
  end

  def bump(delta : ::Int32) : ::Int32
    @value &+ delta
  end
end

class Holder
  def initialize(@item : ::Payload)
  end

  def item(unused : ::Int32) : ::Payload
    @item
  end

  def replace(other : ::Payload, unused : ::Int32) : ::Int32
    @item = other
    17
  end
end

first = Payload.new(11)
second = Payload.new(37)
first_holder = Holder.new(first)
second_holder = Holder.new(second)
left = first_holder.item(0)
right = second_holder.item(0)
extra = first.fresh(71)
from_left = left.pick(extra)
from_right = extra.pick(right)
chosen = from_left.pick(from_right)
saved = chosen
puts(first_holder.replace(second, 0))
result = 0
::Thread.new { result = saved.bump(1) }.join
puts(result)
