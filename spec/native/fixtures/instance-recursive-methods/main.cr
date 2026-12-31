# Int32 and Bool methods that call themselves, directly or through others.
class Counter
  def initialize(@calls : ::Int32)
  end

  def calls : ::Int32
    @calls
  end

  def fibonacci(n : ::Int32) : ::Int32
    @calls += 1
    n < 2 ? n : fibonacci(n - 1) + fibonacci(n - 2)
  end

  def divisor(a : ::Int32, b : ::Int32) : ::Int32
    b == 0 ? a : divisor(b, a % b)
  end

  # The second argument is a recursive call too.
  def ackermann(m : ::Int32, n : ::Int32) : ::Int32
    return n + 1 if m == 0
    return ackermann(m - 1, 1) if n == 0
    ackermann(m - 1, ackermann(m, n - 1))
  end

  # Two methods that return a Bool call each other.
  def even?(n : ::Int32) : ::Bool
    n == 0 || odd?(n - 1)
  end

  def odd?(n : ::Int32) : ::Bool
    n != 0 && even?(n - 1)
  end

  def parity(n : ::Int32) : ::Int32
    even?(n) ? 2 : 1
  end

  # Each call has its own local. The field is one for all of them.
  def nest(n : ::Int32) : ::Int32
    own = n &* 10
    @calls += 1
    inner = n > 0 ? nest(n - 1) : 0
    own &+ inner &* 2 &+ @calls
  end

  # Main calls each of these three, and each one leads to the other two.
  def first(n : ::Int32) : ::Int32
    n < 1 ? 1 : second(n - 1) + 1
  end

  def second(n : ::Int32) : ::Int32
    n < 1 ? 2 : third(n - 1) * 2
  end

  def third(n : ::Int32) : ::Int32
    n < 1 ? 3 : first(n - 1) + second(n - 1)
  end

  # Calls in a loop, with a Bool that changes on the way.
  def spread(n : ::Int32, up : ::Bool) : ::Int32
    total = up ? n : -n
    step = 0
    while step < n
      total += spread(step, !up)
      step += 1
    end
    total
  end

  # Only the outer call stops this loop.
  def search(n : ::Int32, wanted : ::Int32) : ::Int32
    while true
      return n if divisor(n, wanted) == wanted
      return -1 if n > 60
      n += 1
      return search(n, wanted) if n % 2 == 0
    end
  end
end

# The links form a ring, so the depth ends the walk.
class Branch
  def initialize(@value : ::Int32)
    @next = self
  end

  def join(branch : ::Branch, unused : ::Int32) : ::Int32
    @next = branch
    0
  end

  def total(depth : ::Int32) : ::Int32
    return @value if depth == 0
    @next.total(depth - 1) + @value * 10
  end

  # The object below can be this one, so the last read is a new one.
  def deepen(depth : ::Int32, x : ::Int32) : ::Int32
    before = @value
    below = depth == 0 ? 0 : @next.deepen(depth - 1, x + 1) + @next.deepen(depth - 1, x + 2)
    @value += x
    below + @value - before
  end
end

class Sorter
  def initialize
    @items = StaticArray(::Int32, 32).new(0)
  end

  def fill(count : ::Int32, seed : ::Int32) : ::Int32
    index = 0
    while index < count
      seed = seed &* 1_103_515_245 &+ 12_345
      @items[index] = (seed >> 16) % 100
      index += 1
    end
    count
  end

  # Quicksort of the items from `low` to `high`.
  def sort(low : ::Int32, high : ::Int32) : ::Int32
    return 0 if low >= high
    pivot = @items[high]
    split = low
    index = low
    while index < high
      item = @items[index]
      if item < pivot
        @items[index] = @items[split]
        @items[split] = item
        split += 1
      end
      index += 1
    end
    @items[high] = @items[split]
    @items[split] = pivot
    sort(low, split - 1) + sort(split + 1, high) + 1
  end

  def sorted?(index : ::Int32, count : ::Int32) : ::Bool
    index + 1 >= count || (@items[index] <= @items[index + 1] && sorted?(index + 1, count))
  end

  def check(count : ::Int32) : ::Int32
    sorted?(0, count) ? @items[0] * 1000 + @items[count - 1] : -1
  end
end

counter = Counter.new(0)
puts(counter.fibonacci(15))
puts(counter.calls)
puts(counter.divisor(1071, 462))
puts(counter.divisor(-12, 18))
puts(counter.ackermann(2, 3))
puts(counter.parity(10))
puts(counter.parity(7))
puts(counter.nest(4))
puts(counter.first(7))
puts(counter.second(7))
puts(counter.third(7))
puts(counter.spread(5, true))
puts(counter.spread(5, false))
puts(counter.search(1, 7))
puts(counter.search(50, 49))
branch = Branch.new(1)
puts(branch.total(3))
puts(branch.deepen(3, 1))
other = Branch.new(20)
puts(branch.join(other, 0))
puts(branch.total(3))
puts(other.join(branch, 0))
puts(branch.total(5))
puts(branch.deepen(4, 1))
puts(other.total(1))
sorter = Sorter.new
puts(sorter.fill(32, 7))
puts(sorter.check(32))
puts(sorter.sort(0, 31))
puts(sorter.check(32))
puts(sorter.check(1))
