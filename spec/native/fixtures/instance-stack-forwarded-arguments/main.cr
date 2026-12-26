# Methods hand their own Int32 parameters to the scalar methods that they
# call, next to literals and in every position where such a call can stand.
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

  def triple(value : ::Int32) : ::Int32
    made = ::Leaf.new(value, 1)
    made.add(value)
    made.read(value)
  end

  # Main calls triple too. Here it gets the parameter of this method.
  def nested(value : ::Int32) : ::Int32
    made = ::Leaf.new(1, value)
    made.add(2)
    made.triple(value)
  end

  # Each parameter goes to a call of its own.
  def both(first : ::Int32, second : ::Int32) : ::Int32
    made = ::Leaf.new(100, first)
    made.add(second)
    made.add(second)
    made.read(first)
  end

  # Only the last one is an argument of a nested call.
  def last(first : ::Int32, second : ::Int32, third : ::Int32) : ::Int32
    made = ::Leaf.new(first, second)
    made.triple(third)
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

  def through(first : ::Int32, second : ::Int32) : ::Int32
    leaf = ::Leaf.new(first, 4)
    branch = ::Branch.new(5, leaf)
    branch.leaf(0).read(second)
  end

  # The link picks low when the value is not positive. The limit decides
  # whether low changes after that, so the second read needs a new load.
  def limited(value : ::Int32, limit : ::Int32) : ::Int32
    low = ::Leaf.new(value, 6)
    high = ::Leaf.new(30, 7)
    branch = ::Branch.new(8, high)
    if value > 0
      branch.put(high, 0)
    else
      branch.put(low, 0)
    end
    branch.leaf(0).read(limit)
    low.raise_over(limit)
    branch.leaf(0).read(1)
  end

  # A parameter of the factory reaches a method that creates objects.
  def grow(other : ::Leaf, value : ::Int32) : ::Branch
    leaf = ::Leaf.new(9, value)
    leaf.add(value)
    made = ::Branch.new(10, other)
    made.put(leaf, 0)
    leaf.nested(value)
    leaf.add(value)
    made
  end
end

leaf = Leaf.new(50, 51)
root = Branch.new(5, leaf)
puts(leaf.triple(7))
puts(leaf.nested(11))
puts(leaf.both(4, 20))
puts(leaf.last(1, 2, 5))
puts(root.through(60, 3))
puts(root.limited(5, 2))
puts(root.limited(-2, -5))
puts(root.limited(-5, -2))
puts(root.limited(-3, 4))
grown = root.grow(leaf, 6)
puts(grown.leaf(0).read(0))
puts(grown.tag(0))
puts(leaf.read(0))
