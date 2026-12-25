class Payload
  def initialize(@value : ::Int32)
  end

  def bump(delta : ::Int32) : ::Int32
    @value + delta
  end

  def read(delta : ::Int32) : ::Int32
    @value &+ delta
  end
end

class Holder
  def initialize(@item : ::Payload, @other : ::Payload)
  end

  def wrap(item : ::Payload, other : ::Payload) : ::Holder
    fresh = ::Holder.new(item, other)
    fresh
  end

  def item(unused : ::Int32) : ::Payload
    @item
  end

  def other(unused : ::Int32) : ::Payload
    @other
  end

  def ping(payload : ::Payload, depth : ::Int32) : ::Int32
    @item = payload
    if depth > 0
      self.pong(payload, depth &- 1)
    else
      11
    end
  end

  def pong(payload : ::Payload, depth : ::Int32) : ::Int32
    @other = payload
    if depth > 0
      self.ping(payload, depth &- 1)
    else
      37
    end
  end
end

a = Payload.new(10)
b = Payload.new(20)
c = Payload.new(30)
d = Payload.new(40)
holder = Holder.new(a, b)
same = holder
saved = holder.item(0)
puts(holder.ping(c, 0))
item = holder.item(0)
puts(item.bump(1))
other = holder.other(0)
puts(other.bump(1))
puts(same.pong(d, -3))
item = holder.item(0)
puts(item.bump(2))
other = holder.other(0)
puts(other.bump(2))
puts(same.ping(b, 10001))
item = holder.item(0)
puts(item.bump(3))
other = holder.other(0)
puts(other.bump(3))
puts(saved.bump(4))
made = holder.wrap(c, d)
puts(made.pong(a, 3))
result = 0
::Thread.new { result = made.item(0).read(5) }.join
puts(result)
