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
saved = a.link(0)
alias_a = a
puts(alias_a.replace(b, 0))
puts(b.replace(alias_a, 0))
after = alias_a.link(0)
back = after.link(0)
self_node = c.link(0)
puts(saved.item(0).bump(1))
puts(after.item(0).bump(1))
puts(back.item(0).bump(2))
puts(self_node.link(0).item(0).bump(1))
