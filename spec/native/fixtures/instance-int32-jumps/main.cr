class Table
  def initialize
    @cells = StaticArray(::Int32, 16).new(0)
  end

  # Fills the table with the squares of its indexes.
  def fill(count : ::Int32) : ::Int32
    index = 0
    until index == count || index == 16
      @cells[index] = index * index
      index += 1
    end
    index
  end

  def find(value : ::Int32) : ::Int32
    index = 0
    while index < 16
      return index if @cells[index] == value
      index += 1
    end
    -1
  end

  # Each arm of the search ends the method or goes on with half of the range.
  def search(value : ::Int32) : ::Int32
    low = 0
    high = 15
    while low <= high
      middle = (low + high) // 2
      found = @cells[middle]
      if found < value
        low = middle + 1
      elsif found > value
        high = middle - 1
      else
        return middle
      end
    end
    return -1 if low == 0
    0 - low - 1
  end

  # Adds the odd elements up to a limit.
  def odd(limit : ::Int32) : ::Int32
    sum = 0
    index = -1
    while index < 15
      index += 1
      value = @cells[index]
      next if value % 2 == 0
      break unless value <= limit
      sum += value
    end
    sum * 100 + index
  end
end

class Steps
  def initialize(@log : ::Int32)
  end

  def gcd(x : ::Int32, y : ::Int32) : ::Int32
    until y == 0
      rest = x % y
      x = y
      y = rest
    end
    x
  end

  def collatz(value : ::Int32) : ::Int32
    return 0 if value < 1
    steps = 0
    until value == 1
      steps += 1
      value = value % 2 == 0 ? value // 2 : value * 3 + 1
    end
    steps
  end

  # The inner loop ends with its own `break` and goes on with its own `next`.
  def primes(limit : ::Int32) : ::Int32
    count = 0
    value = 1
    while value < limit
      value += 1
      divisor = 1
      prime = 1
      while divisor * divisor < value
        divisor += 1
        next if value % divisor != 0 || divisor == value
        prime = 0
        break
      end
      next if prime == 0
      count += 1
      return 0 - count if count > 24
    end
    count
  end

  # Every path ends with a `return`.
  def sign(value : ::Int32) : ::Int32
    if value > 0
      return 1
    elsif value < 0
      return -1
    end
    return 0
  end

  def arms(x : ::Int32, y : ::Int32) : ::Int32
    if x > y
      return x if x > 100
      y
    else
      while x < y
        x += 3
        return x * 2 if x == 9
      end
      x
    end
  end

  # An arm that ends with a jump gives no value.
  def values(x : ::Int32, y : ::Int32) : ::Int32
    kept = x > 0 ? x : return y
    @log += if y > 0
              y
            else
              @log = 1
              return kept * 10
            end
    while y > 0
      y -= 1
      kept += y % 3 == 0 ? next : y == 1 ? break : 100
      kept += 1
    end
    @log * 1000 + kept
  end

  # The value of a `return` runs before the jump, and only then.
  def order(x : ::Int32) : ::Int32
    @log = 1
    return (@log = @log * 10 + 2) if (@log = @log * 10 + 3) > x
    return (@log = @log * 10 + 4) unless (@log = @log * 10 + 5) > x || (@log = @log * 10 + 6) < x
    @log = @log * 10 + 7
  end

  def log(x : ::Int32) : ::Int32
    @log + x
  end

  # Only a jump leaves a loop with the condition `true`.
  def root(value : ::Int32) : ::Int32
    low = 0
    high = 46341
    while true
      middle = (low + high) // 2
      break if middle == low
      if middle * middle <= value
        low = middle
      else
        high = middle
      end
    end
    low
  end

  # Without a `break`, such a loop can be the last statement.
  def multiple(x : ::Int32, y : ::Int32) : ::Int32
    while true
      x += 1
      next if x % y != 0
      return x
    end
  end

  # An `if` around a loop without `break` keeps the locals from before it.
  def settle(x : ::Int32) : ::Int32
    step = 1
    if x > 5
      while true
        return step if x > 90
        x += step
        step += 1
      end
    else
      step = x - 2
    end
    step
  end

  # The local has a value after the loop, because every `break` follows the
  # assignment in the condition.
  def last(x : ::Int32, y : ::Int32) : ::Int32
    until (seen = x * y) > 50
      x += 1
      break if x > 8
      y += 1 if seen % 2 == 0
    end
    seen
  end
end

table = Table.new
puts(table.fill(20))
puts(table.find(49))
puts(table.find(50))
puts(table.search(0))
puts(table.search(196))
puts(table.search(200))
puts(table.odd(60))
puts(table.odd(1000))
steps = Steps.new(0)
puts(steps.gcd(1071, 462))
puts(steps.gcd(5, 0))
puts(steps.collatz(27))
puts(steps.collatz(-3))
puts(steps.primes(50))
puts(steps.primes(1000))
puts(steps.sign(9))
puts(steps.sign(-9))
puts(steps.sign(0))
puts(steps.arms(200, 1))
puts(steps.arms(20, 1))
puts(steps.arms(0, 20))
puts(steps.arms(1, 9))
puts(steps.values(-1, 5))
puts(steps.values(3, 0))
puts(steps.values(3, 9))
puts(steps.order(10))
puts(steps.log(0))
puts(steps.order(100))
puts(steps.log(0))
puts(steps.order(2000))
puts(steps.log(0))
puts(steps.last(1, 3))
puts(steps.last(7, 9))
puts(steps.last(0, 0))
puts(steps.root(1000000))
puts(steps.root(2147483647))
puts(steps.root(0))
puts(steps.multiple(100, 7))
puts(steps.multiple(-1, 5))
puts(steps.settle(6))
puts(steps.settle(-2))
