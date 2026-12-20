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
puts(got.replace(a, 0))
selected = b
result = 0
::Thread.new { result = selected.item(7).bump(1) }.join
puts(result)
c_item = c.item(0)
puts(c_item.bump(1))
