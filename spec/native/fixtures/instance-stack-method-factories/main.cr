# Int32 methods call factories. Each result, with every object that it holds,
# must last until the calling method returns.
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

  def churn(value : ::Int32) : ::Int32
    first = ::Leaf.new(value, 1)
    second = ::Leaf.new(value, 2)
    first.add(1)
    second.add(2)
    first.add(3)
  end

  def build(value : ::Int32) : ::Leaf
    made = ::Leaf.new(value, 5)
    made.add(1)
    made
  end

  # The caller cannot know which object it gets.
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

  # Only the last object leaves this method.
  def trim(value : ::Int32) : ::Leaf
    spare = ::Leaf.new(value, 8)
    holder = ::Branch.new(9, spare)
    spare.add(2)
    holder.leaf(0).read(1)
    made = ::Leaf.new(value, 9)
    made.add(3)
    made
  end

  # The first result is used after calls of every kind.
  def first(value : ::Int32) : ::Int32
    seed = ::Leaf.new(value, 1)
    made = seed.build(10)
    seed.churn(5)
    other = seed.pick(value)
    other.churn(6)
    other.add(1000)
    made.read(1)
  end

  # Each result creates the next one.
  def chain(value : ::Int32) : ::Int32
    seed = ::Leaf.new(value, 2)
    one = seed.build(value)
    two = one.build(20)
    three = two.pick(value)
    same = three
    one.add(300)
    seed.churn(7)
    same.add(2)
    three.read(0)
  end

  def both(base : ::Int32, value : ::Int32) : ::Int32
    seed = ::Leaf.new(base, 3)
    made = seed.trim(value)
    made.read(4)
  end

  # The results hold a parameter and a local object, and one is relinked.
  def holds(other : ::Leaf, value : ::Int32) : ::Int32
    leaf = ::Leaf.new(30, 9)
    twig = ::Branch.new(31, leaf)
    seed = ::Pair.new(twig, other)
    near = seed.join(leaf, value)
    far = near.join(other, 33)
    made = leaf.build(34)
    leaf.churn(12)
    far.turn(made, 0)
    far.right(0).read(5)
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

  def turn(other : ::Leaf, unused : ::Int32) : ::Int32
    @right = other
    4
  end

  # The result keeps the argument. The method in between calls factories too.
  def join(other : ::Leaf, value : ::Int32) : ::Pair
    inner = ::Leaf.new(value, 8)
    twig = ::Branch.new(value, inner)
    made = ::Pair.new(twig, other)
    inner.first(11)
    made
  end

  # Results in both arms of a choice and in a constructor.
  def linked(value : ::Int32) : ::Int32
    leaf = ::Leaf.new(value, 10)
    twig = ::Branch.new(40, leaf)
    made = leaf.pick(value)
    late = leaf.build(41)
    if value > 0
      twig.put(made, 0)
    else
      twig.put(late, 0)
    end
    leaf.churn(13)
    holder = ::Pair.new(twig, made)
    holder.left(0).leaf(0).read(0)
  end
end

seed = Leaf.new(50, 51)
other = Leaf.new(52, 53)
root = Branch.new(5, seed)
pair = Pair.new(root, seed)
puts(seed.first(3))
puts(seed.first(4))
puts(seed.chain(3))
puts(seed.chain(4))
puts(seed.both(60, 70))
puts(seed.holds(other, 32))
puts(pair.linked(0))
puts(pair.linked(2))
puts(pair.linked(5))
kept = pair.join(seed, 80)
lone = seed.pick(9)
puts(seed.churn(90))
puts(kept.left(0).tag(1))
puts(kept.left(0).leaf(0).read(2))
puts(kept.right(0).read(0))
puts(lone.read(0))
