class Calc
  def initialize(@n : ::Int32)
  end

  # One bit for each comparison that holds.
  def compared(x : ::Int32, y : ::Int32) : ::Int32
    bits = 0
    if x > y
      bits = bits + 1
    end
    if x >= y
      bits = bits + 2
    end
    if x < y
      bits = bits + 4
    end
    if x <= y
      bits = bits + 8
    end
    if x == y
      bits = bits + 16
    end
    if x != y
      bits = bits + 32
    end
    bits
  end

  # One digit for each loop.
  def rounds(limit : ::Int32) : ::Int32
    digits = 0
    turn = 0
    while turn < limit
      turn = turn + 1
      digits = digits + 1
    end
    while turn >= 1
      turn = turn - 1
      digits = digits + 10
    end
    while turn != limit
      turn = turn + 1
      digits = digits + 100
    end
    while turn == limit
      turn = -1
      digits = digits + 1000
    end
    digits
  end

  def factorial(x : ::Int32) : ::Int32
    product = 1
    factor = 2
    while factor <= x
      product = product * factor
      factor = factor + 1
    end
    product
  end

  def divisor(x : ::Int32, y : ::Int32) : ::Int32
    left = x
    right = y
    while left != right
      if left < right
        right = right - left
      else
        left = left - right
      end
    end
    left
  end

  def difference(x : ::Int32, y : ::Int32) : ::Int32
    x - y
  end

  def product(x : ::Int32, y : ::Int32) : ::Int32
    x * y
  end

  # A product binds tighter than a difference.
  def mixed(x : ::Int32) : ::Int32
    @n = @n - x * 3 - 1
    @n * x &- 2
  end

  def wrapped_product(x : ::Int32, y : ::Int32) : ::Int32
    x &* y
  end

  # A wrapped product binds tighter than a wrapped sum.
  def scrambled(x : ::Int32, y : ::Int32) : ::Int32
    seed = y &+ @n &* x
    turn = 0
    while turn < 4
      seed = 12345 &+ seed &* 1103515245
      turn = turn + 1
    end
    seed
  end
end

calc = Calc.new(10)
puts(calc.compared(4, 3))
puts(calc.compared(3, 4))
puts(calc.compared(4, 4))
puts(calc.compared(-2147483648, 2147483647))
puts(calc.compared(2147483647, -2147483648))
puts(calc.rounds(3))
puts(calc.rounds(0))
puts(calc.factorial(12))
puts(calc.divisor(84, 36))
puts(calc.difference(-2147483648, 0))
puts(calc.difference(-1, -2147483648))
puts(calc.difference(3, 5))
puts(calc.product(46340, 46340))
puts(calc.product(-65536, 32768))
puts(calc.product(-2147483647, -1))
puts(calc.mixed(4))
puts(calc.mixed(-2))
puts(calc.wrapped_product(46341, 46341))
puts(calc.wrapped_product(-2147483648, -1))
puts(calc.wrapped_product(3, -5))
puts(calc.scrambled(1, 0))
puts(calc.scrambled(2147483647, -1))
