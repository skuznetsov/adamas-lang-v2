# Int32 methods with `while` loops over Int32 locals and fields.
class Pair
  def initialize(@a : ::Int32, @b : ::Int32)
  end

  def read(delta : ::Int32) : ::Int32
    @a + delta
  end

  # Both fields change in each round. The loop can run zero times.
  def fibonacci(count : ::Int32) : ::Int32
    left = count
    while left > 0
      sum = @a &+ @b
      @a = @b
      @b = sum
      left = left &- 1
    end
    @a
  end

  # The values decide each branch.
  def gcd(unused : ::Int32) : ::Int32
    high = @a
    low = @b
    while low > 0
      if high > low
        high = high &- low
      else
        swap = high
        high = low
        low = low &- swap
      end
    end
    high
  end

  def rows(count : ::Int32) : ::Int32
    total = 0
    row = count
    while row > 0
      column = row
      while column > 0
        total = total + @a
        column = column &- 1
      end
      row = row &- 1
    end
    total + @b
  end

  def walk(limit : ::Int32) : ::Int32
    position = 0
    while (limit &+ 1) > position + 1
      if position > 7
        @a = @a &+ 3
        kind = 3
      elsif position > 3
        @b = position
        kind = 2
      else
        kind = 1
      end
      if 2 > position
        @a = @a &- kind
      end
      @b + position
      position = position + 1
    end
    @a + @b &+ position
  end

  def made(count : ::Int32) : ::Pair
    own = ::Pair.new(count, 1)
    own.fibonacci(count)
    own
  end
end

class Cell
  def initialize(@n : ::Int32, @pair : ::Pair)
  end

  def pair(unused : ::Int32) : ::Pair
    @pair
  end

  # The other field of this object holds a reference.
  def down(limit : ::Int32) : ::Int32
    while @n > limit
      @n = @n &- 3
    end
    @n
  end

  # The loop changes fields that a later call reads.
  def fresh(count : ::Int32) : ::Int32
    own = ::Pair.new(0, 1)
    own.fibonacci(count)
    own.read(100)
  end

  def linked(count : ::Int32) : ::Int32
    inner = ::Pair.new(count, 4)
    own = ::Cell.new(20, inner)
    own.down(count)
    own.pair(0).read(count)
    own.down(2)
  end

  def straight(delta : ::Int32) : ::Int32
    own = ::Pair.new(5, 1)
    own.read(delta)
  end
end

pair = Pair.new(0, 1)
puts(pair.fibonacci(0))
puts(pair.fibonacci(10))
puts(pair.read(1))
puts(pair.fibonacci(90))
divided = Pair.new(1071, 462)
puts(divided.gcd(0))
puts(divided.read(0))
counted = Pair.new(3, 1000)
puts(counted.rows(0))
puts(counted.rows(9))
puts(counted.walk(0))
puts(counted.walk(1))
puts(counted.walk(11))
cell = Cell.new(50, pair)
puts(cell.down(100))
puts(cell.down(7))
puts(cell.fresh(12))
puts(cell.linked(6))
puts(cell.straight(2))
puts(pair.made(6).read(0))
puts(cell.pair(0).read(0))
