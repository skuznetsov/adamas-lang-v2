# Int32 and Bool methods whose locals hold a Bool.
class Row
  def initialize
    @cells = StaticArray(::Int32, 8).new(0)
  end

  def fill(seed : ::Int32) : ::Int32
    index = 0
    while index < 8
      seed = (seed * 37 + 11) % 101
      @cells[index] = seed
      index += 1
    end
    seed
  end

  # A loop that runs until no pass swaps two elements.
  def sort : ::Int32
    return 0 if sorted?
    passes = 0
    swapped = true
    while swapped
      swapped = false
      index = 1
      while index < 8
        if @cells[index - 1] > @cells[index]
          left = @cells[index - 1]
          @cells[index - 1] = @cells[index]
          @cells[index] = left
          swapped = true
        end
        index += 1
      end
      passes += 1
    end
    passes
  end

  def sorted? : ::Bool
    ordered = true
    index = 1
    until index == 8 || !ordered
      ordered = @cells[index - 1] <= @cells[index]
      index += 1
    end
    ordered
  end

  def include?(x : ::Int32) : ::Bool
    index = 0
    found = false
    while index < 8 && !found
      found = @cells[index] == x
      index += 1
    end
    found
  end

  def at(index : ::Int32) : ::Int32
    @cells[index]
  end
end

class Reader
  def initialize(@row : ::Row, @seen : ::Int32)
  end

  def odd?(x : ::Int32) : ::Bool
    x % 2 == 1
  end

  # A local can copy, negate and join others, and can hold the result of a call.
  def flags(x : ::Int32, y : ::Int32) : ::Int32
    first = odd?(x)
    second = @row.include?(y)
    both = first && second
    either = first || second
    first = !first
    copy = last = first
    copy = false if both
    sum = first ? 1 : 0
    sum += 10 if second
    sum += 100 if both
    sum += 1000 unless either
    sum += 10_000 if copy && last
    sum
  end

  # Each arm gives the value of the local. One arm leaves the method.
  def choose(x : ::Int32) : ::Int32
    small = x < 10 ? odd?(x) : false
    known = if x < 0
              return -1
            elsif x > 50
              @seen += 1
              @seen > 1
            else
              @row.include?(x)
            end
    if small
      known = !known
    else
      wide = x > 90
      known = wide unless known
    end
    known ? x : @seen
  end

  # The local decides which part of the number a digit belongs to.
  def split(x : ::Int32) : ::Int32
    whole = 0
    rest = 0
    after = false
    while x > 0
      digit = x % 10
      x //= 10
      if digit == 0
        after = true
        next
      end
      if after
        rest = rest * 10 + digit
      else
        whole = whole * 10 + digit
      end
      long = whole > 999
      return -whole if long && !after
      break if long || rest > 99
    end
    whole * 1000 + rest
  end

  def last?(x : ::Int32) : ::Bool
    seen = x == @seen
    return seen if x < 3
    seen = odd?(x) unless seen
    !seen
  end

  def count(limit : ::Int32) : ::Int32
    total = 0
    index = 0
    until index == limit
      total += 1 if last?(index)
      index += 1
    end
    total
  end
end

row = Row.new
puts(row.fill(5))
reader = Reader.new(row, 0)
puts(reader.flags(3, 94))
puts(reader.flags(4, 94))
puts(reader.flags(3, 65))
puts(reader.flags(4, 65))
puts(row.sort)
puts(row.sort)
puts(row.at(0))
puts(row.at(7))
puts(reader.choose(-4))
puts(reader.choose(3))
puts(reader.choose(8))
puts(reader.choose(94))
puts(reader.choose(60))
puts(reader.choose(20))
puts(reader.split(120_034))
puts(reader.split(98_765))
puts(reader.split(123_045))
puts(reader.count(9))
