class Pair
  def initialize(@a : ::Int32, @b : ::Int32)
  end

  # Each value reads the fields as the statements before it left them.
  def swap(add : ::Int32) : ::Int32
    old = @a
    @a = @b
    @b = old
    (@a &- @b) &+ add
  end

  def store(value : ::Int32) : ::Int32
    old = @a
    @a = value
    old
  end

  def larger(left : ::Int32, right : ::Int32) : ::Int32
    best = right
    if left > right
      best = left
    end
    best
  end

  def mix(x : ::Int32, y : ::Int32, z : ::Int32) : ::Int32
    sum = @a + x
    @b = sum &- y
    if sum > y
      last = z
      if @b > z
        last = last &+ @b
        @a = 1
      end
    else
      last = y &+ @b
    end
    sum = (last + @a) &+ @b
    sum &- (z &- 1)
  end

  # The operands of these bodies are not a field and then the parameter.
  def before(x : ::Int32) : ::Int32
    x &- @a
  end

  def both(x : ::Int32) : ::Int32
    @a + @b
  end

  def halves(x : ::Int32) : ::Int32
    @a = 100 if x > 5
    @b = @b + 1
    @b
  end

  def second(x : ::Int32, y : ::Int32) : ::Int32
    y
  end

  def seven(x : ::Int32) : ::Int32
    7
  end

  # This body keeps its fields out of memory.
  def plain(x : ::Int32) : ::Int32
    @a = @a &+ x
    @a + x
  end
end

pair = Pair.new(3, 40)
puts(pair.swap(100))
puts(pair.swap(100))
puts(pair.store(-8))
puts(pair.larger(4, -5))
puts(pair.larger(-2147483648, 2147483647))
puts(pair.mix(10, 1, 0))
puts(pair.mix(10, 5, 20))
puts(pair.mix(-10, 5, 20))
puts(pair.before(50))
puts(pair.both(0))
puts(pair.halves(5))
puts(pair.halves(6))
puts(pair.second(1, 2))
puts(pair.seven(1))
puts(pair.plain(4))
other = Pair.new(-1, 0)
puts(other.mix(2, 1, 0))
puts(other.before(-2147483648))
puts(pair.both(0))
