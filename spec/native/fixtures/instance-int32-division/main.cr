class Divide
  def initialize(@n : ::Int32)
  end

  def quotient(x : ::Int32, y : ::Int32) : ::Int32
    x // y
  end

  def modulus(x : ::Int32, y : ::Int32) : ::Int32
    x % y
  end

  # All pairs of small operands with every sign.
  def digest(limit : ::Int32) : ::Int32
    seed = 17
    x = 0 - limit
    while x <= limit
      y = 0 - limit
      while y <= limit
        if y != 0
          seed = seed &* 31 &+ x // y
          seed = seed &* 31 &+ x % y
        end
        y = y + 1
      end
      x = x + 1
    end
    seed
  end

  # The divisors are literals.
  def literals(x : ::Int32) : ::Int32
    seed = x // 8 &+ x % 8 &* 3
    seed = seed &* 31 &+ x // -8 &+ x % -8 &* 3
    seed = seed &* 31 &+ x // 10 &+ x % 10 &* 3
    seed = seed &* 31 &+ x // -7 &+ x % -7 &* 3
    seed &* 31 &+ x // 1 &+ x % 1 &+ x % -1
  end

  def divisor(x : ::Int32, y : ::Int32) : ::Int32
    left = x
    right = y
    while right != 0
      rest = left % right
      left = right
      right = rest
    end
    left
  end

  # The operands are never negative here.
  def digits(x : ::Int32) : ::Int32
    sum = 0
    left = x
    while left > 0
      sum = sum + left % 10
      left = left // 10
    end
    sum
  end

  # Both operators have the precedence of `*` and group to the left.
  def mixed(x : ::Int32, y : ::Int32) : ::Int32
    @n = @n - x // y * 3 % 7
    @n
  end
end

divide = Divide.new(100)
puts(divide.quotient(5, 3))
puts(divide.quotient(-5, 3))
puts(divide.quotient(5, -3))
puts(divide.quotient(-5, -3))
puts(divide.quotient(-6, 3))
puts(divide.quotient(0, -3))
puts(divide.quotient(-2147483648, 1))
puts(divide.quotient(-2147483648, 2147483647))
puts(divide.quotient(2147483647, -2147483648))
puts(divide.quotient(-2147483648, -2147483648))
puts(divide.quotient(2147483647, -1))
puts(divide.modulus(5, 3))
puts(divide.modulus(-5, 3))
puts(divide.modulus(5, -3))
puts(divide.modulus(-5, -3))
puts(divide.modulus(-6, 3))
puts(divide.modulus(0, -3))
puts(divide.modulus(-2147483648, -1))
puts(divide.modulus(-2147483648, 2147483647))
puts(divide.modulus(2147483647, -2147483648))
puts(divide.modulus(7, -1))
puts(divide.digest(12))
puts(divide.literals(2147483647))
puts(divide.literals(-2147483648))
puts(divide.literals(-9))
puts(divide.divisor(84, 36))
puts(divide.divisor(-84, 36))
puts(divide.divisor(5, 0))
puts(divide.digits(2147483647))
puts(divide.mixed(17, 5))
puts(divide.mixed(-17, 5))
