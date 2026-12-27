class Cells
  def initialize
    @cells = StaticArray(::Int32, 8).new(0)
  end

  # Each compound assignment evaluates its index once.
  def tally(start : ::Int32, step : ::Int32) : ::Int32
    index = start
    @cells[index] = 5
    @cells[index += 1] += 3
    @cells[index] *= step
    @cells[index] -= index
    @cells[index = 0] &+= (@cells[start + 1] += 2)
    @cells[-1] += (index += 7)
    @cells[index] &-= 1
    index * 1000 + @cells[0] * 100 + @cells[start + 1] * 10 + @cells[7]
  end

  # The index keeps its value if the right side assigns the variable.
  def moved(index : ::Int32) : ::Int32
    @cells[index] += (index = 3)
    @cells[index] += (index = 4) &+ (@cells[3] = 10)
    @cells[1] * 100 + @cells[3] * 10 + index
  end

  def sorted(left : ::Int32, right : ::Int32) : ::Int32
    @cells[left > right ? 0 : 1] = left
    @cells[left > right ? 1 : 0] = right
    @cells[0] &* 10 &+ @cells[1]
  end
end

class Assign
  def initialize(@n : ::Int32, @total : ::Int32)
  end

  def each(x : ::Int32, y : ::Int32) : ::Int32
    a = x
    a += y
    a -= 3
    a *= 2
    a //= y
    a %= 7
    a &+= 2147483647
    a &-= 5
    @n += a // 1000
    @total -= x
    @n &+= @total
    @n %= 1000
    a &+ @n
  end

  # The left side is read before the right side runs.
  def order(x : ::Int32) : ::Int32
    x += (x = 5)
    @n = 10
    @n -= (@n = 3) + (@n += 1)
    y = z = x
    y += z -= 1
    x &* 10000 &+ y &* 100 &+ z &* 10 &+ @n
  end

  def assigned_last(x : ::Int32) : ::Int32
    @total = x &+ 1
  end

  def compound_last(x : ::Int32) : ::Int32
    @total += x
  end

  # Euclid's algorithm on the parameters.
  def gcd(a : ::Int32, b : ::Int32) : ::Int32
    while b != 0
      rest = a % b
      a = b
      b = rest
    end
    a
  end

  def countdown(count : ::Int32, step : ::Int32) : ::Int32
    sum = 0
    while (count -= step) > 0
      sum += count
    end
    sum * 100 + count
  end

  def clamp(x : ::Int32, low : ::Int32, high : ::Int32) : ::Int32
    x < low ? low : x > high ? high : x
  end

  def sign(x : ::Int32) : ::Int32
    if x > 0
      1
    elsif x < 0
      -1
    else
      0
    end
  end

  def unlike(x : ::Int32, y : ::Int32) : ::Int32
    unless x == y
      @n += 1
      @n
    else
      @total += 1
      @total
    end
  end

  def skip(x : ::Int32) : ::Int32
    unless x > 3
      @n = 0
    end
    @n += 1 unless x == 5
    @n += 2 if x == 5
    @n
  end

  # A value from before the branch stays valid after it.
  def mixed(x : ::Int32, y : ::Int32) : ::Int32
    before = x &* 3
    sum = (x &+ y) &* (x > y ? (before += 1) : y) &+ (if y > x
      before -= 2
      before
    else
      7
    end)
    sum &* 100 &+ before
  end

  def both(x : ::Int32) : ::Int32
    if x > 0
      kept = 1
      other = 2
    else
      kept = 3
    end
    pick = x > 1 ? (late = 4) : (late = 5)
    kept * 100 + pick * 10 + late
  end

  # Conditional values and nested loops with every kind of assignment.
  def collatz(limit : ::Int32) : ::Int32
    best = 0
    start = 1
    while start <= limit
      value = start
      steps = 0
      while value != 1
        value = value % 2 == 0 ? value // 2 : value * 3 + 1
        steps += 1
      end
      best = steps > best ? steps : best
      start += 1
    end
    best
  end
end

cells = Cells.new
puts(cells.tally(1, 4))
puts(cells.moved(1))
puts(cells.sorted(3, 8))
puts(cells.sorted(8, 3))
assign = Assign.new(5, 20)
puts(assign.each(17, 4))
puts(assign.each(-17, -4))
puts(assign.order(3))
puts(assign.assigned_last(2147483647))
puts(assign.compound_last(9))
puts(assign.gcd(1071, 462))
puts(assign.gcd(-12, 18))
puts(assign.countdown(10, 3))
puts(assign.countdown(0, 1))
puts(assign.clamp(5, 1, 9))
puts(assign.clamp(-5, 1, 9))
puts(assign.clamp(15, 1, 9))
puts(assign.sign(4))
puts(assign.sign(-4))
puts(assign.sign(0))
puts(assign.unlike(1, 2))
puts(assign.unlike(2, 2))
puts(assign.skip(1))
puts(assign.skip(4))
puts(assign.skip(5))
puts(assign.mixed(3, 5))
puts(assign.mixed(5, 3))
puts(assign.both(2))
puts(assign.both(1))
puts(assign.both(0))
puts(assign.collatz(30))
