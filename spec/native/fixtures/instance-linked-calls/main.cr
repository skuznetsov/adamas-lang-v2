# Int32 methods that call Int32 methods of the object in a field.
class Counter
  def initialize(@total : ::Int32, @steps : ::Int32)
  end

  def add(x : ::Int32) : ::Int32
    @steps &+= 1
    @total += x
  end

  def total : ::Int32
    @total
  end

  def steps : ::Int32
    @steps
  end

  def weigh(a : ::Int32, b : ::Int32, c : ::Int32) : ::Int32
    a &* 10_000 &+ b &* 100 &+ c
  end
end

class Meter
  def initialize(@counter : ::Counter, @limit : ::Int32)
  end

  def record(x : ::Int32) : ::Int32
    @counter.add(x)
  end

  # A call on self can reach the object too.
  def forms(x : ::Int32) : ::Int32
    @counter.add x
    record(x)
    self.record x
    @counter.total &* 100 &+ @counter.steps
  end

  # Arguments run from left to right, before the call.
  def order(x : ::Int32) : ::Int32
    @counter.weigh(@counter.add(x), @counter.total, record(x))
  end

  def fill(x : ::Int32) : ::Int32
    count = 0
    while @counter.add(x) < @limit
      count += 1
      next if @counter.steps % 3 == 0
      break if count > 6
    end
    count
  end

  # `&&` skips a call that it does not need.
  def guarded(x : ::Int32) : ::Int32
    return -1 if x > 0 && @counter.add(x) > @limit
    @limit = @counter.total
  end
end

# Both meters can have the same counter.
class Bench
  def initialize(@left : ::Meter, @right : ::Meter)
  end

  def both(x : ::Int32) : ::Int32
    first = @left.record(x)
    second = @right.record(x)
    first &* 1000 &+ second &* 10 &+ (@left.record(0) - first)
  end
end

class Cells
  def initialize
    @cells = StaticArray(::Int32, 8).new(0)
  end

  def get(index : ::Int32) : ::Int32
    @cells[index]
  end

  def put(index : ::Int32, value : ::Int32) : ::Int32
    @cells[index] = value
  end
end

class Table
  def initialize(@cells : ::Cells, @size : ::Int32)
  end

  def push(value : ::Int32) : ::Int32
    @cells.put(@size, value)
    @size += 1
  end

  def sort : ::Int32
    i = 1
    while i < @size
      value = @cells.get(i)
      j = i
      while j > 0 && @cells.get(j - 1) > value
        @cells.put(j, @cells.get(j - 1))
        j -= 1
      end
      @cells.put(j, value)
      i += 1
    end
    @size
  end

  def digits : ::Int32
    i = 0
    sum = 0
    while i < @size
      sum = sum * 10 + @cells.get(i)
      i += 1
    end
    sum
  end
end

counter = Counter.new(0, 0)
meter = Meter.new(counter, 40)
puts(meter.record(3))
puts(meter.forms(2))
puts(meter.order(1))
puts(meter.fill(5))
puts(meter.guarded(-4))
puts(meter.guarded(2))
puts(counter.total)

other = Meter.new(counter, 9)
shared = Bench.new(meter, other)
puts(shared.both(1))
spare = Counter.new(5, 0)
alone = Meter.new(spare, 9)
apart = Bench.new(meter, alone)
puts(apart.both(1))

cells = Cells.new
table = Table.new(cells, 0)
puts(table.push(5))
puts(table.push(2))
puts(table.push(9))
puts(table.push(1))
puts(table.push(5))
puts(table.sort)
puts(table.digits)
