class Payload
  def initialize(@value : ::Int32)
  end

  def bump(delta : ::Int32) : ::Int32
    @value &+ delta
  end
end

class Node
  def initialize(@item : ::Payload)
    @link = self
  end

  def replace(other : ::Node, unused : ::Int32) : ::Int32
    @link = other
    17
  end

  def replace_item(other : ::Payload, unused : ::Int32) : ::Int32
    @item = other
    17
  end

  def link(unused : ::Int32) : ::Node
    @link
  end

  def item(unused : ::Int32) : ::Payload
    @item
  end
end

first = Payload.new(11)
second = Payload.new(37)
third = Payload.new(71)
a = Node.new(first)
b = Node.new(second)
c = Node.new(third)
puts(a.replace(b, 0))
got = a.link(0)
saved = got
payload = saved.item(0)
other = c.link(0)
decoy = c.item(0)
puts(a.replace(c, 0))
puts(saved.replace_item(first, 0))
result = 0
::Thread.new { result = payload.bump(1) }.join
puts(result)
