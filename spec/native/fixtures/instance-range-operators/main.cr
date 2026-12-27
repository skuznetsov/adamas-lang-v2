# Checked operations after comparisons. The spec lists which of them cannot
# overflow.
class Bounds
  def initialize(@n : ::Int32)
  end

  def below(x : ::Int32, limit : ::Int32) : ::Int32
    if x < limit
      @n = (x + 1) &+ (limit - 1)
    else
      @n = (limit + 1) &+ (x - 1)
    end
    @n
  end

  def at_most(x : ::Int32, limit : ::Int32) : ::Int32
    if x <= limit
      @n = (x + 1) &+ (limit - 1)
    else
      @n = (limit + 1) &+ (x - 1)
    end
    @n
  end

  def at_least(x : ::Int32, limit : ::Int32) : ::Int32
    if x >= limit
      @n = (limit + 1) &+ (x - 1)
    else
      @n = (x + 1) &+ (limit - 1)
    end
    @n
  end

  def equal(x : ::Int32) : ::Int32
    if x == 5
      @n = x * 429496729
    else
      @n = x * 2
    end
    @n
  end

  def unequal(x : ::Int32) : ::Int32
    if 5 != x
      @n = x + 2
    else
      @n = x * 429496729
      @n = x * 429496730
    end
    @n
  end

  # Here x is at least -8 and at most 7.
  def scaled(x : ::Int32) : ::Int32
    if x >= -8
      if x <= 7
        @n = (x * 268435456) &+ (x * 268435457)
        @n = @n &+ (x - 4) * (x - 5)
        @n = @n &+ (x - -2147483640) &+ (x - -2147483641)
        @n = @n &+ ((x + x) + 2147483633) &+ ((x + x) + 2147483634)
        @n = @n &+ ((x &+ 2147483647) - 1)
      end
    end
    @n
  end

  # Two negative values have a difference, but not always a sum or a product.
  def negative(x : ::Int32, y : ::Int32) : ::Int32
    if x < 0
      if y < 0
        @n = (x - y) &+ (x + y) &+ (x * y)
      end
    end
    @n
  end

  # The local has the value of the last iteration, or 0.
  def down(from : ::Int32) : ::Int32
    left = from
    while left > 0
      left = left - 1
    end
    left - 1
  end

  # A wrapped product has bounds only if it cannot wrap.
  def wrapped(x : ::Int32) : ::Int32
    if x > 0
      if x < 8
        @n = (x &* 268435456) + 268435455
        @n = @n &+ ((x &* 268435456) + 268435456)
        @n = @n &+ ((x &* 1073741824) - 1)
      end
    end
    @n
  end

  # A mask bounds any value. The other results have the bits of the operands.
  def masked(x : ::Int32, y : ::Int32) : ::Int32
    low = x & 5
    high = 24 & y
    @n = (low + 2147483642) &+ (low + 2147483643)
    @n = @n &+ ((low | high) + 2147483616) &+ ((low | high) + 2147483617)
    @n = @n &+ ((low ^ high) + 2147483616) &+ ((low ^ high) + 2147483617)
    @n &+ (((low | 8) + -2147483648) - 8) &+ (((low | 8) + -2147483648) - 9)
  end

  # A value that can be negative keeps its sign in some results.
  def signed(x : ::Int32, y : ::Int32) : ::Int32
    if x >= -6
      if x <= 3
        @n = (-x + 2147483641) &+ (-x + 2147483642)
        @n = @n &+ (~x + 2147483640) &+ (~x + 2147483641)
        @n = @n &+ ((x | 9) + 2147483632) &+ ((x | 9) + 2147483633)
        @n = @n &+ ((x ^ 9) - 2147483632) &+ ((x ^ 9) - 2147483633)
        @n = @n &+ ((x & -3) - 2147483640) &+ ((x & -3) - 2147483641)
        @n = @n &+ ((x & -3) + 2147483644) &+ ((x & -3) + 2147483645)
        @n = @n &+ ((x | -4) + -2147483642) &+ ((x | -4) + -2147483643)
        @n = @n &+ (-2147483648 - (x | -4)) &+ -(x | y)
      end
    end
    @n
  end
end

bounds = Bounds.new(0)
puts(bounds.below(2147483646, 2147483647))
puts(bounds.below(3, -2147483648))
puts(bounds.at_most(4, 4))
puts(bounds.at_most(2147483647, 2147483646))
puts(bounds.at_most(-2147483647, -2147483648))
puts(bounds.at_least(4, 4))
puts(bounds.at_least(-2147483648, -2147483647))
puts(bounds.equal(5))
puts(bounds.equal(-1073741824))
puts(bounds.unequal(2147483645))
puts(bounds.scaled(6))
puts(bounds.scaled(-7))
puts(bounds.scaled(8))
puts(bounds.negative(-1, -46340))
puts(bounds.negative(-1073741823, -2))
puts(bounds.negative(1, -2147483648))
puts(bounds.down(7))
puts(bounds.down(-2147483647))
puts(bounds.wrapped(5))
puts(bounds.wrapped(3))
puts(bounds.masked(-2, 24))
puts(bounds.masked(1, -1))
puts(bounds.signed(-1, -1))
puts(bounds.signed(2, -2147483647))
