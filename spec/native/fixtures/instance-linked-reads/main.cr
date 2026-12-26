# Methods read through links that they did not set themselves: inside a factory
# result and inside a parameter.
class Leaf
  def initialize(@n : ::Int32)
  end

  def read(delta : ::Int32) : ::Int32
    @n + delta
  end
end

class Node
  def initialize(@n : ::Int32, @leaf : ::Leaf)
    @link = self
  end

  def read(delta : ::Int32) : ::Int32
    @n + delta
  end

  def leaf(unused : ::Int32) : ::Leaf
    @leaf
  end

  def link(unused : ::Int32) : ::Node
    @link
  end

  def hang(other : ::Leaf, unused : ::Int32) : ::Int32
    @leaf = other
    1
  end

  def put(other : ::Node, unused : ::Int32) : ::Int32
    @link = other
    2
  end

  def wrap(other : ::Node, leaf : ::Leaf, n : ::Int32) : ::Node
    made = ::Node.new(n, leaf)
    made.put(other, 0)
    made
  end

  # The result holds a node that this method changes before each read.
  def shared(n : ::Int32) : ::Int32
    first = ::Leaf.new(n)
    second = ::Leaf.new(100)
    own = ::Node.new(10, first)
    made = own.wrap(own, first, 20)
    made.link(0).leaf(0).read(1)
    own.hang(second, 0)
    made.link(0).leaf(0).read(n)
  end

  # The path leaves the result, passes the own node and returns to the result.
  def around(n : ::Int32) : ::Int32
    leaf = ::Leaf.new(n)
    own = ::Node.new(10, leaf)
    made = own.wrap(own, leaf, n)
    own.put(made, 0)
    made.link(0).link(0).link(0).link(0).read(1)
  end

  # The path ends at the parameter, as the analyses can still prove.
  def near(other : ::Node, n : ::Int32) : ::Int32
    leaf = ::Leaf.new(n)
    own = ::Node.new(10, leaf)
    own.put(other, 0)
    own.link(0).read(n)
  end

  def beyond(other : ::Node, n : ::Int32) : ::Int32
    leaf = ::Leaf.new(n)
    own = ::Node.new(10, leaf)
    own.put(other, 0)
    own.link(0).link(0).leaf(0).read(n)
  end

  # One arm leads to the parameter, the other to an own node.
  def either(other : ::Node, n : ::Int32) : ::Int32
    leaf = ::Leaf.new(200)
    near = ::Node.new(20, leaf)
    own = ::Node.new(10, leaf)
    if n > 3
      own.put(other, 0)
    else
      own.put(near, 0)
    end
    own.link(0).link(0).leaf(0).read(n)
  end

  def neither(other : ::Node, n : ::Int32) : ::Int32
    leaf = ::Leaf.new(300)
    near = ::Node.new(30, leaf)
    own = ::Node.new(10, leaf)
    if n > 3
      own.put(near, 0)
    else
      own.put(other, 0)
    end
    own.link(0).link(0).link(0).read(n)
  end

  # A factory reads the links too. The first read traps if it finds the leaf
  # that only the second store sets.
  def build(other : ::Node, n : ::Int32) : ::Node
    small = ::Leaf.new(n)
    big = ::Leaf.new(2147483647)
    own = ::Node.new(n, small)
    made = own.wrap(own, big, 40)
    made.link(0).leaf(0).read(1)
    made.put(other, 0)
    made.link(0).link(0).leaf(0).read(1)
    own.hang(big, 0)
    made.put(own, 0)
    made.link(0).leaf(0).read(0)
    own.put(other, 0)
    own.link(0).link(0).leaf(0).read(1)
    own
  end
end

one = Leaf.new(1)
two = Leaf.new(2)
inner = Node.new(3, one)
outer = inner.wrap(inner, two, 4)
puts(inner.shared(5))
puts(inner.around(6))
puts(inner.near(outer, 5))
puts(inner.beyond(outer, 7))
puts(outer.beyond(inner, 8))
puts(inner.either(outer, 3))
puts(inner.either(outer, 4))
puts(inner.neither(outer, 3))
puts(inner.neither(outer, 4))
built = inner.build(outer, 9)
puts(built.read(0))
puts(built.leaf(0).read(0))
puts(built.link(0).link(0).leaf(0).read(0))
