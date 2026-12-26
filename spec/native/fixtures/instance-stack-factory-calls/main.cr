# Factories call methods that create objects of their own. The objects that
# a factory has created so far must survive each of these calls.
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

  # Main and other methods call this one.
  def churn(value : ::Int32) : ::Int32
    first = ::Leaf.new(value, 1)
    second = ::Leaf.new(value, 2)
    first.add(1)
    second.add(2)
    first.add(3)
  end

  # Only a factory calls this one.
  def deep(value : ::Int32) : ::Int32
    leaf = ::Leaf.new(value, 3)
    holder = ::Branch.new(4, leaf)
    leaf.churn(5)
    leaf.add(6)
    holder.leaf(0).read(7)
  end

  # One object of its own, and two more in the method that it calls.
  def build(value : ::Int32) : ::Leaf
    made = ::Leaf.new(value, 5)
    made.churn(8)
    made.add(1)
    made
  end

  # Each arm drops only one object, next to the one that it returns.
  def pick(value : ::Int32) : ::Leaf
    first = ::Leaf.new(value, 6)
    second = ::Leaf.new(value, 7)
    second.add(200)
    if value > 3
      second
    else
      first
    end
  end
end

class Branch
  def initialize(@tag : ::Int32, @leaf : ::Leaf)
  end

  def leaf(unused : ::Int32) : ::Leaf
    @leaf
  end

  def tag(delta : ::Int32) : ::Int32
    @tag + delta
  end

  def put(other : ::Leaf, unused : ::Int32) : ::Int32
    @leaf = other
    3
  end

  # Only a factory calls this one, and only this one creates a Pair here.
  def probe(value : ::Int32) : ::Int32
    leaf = ::Leaf.new(value, 6)
    branch = ::Branch.new(7, leaf)
    pair = ::Pair.new(branch, leaf)
    pair.right(0).read(9)
  end

  # Calls of different widths before and after each allocation and link.
  def grow(other : ::Leaf, value : ::Int32) : ::Branch
    leaf = ::Leaf.new(value, 8)
    leaf.deep(10)
    made = ::Branch.new(9, other)
    made.probe(11)
    made.put(leaf, 0)
    leaf.churn(12)
    made
  end
end

class Pair
  def initialize(@left : ::Branch, @right : ::Leaf)
  end

  def left(unused : ::Int32) : ::Branch
    @left
  end

  def right(unused : ::Int32) : ::Leaf
    @right
  end

  # Each arm drops three neighbouring objects.
  def either(value : ::Int32) : ::Pair
    leaf = ::Leaf.new(value, 10)
    branch = ::Branch.new(11, leaf)
    first = ::Pair.new(branch, leaf)
    other = ::Leaf.new(value, 12)
    twig = ::Branch.new(13, other)
    second = ::Pair.new(twig, other)
    leaf.churn(14)
    other.add(100)
    if value > 3
      second
    else
      first
    end
  end
end

seed = Leaf.new(50, 51)
root = Branch.new(5, seed)
pair = Pair.new(root, seed)
made = seed.build(20)
puts(made.read(0))
grown = root.grow(made, 30)
puts(grown.leaf(0).read(0))
puts(grown.tag(0))
low = pair.either(3)
high = pair.either(4)
lent = seed.build(40)
puts(lent.read(0))
puts(low.left(0).leaf(0).read(0))
puts(low.left(0).tag(0))
puts(high.left(0).leaf(0).read(0))
puts(high.right(0).add(1))
puts(high.left(0).tag(0))
puts(seed.churn(60))
puts(made.read(0))
puts(seed.read(0))
lone = seed.pick(3)
last = seed.build(70)
puts(lone.read(0))
puts(last.read(0))
