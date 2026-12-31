class Payload
  def initialize(@value : ::Int32)
  end

  def value : ::Int32
    @value
  end

  def add(x : ::Int32) : ::Int32
    @value + x
  end

  def set(x : ::Int32) : ::Int32
    @value = x
    x
  end
end

class Node
  def initialize(@item : ::Payload)
    @link = self
  end

  def item : ::Payload
    @item
  end

  def link : ::Node
    @link
  end

  def link_at(n : ::Int32) : ::Node
    @link
  end

  def join(other : ::Node, n : ::Int32) : ::Int32
    @link = other
    0
  end

  def walk(x : ::Int32) : ::Int32
    first = ::Payload.new(x)
    second = ::Payload.new(30)
    one = ::Node.new(first)
    two = ::Node.new(second)
    one.item.add(1)
    one.join(two, 0)
    two.link.item.add(1)
    one.link.link_at(4).link.item.add(2)
  end
end

first = Payload.new(11)
second = Payload.new(20)
one = Node.new(first)
two = Node.new(second)
item = one.item
puts(item.value)
puts(one.item.add(1))
puts(one.join(two, 0))
saved = one.link
puts(saved.item.value)
puts(one.join(one, 0))
puts(saved.item.value)
puts(one.link.link_at(2).link.item.value)
puts(one.link.item.set(5))
puts(item.value)
puts((one.link).link.item.value)
puts(two.link.join(one, 0))
puts(two.link.item.value)
puts(two.walk(7))
