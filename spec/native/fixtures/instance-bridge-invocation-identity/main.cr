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

factory = Payload.new(0)
first = factory.fresh(11)
second = factory.fresh(71)
holder = Holder.new(factory)
puts(holder.replace(second, 0))
got = holder.item(0)
saved = got.pick(first)
puts(holder.replace(first, 0))
result = 0
::Thread.new { result = saved.bump(1) }.join
puts(result)
puts(first.bump(1))
