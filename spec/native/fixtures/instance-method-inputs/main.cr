# Int32 methods that take references and Int32 values in any number and order.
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

  def put(other : ::Node, unused : ::Int32) : ::Int32
    @link = other
    2
  end

  def wrap(other : ::Node, leaf : ::Leaf, n : ::Int32) : ::Node
    made = ::Node.new(n, leaf)
    made.put(other, 0)
    made
  end

  # One reference and nothing else.
  def alone(leaf : ::Leaf) : ::Int32
    own = ::Node.new(5, leaf)
    own.leaf(0).read(1)
  end

  # The caller can pass one object twice.
  def both(left : ::Node, right : ::Node) : ::Int32
    leaf = ::Leaf.new(1)
    own = ::Node.new(5, leaf)
    own.put(left, 0)
    own.link(0).read(10)
    own.put(right, 0)
    own.link(0).read(20)
  end

  def pick(low : ::Int32, left : ::Node, high : ::Int32, right : ::Node) : ::Int32
    leaf = ::Leaf.new(low)
    own = ::Node.new(high, leaf)
    if low > 5
      own.put(left, 0)
    else
      own.put(right, 0)
    end
    own.link(0).read(high)
  end

  # A factory keeps two parameters in its result.
  def made(n : ::Int32, leaf : ::Leaf, m : ::Int32, other : ::Node) : ::Int32
    own = ::Node.new(n, leaf)
    first = own.wrap(other, leaf, m)
    own.put(first, 0)
    own.link(0).link(0).leaf(0).read(n)
    own.link(0).leaf(0).read(m)
  end
end

# No field of this class can hold a parameter of the method.
class Reader
  def initialize(@n : ::Int32)
  end

  # More parameters than registers for arguments.
  def many(
    a : ::Int32, b : ::Int32, left : ::Node, c : ::Int32, d : ::Int32, leaf : ::Leaf,
    e : ::Int32, f : ::Int32, right : ::Node, g : ::Int32, h : ::Int32,
  ) : ::Int32
    own = ::Node.new(a, leaf)
    if b > 2
      own.put(left, 0)
    else
      own.put(right, 0)
    end
    sum = ::Leaf.new(g + h)
    end_node = ::Node.new(e, sum)
    if f > 6
      end_node.put(own, 0)
    else
      end_node.put(right, 0)
    end
    end_node.link(0).link(0).read(c)
    end_node.link(0).link(0).leaf(0).read(d)
  end
end

one = Leaf.new(1)
two = Leaf.new(2)
inner = Node.new(30, one)
outer = inner.wrap(inner, two, 40)
puts(inner.alone(two))
puts(inner.both(inner, outer))
puts(inner.both(outer, inner))
puts(inner.both(outer, outer))
puts(inner.pick(6, inner, 5, outer))
puts(inner.pick(3, inner, 5, outer))
puts(inner.made(100, two, 200, outer))
reader = Reader.new(0)
puts(reader.many(1, 3, inner, 100, 200, two, 5, 7, outer, 8, 9))
puts(reader.many(1, 2, inner, 100, 200, one, 5, 7, outer, 8, 9))
puts(reader.many(1, 2, inner, 100, 200, two, 5, 6, outer, 8, 9))
