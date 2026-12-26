# Constructors in methods take literals, Int32 parameters and one operation on
# them. Each argument is computed once, before its object exists.
class Counter
  def initialize(@n : ::Int32)
  end

  def read(delta : ::Int32) : ::Int32
    @n + delta
  end

  # A constructor with one field takes a literal.
  def fixed(value : ::Int32) : ::Int32
    made = ::Counter.new(-41)
    made.read(value)
  end

  def sum(value : ::Int32) : ::Int32
    made = ::Counter.new(value + 1)
    made.read(2)
  end

  # Neither operation traps, since the result wraps around.
  def wrap(value : ::Int32) : ::Int32
    made = ::Counter.new(value &+ 2147483647)
    made.read(1)
  end

  # Only the constructor uses the parameters.
  def differ(first : ::Int32, second : ::Int32) : ::Int32
    made = ::Counter.new(first &- second)
    made.read(0)
  end

  def constant(unused : ::Int32) : ::Counter
    made = ::Counter.new(7)
    made
  end

  def after(value : ::Int32) : ::Counter
    made = ::Counter.new(value + 10)
    made
  end

  # The factory drops one object and returns the other.
  def trimmed(value : ::Int32) : ::Counter
    spare = ::Counter.new(value + value)
    made = ::Counter.new(3 &- value)
    spare.sum(value)
    made
  end

  def chained(value : ::Int32) : ::Int32
    seed = ::Counter.new(value + 2)
    made = seed.after(value + 3)
    other = made.trimmed(value)
    other.sum(5)
    made.read(value)
  end
end

class Pair
  def initialize(@left : ::Int32, @right : ::Int32)
  end

  def left(delta : ::Int32) : ::Int32
    @left + delta
  end

  def right(delta : ::Int32) : ::Int32
    @right + delta
  end

  # Changes one field and leaves the other as the constructor set it.
  def settle(limit : ::Int32) : ::Int32
    if @left > limit
      @right = @right + limit
    else
      @left = @left &+ limit
    end
    @right
  end

  # Nothing reads the second field, but its argument is still computed.
  def half(first : ::Int32, second : ::Int32) : ::Int32
    made = ::Pair.new(second &- 4, first + second)
    made.left(1)
  end

  # Nothing uses the first object at all.
  def unused(first : ::Int32, second : ::Int32) : ::Int32
    spare = ::Pair.new(first + second, 1)
    made = ::Pair.new(first, second)
    made.right(5)
  end

  def settled(value : ::Int32, limit : ::Int32) : ::Int32
    made = ::Pair.new(value + 5, 2 &- value)
    made.settle(limit)
    made.left(100)
    made.settle(limit + 1)
    made.left(200)
  end

  def turned(value : ::Int32) : ::Pair
    made = ::Pair.new(value + 1, 52 &- value)
    made.settle(3)
    made
  end
end

class Branch
  def initialize(@tag : ::Int32, @pair : ::Pair)
  end

  def tag(delta : ::Int32) : ::Int32
    @tag + delta
  end

  def pair(unused : ::Int32) : ::Pair
    @pair
  end

  def put(other : ::Pair, unused : ::Int32) : ::Int32
    @pair = other
    3
  end

  # The arguments surround a reference to an earlier object.
  def linked(value : ::Int32) : ::Int32
    pair = ::Pair.new(value + 20, value &- 20)
    branch = ::Branch.new(value + 30, pair)
    branch.tag(value)
    pair.settle(value)
    branch.pair(0).right(value + 1)
  end

  def held(other : ::Pair, value : ::Int32) : ::Branch
    made = ::Branch.new(value &- 6, other)
    made.tag(1)
    made
  end

  # The link picks low when the value is not positive.
  def chosen(value : ::Int32, limit : ::Int32) : ::Int32
    low = ::Pair.new(value &- 1, 8)
    high = ::Pair.new(limit + 40, value + 9)
    branch = ::Branch.new(limit + 1, high)
    if value > 0
      branch.put(high, 0)
    else
      branch.put(low, 0)
    end
    branch.pair(0).left(limit)
    low.settle(limit)
    branch.pair(0).left(value + 2)
  end
end

counter = Counter.new(1)
pair = Pair.new(2, 3)
branch = Branch.new(4, pair)
puts(counter.fixed(1))
puts(counter.sum(5))
puts(counter.sum(-8))
puts(counter.wrap(3))
puts(counter.differ(4, 90))
puts(counter.chained(6))
puts(pair.half(7, 30))
puts(pair.unused(8, 9))
puts(pair.settled(10, 4))
puts(pair.settled(-10, 4))
puts(branch.linked(11))
puts(branch.linked(-11))
puts(branch.chosen(12, 6))
puts(branch.chosen(-12, 6))
puts(branch.chosen(-12, -20))
seven = counter.constant(0)
later = counter.after(70)
least = counter.trimmed(33)
turned = pair.turned(60)
owner = branch.held(turned, 80)
puts(seven.read(0))
puts(later.read(0))
puts(least.read(0))
puts(turned.left(0))
puts(turned.right(0))
puts(owner.tag(0))
puts(counter.read(0))
