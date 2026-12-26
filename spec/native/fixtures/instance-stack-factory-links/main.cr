# Factories store the caller's objects into the objects that they return.
class Leaf
  def initialize(@n : ::Int32, @more : ::Int32)
  end

  def read(delta : ::Int32) : ::Int32
    @n + delta
  end

  def add(delta : ::Int32) : ::Int32
    @n = @n + delta
    @n
  end
end

class Branch
  def initialize(@tag : ::Int32, @leaf : ::Leaf)
  end

  def leaf(unused : ::Int32) : ::Leaf
    @leaf
  end

  def put(other : ::Leaf, unused : ::Int32) : ::Int32
    @leaf = other
    3
  end

  # The setter replaces the link that the constructor made.
  def wrap(first : ::Leaf, second : ::Leaf, value : ::Int32) : ::Branch
    made = ::Branch.new(value, first)
    made.put(second, 0)
    made
  end

  # Each arm stores another object of the caller.
  def either(first : ::Leaf, second : ::Leaf, value : ::Int32) : ::Branch
    made = ::Branch.new(value, first)
    if value > 3
      made.put(second, 0)
    else
      made.put(first, 0)
    end
    made
  end
end

class Node
  def initialize(@value : ::Int32)
    @next = self
  end

  def next_node(unused : ::Int32) : ::Node
    @next
  end

  def read(delta : ::Int32) : ::Int32
    @value + delta
  end

  def add(delta : ::Int32) : ::Int32
    @value = @value + delta
    @value
  end

  def link(other : ::Node, unused : ::Int32) : ::Int32
    @next = other
    4
  end

  def attach(other : ::Node, value : ::Int32) : ::Node
    item = ::Node.new(value)
    item.link(other, 0)
    item
  end

  # The path to the caller's object passes a fresh one.
  def chain(other : ::Node, value : ::Int32) : ::Node
    item = ::Node.new(value)
    tail = ::Node.new(7)
    tail.link(other, 0)
    item.link(tail, 0)
    item
  end

  # The last link is fresh again.
  def reclaim(other : ::Node, value : ::Int32) : ::Node
    item = ::Node.new(value)
    peer = ::Node.new(8)
    item.link(other, 0)
    item.link(peer, 0)
    item
  end

  # One arm stores the caller's object.
  def pick(other : ::Node, value : ::Int32) : ::Node
    item = ::Node.new(value)
    peer = ::Node.new(9)
    if value > 3
      item.link(other, 0)
    else
      item.link(peer, 0)
    end
    item
  end

  # A nested arm stores it.
  def pick_nested(other : ::Node, value : ::Int32) : ::Node
    item = ::Node.new(value)
    peer = ::Node.new(10)
    unless value > 9
      if value > 3
        item.link(other, 0)
      else
        item.link(peer, 0)
      end
    else
      item.link(item, 0)
    end
    item
  end

  # The returned object is chosen, and both hold the caller's object.
  def choose(other : ::Node, value : ::Int32) : ::Node
    first = ::Node.new(value)
    second = ::Node.new(11)
    first.link(other, 0)
    second.link(other, 0)
    if value > 3
      second
    else
      first
    end
  end
end

owner = Node.new(1)
base = Node.new(100)
one = owner.attach(base, 20)
two = owner.chain(one, 30)
spare = Node.new(200)
puts(two.next_node(0).next_node(0).next_node(0).read(1))
puts(base.add(5))
puts(one.next_node(0).read(0))
back = owner.reclaim(base, 40)
puts(back.next_node(0).read(0))
low = owner.pick(two, 3)
high = owner.pick(two, 4)
puts(low.next_node(0).read(0))
puts(high.next_node(0).read(0))
nested_low = owner.pick_nested(high, 3)
nested_high = owner.pick_nested(high, 4)
nested_own = owner.pick_nested(high, 10)
puts(nested_low.next_node(0).read(0))
puts(nested_high.next_node(0).next_node(0).read(0))
puts(nested_own.next_node(0).read(0))
left = owner.choose(low, 3)
right = owner.choose(left, 4)
puts(left.read(0))
puts(right.read(0))
puts(right.next_node(0).next_node(0).read(0))
puts(one.link(spare, 0))
puts(two.next_node(0).next_node(0).next_node(0).read(2))
leaf = Leaf.new(50, 51)
other = Leaf.new(60, 61)
branch = Branch.new(5, leaf)
wrapped = branch.wrap(leaf, other, 6)
puts(wrapped.leaf(0).read(0))
small = branch.either(leaf, other, 3)
large = branch.either(leaf, other, 4)
puts(other.add(7))
puts(small.leaf(0).read(0))
puts(large.leaf(0).read(0))
puts(wrapped.leaf(0).read(1))
puts(spare.read(3))
