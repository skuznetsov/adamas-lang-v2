class Payload
  def initialize(@value : ::Int32)
  end

  def read(delta : ::Int32) : ::Int32
    @value &+ delta
  end
end

class Holder
  def initialize(@item : ::Payload, @tag : ::Int32)
  end

  def wrap(item : ::Payload, tag : ::Int32) : ::Holder
    fresh = ::Holder.new(item, tag)
    fresh
  end

  def pair(left : ::Payload, right : ::Payload, tag : ::Int32) : ::Holder
    first = ::Holder.new(left, 17)
    second = ::Holder.new(right, 29)
    second
  end

  def probe(item : ::Payload, value : ::Int32) : ::Int32
    local = ::Holder.new(item, 5)
    local.mark(5)
  end

  def mark(delta : ::Int32) : ::Int32
    @tag + delta
  end

  def item(unused : ::Int32) : ::Payload
    @item
  end

  def replace(other : ::Payload, unused : ::Int32) : ::Int32
    @item = other
    17
  end
end

a = Payload.new(11)
b = Payload.new(37)
c = Payload.new(71)
factory = Holder.new(a, 0)
kept = factory.pair(c, b, 1)
saved = factory.wrap(c, 2)
held = kept.item(0)
puts(factory.probe(b, 5))
puts(saved.replace(held, 0))
puts(kept.replace(a, 0))
result = 0
::Thread.new { result = saved.item(0).read(1) }.join
puts(result)
puts(saved.replace(a, 0))
puts(saved.item(0).read(1))
puts(kept.item(0).read(2))
