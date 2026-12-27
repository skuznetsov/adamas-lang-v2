# Methods that return a Bool. Int32 methods call them on their own object and
# on the object in a field.
class Span
  def initialize(@low : ::Int32, @high : ::Int32)
  end

  def cover?(x : ::Int32) : ::Bool
    x >= @low && x <= @high
  end

  def empty? : ::Bool
    @low > @high
  end

  def full? : ::Bool
    !empty?
  end

  def touch?(low : ::Int32, high : ::Int32) : ::Bool
    cover?(low) || cover?(high) || (low < @low && high > @high)
  end

  def grow?(x : ::Int32) : ::Bool
    return false if cover?(x)
    if x < @low
      @low = x
    else
      @high = x
    end
    true
  end

  # A call whose result is not used still runs.
  def grow_both(x : ::Int32) : ::Int32
    grow?(x)
    grow?(-x)
    @high - @low
  end

  def width(unit : ::Int32) : ::Int32
    full? ? (@high - @low) * unit : -1
  end

  # Each arm gives a Bool.
  def side?(x : ::Int32) : ::Bool
    if x < @low
      false
    elsif x > @high
      true
    else
      x + x > @low + @high
    end
  end

  def pick?(x : ::Int32) : ::Bool
    unless empty?
      return x == 0 ? full? : !cover?(x)
    end
    (x != 1)
  end

  # A Bool method can use locals, loops and early returns.
  def square?(x : ::Int32) : ::Bool
    root = 0
    while root * root < x
      root += 1
    end
    root * root == x
  end

  def digits(a : ::Int32, b : ::Int32) : ::Int32
    sum = cover?(a) ? 1 : 0
    sum += 10 if touch?(a, b)
    sum += 100 unless side?(b)
    sum += 1000 if pick?(a) && !pick?(b)
    sum += 10_000 if square?(a) || square?(b)
    sum
  end
end

class Bag
  def initialize
    @cells = StaticArray(::Int32, 8).new(0)
    @size = StaticArray(::Int32, 1).new(0)
  end

  def full? : ::Bool
    @size[0] == 8
  end

  def include?(x : ::Int32) : ::Bool
    index = 0
    while index < @size[0]
      return true if @cells[index] == x
      index += 1
    end
    false
  end

  def push?(x : ::Int32) : ::Bool
    return false if full? || include?(x)
    @cells[@size[0]] = x
    @size[0] += 1
    true
  end

  def find?(x : ::Int32) : ::Bool
    index = 0
    while true
      break if index == @size[0]
      return @cells[index] == x if @cells[index] >= x
      index += 1
    end
    index > 100
  end

  def fill(x : ::Int32) : ::Int32
    until full?
      push?(x)
      x += 3
    end
    x
  end

  def count(limit : ::Int32) : ::Int32
    found = 0
    index = 0
    while index < limit
      found += 1 if include?(index)
      found += 100 if find?(index)
      index += 1
    end
    found
  end
end

class Owner
  def initialize(@span : ::Span, @bag : ::Bag, @misses : ::Int32)
  end

  def take?(x : ::Int32) : ::Bool
    @span.cover?(x) && @bag.push?(x)
  end

  def take_all(limit : ::Int32) : ::Int32
    index = 0
    while !@bag.full? && index < limit
      @misses += 1 unless take?(index)
      index += 1
    end
    index
  end

  def missed(more : ::Int32) : ::Int32
    @misses + more
  end
end

span = Span.new(3, 9)
puts(span.width(2))
puts(span.digits(4, 25))
puts(span.digits(0, 5))
puts(span.digits(1, 12))
puts(span.digits(7, 2))
puts(span.grow_both(12))
puts(span.digits(0, 100))
none = Span.new(5, 1)
puts(none.width(3))
puts(none.digits(1, 0))
puts(none.digits(0, 1))
puts(none.digits(16, 3))
bag = Bag.new
puts(bag.count(4))
puts(bag.fill(1))
puts(bag.count(30))
puts(bag.fill(5))
other = Bag.new
owner = Owner.new(span, other, 0)
puts(owner.take_all(3))
puts(owner.take_all(40))
puts(owner.missed(0))
puts(other.count(20))
