# Factories choose links by two Int32 parameters that do not depend on each
# other. A read of the wrong leaf traps.
class Leaf
  def initialize(@n : ::Int32)
  end

  def read(delta : ::Int32) : ::Int32
    @n + delta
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
  def mix(other : ::Leaf, first : ::Int32, second : ::Int32) : ::Branch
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
end

class Stem
  def initialize(@branch : ::Branch)
  end

  def branch(unused : ::Int32) : ::Branch
    @branch
  end

  def hold(other : ::Branch, unused : ::Int32) : ::Int32
    @branch = other
    2
  end

  # The read passes both choices. It finds the big leaf only if both are true.
  # The result does not hold the stem that it starts from.
  def cross(first : ::Int32, other : ::Branch, second : ::Int32) : ::Stem
    big = ::Leaf.new(2147483647)
    small = ::Leaf.new(2)
    near = ::Branch.new(first, small)
    far = ::Branch.new(second, small)
    spare = ::Stem.new(far)
    stem = ::Stem.new(near)
    if first > 3
      spare.hold(near, 0)
    else
      spare.hold(far, 0)
    end
    if second > 3
      near.put(big, 0)
    else
      near.put(small, 0)
    end
    spare.branch(0).leaf(0).read(1)
    stem
  end
end

seed = ::Leaf.new(3)
base = ::Branch.new(4, seed)
root = ::Stem.new(base)
one = base.mix(seed, 9, 1)
two = base.mix(seed, 1, 5)
low = root.cross(3, base, 4)
high = root.cross(4, base, 3)
none = root.cross(0, base, 0)
puts(one.tag(0))
puts(one.leaf(0).read(10))
puts(two.tag(0))
puts(two.leaf(0).read(20))
puts(low.branch(0).tag(0))
puts(low.branch(0).leaf(0).read(0))
puts(high.branch(0).tag(0))
puts(high.branch(0).leaf(0).read(40))
puts(none.branch(0).tag(0))
puts(none.branch(0).leaf(0).read(50))
