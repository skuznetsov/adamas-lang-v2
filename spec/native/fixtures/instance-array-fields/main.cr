# Zero-filled Int32 arrays that live inside their objects.
class Table
  def initialize
    @items = StaticArray(::Int32, 8).new(0)
  end

  def get(index : ::Int32) : ::Int32
    @items[index]
  end

  # A store has the value that it stored.
  def mark(index : ::Int32) : ::Int32
    @items[index] = index + 100
  end

  def last(unused : ::Int32) : ::Int32
    @items[-1]
  end

  # A negative index counts from the end.
  def back(count : ::Int32) : ::Int32
    @items[0 &- count]
  end

  def follow(index : ::Int32) : ::Int32
    @items[@items[index]]
  end

  # The index is known before the stored value changes its source.
  def order(value : ::Int32) : ::Int32
    @items[0] = 2
    @items[@items[0]] = (@items[0] = value)
    @items[(@items[1] = 3)] = @items[1] + 40
    @items[4] = @items[-3] = value + 1
    @items[2] &+ @items[3] &+ @items[4] &+ @items[5]
  end

  def fill(limit : ::Int32) : ::Int32
    index = 0
    while limit > index
      @items[index] = index + 2
      index = index + 1
    end
    @items[limit &- 1]
  end
end

# The arrays follow the other fields. Each has its own length.
class Sieve
  def initialize(@found : ::Int32, @table : ::Table)
    @flags = StaticArray(::Int32, 64).new(0)
    @one = StaticArray(::Int32, 1).new(0)
    @sums = StaticArray(::Int32, 3).new(0)
  end

  def table(unused : ::Int32) : ::Table
    @table
  end

  def primes(limit : ::Int32) : ::Int32
    @found = 0
    number = 2
    while limit > number
      if 1 > @flags[number]
        @found = @found + 1
        @sums[-1] = @sums[2] + number
        multiple = number + number
        while limit > multiple
          @flags[multiple] = 1
          multiple = multiple + number
        end
      end
      number = number + 1
    end
    @found
  end

  def total(scale : ::Int32) : ::Int32
    @one[0] = @one[-1] + scale
    if @one[0] > 5
      @sums[0] = @found
    else
      @sums[1] = @found
    end
    (@sums[0] + @sums[1]) + @sums[2]
  end

  # This method creates another object, so its receiver keeps the arrays.
  def fresh(value : ::Int32) : ::Int32
    own = ::Plain.new(value, 4)
    own.sum(1)
  end
end

class Plain
  def initialize(@a : ::Int32, @b : ::Int32)
  end

  def sum(delta : ::Int32) : ::Int32
    @a + delta
  end
end

table = Table.new
puts(table.get(7))
puts(table.mark(7))
puts(table.last(0))
puts(table.back(1))
puts(table.back(8))
puts(table.follow(3))
puts(table.order(6))
puts(table.follow(0))
puts(table.fill(8))
puts(table.follow(4))
puts(table.back(3))
other = Table.new
puts(other.get(2))
sieve = Sieve.new(9, table)
puts(sieve.total(5))
puts(sieve.primes(64))
puts(sieve.total(1))
puts(sieve.fresh(20))
puts(sieve.table(0).get(1))
puts(sieve.table(0).mark(1))
puts(table.get(1))
