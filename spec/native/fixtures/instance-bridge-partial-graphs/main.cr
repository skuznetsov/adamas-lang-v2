class Node
  def initialize(@value : ::Int32)
    @link = self
  end

  def replace(other : ::Node, unused : ::Int32) : ::Int32
    @link = other
    17
  end

  def link(unused : ::Int32) : ::Node
    @link
  end

  def step(delta : ::Int32) : ::Int32
    @value = @value + delta
    @value
  end

  def read(delta : ::Int32) : ::Int32
    @value + delta
  end

  def local(value : ::Int32) : ::Node
    first = ::Node.new(value)
    dead_a = ::Node.new(20)
    second = ::Node.new(30)
    second.replace(first, 0)
    second.step(3)
    dead_b = ::Node.new(40)
    dead_a.step(2)
    third = ::Node.new(50)
    incoming = ::Node.new(60)
    first.replace(second, 0)
    dead_a.replace(dead_b, 0)
    second.replace(third, 0)
    dead_b.replace(dead_a, 0)
    third.replace(first, 0)
    incoming.replace(first, 0)
    first
  end
end

owner = Node.new(10)
one = owner.local(11)
two = owner.local(71)
puts(one.read(1))
puts(one.link(0).read(1))
puts(one.link(0).link(0).read(1))
puts(two.read(1))
puts(two.link(0).read(1))
puts(two.link(0).link(0).read(1))
puts(owner.read(1))
