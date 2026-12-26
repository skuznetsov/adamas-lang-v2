# Factories call factories. Every object that a factory creates, also through
# another factory, must last as long as the object that it returns.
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

  # The results of both calls end unused.
  def twice(value : ::Int32) : ::Leaf
    made = ::Leaf.new(value, 8)
    one = made.build(value + 1)
    two = one.pick(value)
    two.churn(4)
    two.add(5)
    made.add(100)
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

  # The result holds an object that another factory chose, or the parameter.
  def grow(other : ::Leaf, value : ::Int32) : ::Branch
    seed = ::Leaf.new(value, 9)
    made = ::Branch.new(value, other)
    chosen = seed.pick(value)
    late = chosen.build(value + 10)
    late.add(7)
    if value > 1
      made.put(chosen, 0)
    else
      made.put(other, 0)
    end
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

  def turn(other : ::Leaf, unused : ::Int32) : ::Int32
    @right = other
    4
  end

  # Both fields hold results. The parameter goes on to another factory.
  def join(other : ::Leaf, value : ::Int32) : ::Pair
    inner = ::Leaf.new(value, 10)
    twig = ::Branch.new(value, inner)
    left = twig.grow(other, value)
    right = inner.twice(value &+ 20)
    made = ::Pair.new(left, right)
    made
  end

  # Three levels. The call is between the two objects that can be returned.
  def either(other : ::Leaf, value : ::Int32) : ::Pair
    seed = ::Leaf.new(value, 11)
    twig = ::Branch.new(value, other)
    first = ::Pair.new(twig, seed)
    near = first.join(seed, value)
    late = seed.build(value + 30)
    grown = twig.grow(late, value)
    second = ::Pair.new(grown, late)
    near.turn(late, 0)
    first.turn(late, 0)
    late.add(40)
    if value > 3
      second
    else
      first
    end
  end

  def total(other : ::Leaf, value : ::Int32) : ::Int32
    leaf = ::Leaf.new(value, 12)
    twig = ::Branch.new(value, leaf)
    seed = ::Pair.new(twig, other)
    made = seed.either(leaf, value)
    more = leaf.twice(value)
    made.turn(more, 0)
    seed.turn(more, 0)
    leaf.churn(50)
    leaf.churn(51)
    more.add(60)
    seed.right(0).read(5)
  end
end

seed = Leaf.new(50, 51)
root = Branch.new(5, seed)
pair = Pair.new(root, seed)
puts(pair.total(seed, 2))
puts(pair.total(seed, 7))
near = pair.join(seed, 1)
far = pair.join(seed, 4)
low = pair.either(seed, 3)
high = pair.either(seed, 6)
lone = seed.twice(70)
puts(seed.churn(90))
puts(near.left(0).tag(1))
puts(near.left(0).leaf(0).read(0))
puts(near.right(0).read(0))
puts(far.left(0).tag(1))
puts(far.left(0).leaf(0).read(0))
puts(far.right(0).read(0))
puts(low.left(0).tag(1))
puts(low.left(0).leaf(0).read(0))
puts(low.right(0).read(0))
puts(high.left(0).tag(1))
puts(high.left(0).leaf(0).read(0))
puts(high.right(0).read(0))
puts(lone.read(0))
