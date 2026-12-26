# Additions after comparisons and array accesses. The spec lists which of
# them cannot overflow.
class Table
  def initialize
    @items = StaticArray(::Int32, 8).new(0)
  end

  def set(index : ::Int32, value : ::Int32) : ::Int32
    @items[index] = value
    value
  end

  # The access bounds the index, also when it counts from the end.
  def access(index : ::Int32) : ::Int32
    @items[index] + (index + index)
  end

  # The bound of step holds in the inner loop. Those of place and turn come
  # from their own loop heads.
  def nested(limit : ::Int32, step : ::Int32) : ::Int32
    turn = 0
    found = @items[step]
    while limit > turn
      place = step + step
      while limit > place
        @items[place] = turn
        place = place + step
      end
      turn = turn + 1
    end
    found
  end

  def compared(limit : ::Int32, value : ::Int32) : ::Int32
    result = @items[7]
    if limit > value
      result = value + 1
    else
      result = limit + 1
    end
    if limit > value
      result = value + 2
    end
    if value > 2147483645
      result = 0
    else
      result = value + 2
    end
    if value > 0
      result = value &- 1
      result = result + 1
    end
    result
  end

  # The local is at most 100 after both arms.
  def joined(first : ::Int32, second : ::Int32) : ::Int32
    chosen = 100
    if first > second
      chosen = first
      @items[first] = second
    end
    (chosen + 2147483547) &+ (chosen + 2147483548)
  end

  # Only one arm has an access.
  def one_arm(index : ::Int32, choice : ::Int32) : ::Int32
    found = 0
    if choice > 0
      found = @items[index]
    end
    index + index
  end

  # The inner loop can run zero times.
  def skipped(index : ::Int32, count : ::Int32) : ::Int32
    turn = 0
    while count > turn
      turn = @items[index] &+ 8
    end
    index + index
  end

  # The local no longer holds the index.
  def replaced(start : ::Int32) : ::Int32
    index = start
    index = @items[index]
    index + 1
  end

  # The first iteration adds 1 and 1, the next one adds the stored value.
  def carried(count : ::Int32) : ::Int32
    value = 1
    turn = 0
    twice = 0
    while count > turn
      twice = value + value
      value = @items[turn]
      turn = turn + 1
    end
    twice
  end

  # After the loop its condition is false.
  def after(extra : ::Int32) : ::Int32
    index = 2147483600
    while 2147483647 > index
      index = index + 1
    end
    index + extra
  end

  # The access bounds the difference, which wraps.
  def difference(index : ::Int32) : ::Int32
    found = @items[index &- 2147483647]
    index + 1
  end

  # The inner sum wraps, so it can be the largest Int32.
  def wrapped(index : ::Int32) : ::Int32
    found = @items[index]
    (index &+ 2147483647) + 1
  end

  def total(count : ::Int32) : ::Int32
    sum = 0
    index = 0
    while count > index
      sum = sum + @items[index]
      index = index + 1
    end
    sum
  end
end

class Counter
  def initialize(@count : ::Int32)
  end

  # Another read of a field can give another value.
  def field(limit : ::Int32) : ::Int32
    turn = 0
    while limit > @count
      @count = limit
      turn = turn + 1
    end
    @count + turn
  end
end

table = Table.new
puts(table.access(-3))
puts(table.nested(8, 1))
puts(table.nested(8, 3))
puts(table.compared(5, 3))
puts(table.compared(3, 5))
puts(table.compared(-7, -2147483648))
puts(table.joined(-8, -9))
puts(table.one_arm(3, 1))
puts(table.skipped(3, 1))
puts(table.set(2, 40))
puts(table.replaced(2))
puts(table.carried(3))
puts(table.after(0))
puts(table.difference(2147483646))
puts(table.wrapped(1))
puts(table.total(8))
counter = Counter.new(5)
puts(counter.field(6))
