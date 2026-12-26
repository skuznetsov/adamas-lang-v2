# Methods compute an argument from their Int32 parameters and literals. The
# operation runs once, just before the call that takes its result.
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

  # Writes only above the limit. Below it, the sum is dropped.
  def raise_over(limit : ::Int32) : ::Int32
    if @n > limit
      @n = @n + limit
    else
      @n &+ limit
    end
    @n
  end

  # Ignores its parameter, but the caller still has to compute it.
  def fixed(unused : ::Int32) : ::Int32
    made = ::Leaf.new(70, 1)
    made.read(1)
  end

  # Each operator and each position of the parameter.
  def sums(value : ::Int32) : ::Int32
    made = ::Leaf.new(100, 1)
    made.add(value + 1)
    made.add(2 + value)
    made.add(value + -3)
    made.add(value + value)
    made.add(4 + 5)
    made.read(value &- 6)
  end

  def differ(first : ::Int32, second : ::Int32) : ::Int32
    made = ::Leaf.new(200, 2)
    made.add(first &- second)
    made.read(10 &- first)
  end

  # Neither operation traps, since the result wraps around.
  def wrap(value : ::Int32) : ::Int32
    made = ::Leaf.new(0, 3)
    made.add(value &+ 2147483647)
    made.read(1)
  end

  def triple(value : ::Int32) : ::Int32
    made = ::Leaf.new(value, 4)
    made.add(value)
    made.read(value)
  end

  # The argument goes to methods that create objects.
  def nested(first : ::Int32, second : ::Int32) : ::Int32
    made = ::Leaf.new(1, 5)
    made.fixed(first + second)
    made.triple(second &- first)
  end

  def build(value : ::Int32) : ::Leaf
    made = ::Leaf.new(value, 6)
    made.add(value + 1)
    made.triple(value + 2)
    made
  end

  def factory(value : ::Int32) : ::Int32
    seed = ::Leaf.new(value, 7)
    made = seed.build(value + 10)
    other = made.build(20 &- value)
    other.add(value + 1)
    made.read(value &+ 100)
  end

  # Two arguments of one call are computed around a reference.
  def joined(other : ::Leaf, value : ::Int32) : ::Int32
    leaf = ::Leaf.new(8, 9)
    twig = ::Branch.new(9, leaf)
    pair = twig.join(value + 1, other, value &- 2)
    pair.put(leaf, 0)
    leaf.add(value + 3)
    pair.leaf(0).read(value + 4)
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

  def join(first : ::Int32, other : ::Leaf, second : ::Int32) : ::Branch
    made = ::Branch.new(first, other)
    made.tag(second)
    made
  end

  def tagged(other : ::Leaf, value : ::Int32) : ::Int32
    seed = ::Branch.new(10, other)
    made = seed.join(value &- 5, other, 2147483647 &+ value)
    made.tag(value + 1000)
  end

  def through(first : ::Int32, second : ::Int32) : ::Int32
    leaf = ::Leaf.new(first, 10)
    branch = ::Branch.new(11, leaf)
    branch.leaf(0).read(first + second)
  end

  # The link picks low when the value is not positive. The computed limit
  # decides whether low changes after that, so the second read is a new one.
  def limited(value : ::Int32, limit : ::Int32) : ::Int32
    low = ::Leaf.new(value, 12)
    high = ::Leaf.new(30, 13)
    branch = ::Branch.new(14, high)
    if value > 0
      branch.put(high, 0)
    else
      branch.put(low, 0)
    end
    branch.leaf(0).read(limit + 1)
    low.raise_over(limit + 1)
    branch.leaf(0).read(1)
  end
end

leaf = Leaf.new(50, 51)
root = Branch.new(5, leaf)
puts(leaf.sums(7))
puts(leaf.sums(-20))
puts(leaf.differ(4, 20))
puts(leaf.wrap(3))
puts(leaf.nested(3, 9))
puts(leaf.factory(6))
puts(leaf.joined(leaf, 11))
puts(root.tagged(leaf, 40))
puts(root.through(60, 3))
puts(root.limited(5, 1))
puts(root.limited(-2, -6))
puts(root.limited(-5, -3))
puts(root.limited(-3, 3))
grown = leaf.build(15)
puts(grown.read(0))
puts(leaf.read(0))
