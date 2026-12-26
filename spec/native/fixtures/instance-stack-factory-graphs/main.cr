# Factories return objects that hold new objects of other classes.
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

  # The holder is larger than the result and dies in the call.
  def copy(value : ::Int32) : ::Leaf
    made = ::Leaf.new(value, 4)
    holder = ::Branch.new(9, made)
    holder.leaf(0).read(1)
    made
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

  def grow(value : ::Int32) : ::Branch
    leaf = ::Leaf.new(value, 1)
    made = ::Branch.new(7, leaf)
    made
  end

  # The setter replaces the caller's object with a fresh one.
  def regrow(other : ::Leaf, value : ::Int32) : ::Branch
    leaf = ::Leaf.new(value, 2)
    made = ::Branch.new(8, other)
    made.put(leaf, 0)
    made
  end

  # The setter replaces the fresh object with the caller's one.
  def graft(other : ::Leaf, value : ::Int32) : ::Branch
    leaf = ::Leaf.new(value, 3)
    made = ::Branch.new(10, leaf)
    made.put(other, 0)
    made
  end

  # Each arm returns a holder of another object.
  def either(other : ::Leaf, value : ::Int32) : ::Branch
    leaf = ::Leaf.new(value, 5)
    first = ::Branch.new(11, leaf)
    second = ::Branch.new(12, other)
    if value > 3
      second
    else
      first
    end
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

  # Three classes with three sizes. Both paths end at one leaf.
  def share(value : ::Int32) : ::Pair
    leaf = ::Leaf.new(value, 6)
    branch = ::Branch.new(13, leaf)
    made = ::Pair.new(branch, leaf)
    made
  end

  # The constructor takes a fresh object and the caller's one.
  def join(other : ::Leaf, value : ::Int32) : ::Pair
    leaf = ::Leaf.new(value, 7)
    branch = ::Branch.new(14, leaf)
    made = ::Pair.new(branch, other)
    made
  end
end

seed = Leaf.new(50, 51)
root = Branch.new(5, seed)
pair = Pair.new(root, seed)
copied = seed.copy(20)
puts(copied.add(1))
grown = root.grow(30)
puts(grown.leaf(0).read(1))
puts(grown.tag(0))
child = grown.leaf(0)
puts(child.add(2))
puts(grown.put(copied, 0))
puts(grown.leaf(0).read(0))
puts(child.read(0))
regrown = grown.regrow(seed, 40)
puts(regrown.leaf(0).read(0))
grafted = regrown.graft(seed, 60)
puts(grafted.leaf(0).read(0))
low = root.either(seed, 3)
high = root.either(seed, 4)
puts(low.leaf(0).read(0))
puts(high.leaf(0).read(0))
puts(low.tag(0))
puts(high.tag(0))
shared = pair.share(70)
twin = shared.right(0)
puts(twin.add(3))
puts(shared.left(0).leaf(0).read(0))
joined = shared.join(child, 80)
puts(child.add(4))
puts(joined.right(0).read(0))
puts(joined.left(0).leaf(0).read(0))
puts(joined.left(0).tag(0))
puts(seed.read(0))
