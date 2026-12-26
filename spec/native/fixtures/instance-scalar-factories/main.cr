# Factories take several Int32 parameters and no reference. Every object that
# they return or link is their own. A read of the wrong leaf traps.
class Leaf
  def initialize(@n : ::Int32)
  end

  def read(delta : ::Int32) : ::Int32
    @n + delta
  end

  # Both parameters go into fields. Neither guards a choice.
  def sum(first : ::Int32, second : ::Int32) : ::Leaf
    made = ::Leaf.new(first + second)
    made
  end

  # The two choices use different parameters.
  def pick(first : ::Int32, second : ::Int32, third : ::Int32) : ::Leaf
    low = ::Leaf.new(second)
    high = ::Leaf.new(third)
    if first > 2
      high
    else
      low
    end
  end
end

class Branch
  def initialize(@tag : ::Int32, @leaf : ::Leaf)
  end

  def tag(delta : ::Int32) : ::Int32
    @tag + delta
  end

  def leaf(unused : ::Int32) : ::Leaf
    @leaf
  end

  def put(other : ::Leaf, unused : ::Int32) : ::Int32
    @leaf = other
    1
  end

  # Both choices compare with the same number. Only the second is read.
  def mix(first : ::Int32, second : ::Int32) : ::Branch
    big = ::Leaf.new(2147483647)
    small = ::Leaf.new(1)
    left = ::Branch.new(first, big)
    right = ::Branch.new(second, small)
    if first > 5
      left.put(big, 0)
    else
      left.put(small, 0)
    end
    if second > 5
      right.put(big, 0)
    else
      right.put(small, 0)
    end
    right.leaf(0).read(1)
    right
  end

  # The link depends on one parameter, the result on the other.
  def turn(first : ::Int32, second : ::Int32) : ::Branch
    small = ::Leaf.new(first)
    large = ::Leaf.new(second)
    near = ::Branch.new(first, small)
    far = ::Branch.new(second, large)
    if first > 0
      near.put(large, 0)
    else
      near.put(small, 0)
    end
    if second > 0
      near
    else
      far
    end
  end

  # A factory calls another one twice and links to one of the results.
  def pair(first : ::Int32, second : ::Int32) : ::Branch
    seed = ::Leaf.new(1)
    low = seed.sum(first, second)
    high = seed.pick(second, first, 70)
    made = ::Branch.new(5, seed)
    if second > 3
      made.put(high, 0)
    else
      made.put(low, 0)
    end
    made
  end

  # Neither parameter has a use.
  def idle(first : ::Int32, second : ::Int32) : ::Branch
    leaf = ::Leaf.new(80)
    made = ::Branch.new(81, leaf)
    made
  end

  # An Int32 method calls such a factory and drops the result.
  def probe(first : ::Int32, second : ::Int32) : ::Int32
    seed = ::Leaf.new(first)
    host = ::Branch.new(second, seed)
    made = host.turn(second, first)
    made.tag(first)
  end
end

seed = ::Leaf.new(3)
base = ::Branch.new(4, seed)
total = seed.sum(20, 22)
low = seed.pick(2, 31, 32)
high = seed.pick(3, 31, 32)
one = base.mix(9, 1)
two = base.mix(1, 5)
both = base.turn(6, 7)
kept = base.turn(0, 8)
other = base.turn(9, 0)
joined = base.pair(total.read(1), 3)
split = base.pair(40, base.tag(3))
still = base.idle(0, 2147483647)
puts(joined.leaf(0).read(0))
puts(split.leaf(0).read(0))
puts(split.tag(0))
puts(still.leaf(0).read(0))
puts(total.read(0))
puts(low.read(0))
puts(high.read(0))
puts(one.tag(0))
puts(one.leaf(0).read(10))
puts(two.tag(0))
puts(two.leaf(0).read(20))
puts(both.tag(0))
puts(both.leaf(0).read(100))
puts(kept.tag(0))
puts(kept.leaf(0).read(100))
puts(other.tag(0))
puts(other.leaf(0).read(100))
puts(base.probe(11, 12))
puts(base.probe(0, 13))
