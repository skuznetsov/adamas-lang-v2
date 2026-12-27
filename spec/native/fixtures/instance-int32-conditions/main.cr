class Sorter
  def initialize
    @cells = StaticArray(::Int32, 8).new(0)
  end

  # Fills the array with values in a mixed order.
  def fill(seed : ::Int32) : ::Int32
    index = 0
    value = seed
    while index < 8
      value = value &* 37 &+ 11
      @cells[index] = value % 50
      index += 1
    end
    value
  end

  # The second comparison reads an element only if the first one holds.
  def sort(count : ::Int32) : ::Int32
    moves = 0
    place = 1
    while place < count && place < 8
      key = @cells[place]
      index = place - 1
      while index >= 0 && @cells[index] > key
        @cells[index + 1] = @cells[index]
        index -= 1
        moves += 1
      end
      @cells[index + 1] = key
      place += 1
    end
    moves
  end

  def unsorted(count : ::Int32) : ::Int32
    index = 1
    found = 0
    while !(index >= count || index >= 8)
      found += 1 if @cells[index - 1] > @cells[index]
      index += 1
    end
    found
  end

  # The place of the first element with this value, or -1.
  def place(value : ::Int32) : ::Int32
    index = 0
    while index < 8 && @cells[index] != value
      index += 1
    end
    index < 8 ? index : -1
  end
end

class Logic
  def initialize(@n : ::Int32, @log : ::Int32)
  end

  # The log shows which comparisons ran, and in which order.
  def order(x : ::Int32, y : ::Int32) : ::Int32
    @log = 0
    first = (@log = @log * 10 + 1) < x && (@log = @log * 10 + 2) < y || (@log = @log * 10 + 3) > 100 ? 1 : 2
    second = (@log = @log * 10 + 4) > 0 && !((@log = @log * 10 + 5) == x || (@log = @log * 10 + 6) == y) ? 1 : 2
    @log * 100 + first * 10 + second
  end

  def leap(year : ::Int32) : ::Int32
    year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? 1 : 0
  end

  def prime(value : ::Int32) : ::Int32
    divisor = 2
    while divisor * divisor <= value && value % divisor != 0
      divisor += 1
    end
    value > 1 && divisor * divisor > value ? 1 : 0
  end

  # The division runs only with a divisor other than zero.
  def guarded(x : ::Int32) : ::Int32
    x != 0 && 100 // x > 3 ? 1 : 0
  end

  # The last comparison gives `half` its value in the arm where all hold.
  def assigned(x : ::Int32, y : ::Int32) : ::Int32
    if x > 1 && (half = y // 2) > 1 && half != x
      half
    elsif !(y > 0 && (rest = y % x) > 0)
      -1
    else
      rest
    end
  end

  # A conditional value in a comparison has its own comparisons.
  def nested(x : ::Int32, y : ::Int32) : ::Int32
    unless (x > 1 && y > 1 ? x : y) > 2 || !(x == y)
      @n += 1
    end
    @n += 10 if !(!(x > 1)) && !(y > 4 && x != y)
    @n += 100 unless x > 1 || y > 1
    @n
  end

  def grid(limit : ::Int32) : ::Int32
    sum = 0
    x = 0
    while x < limit || x == 0
      y = 0
      while !(y > x) && x &+ y < limit
        sum += x > 2 && y > 1 || x == y ? 1 : 10
        y += 1
      end
      x += 1
    end
    sum
  end
end

sorter = Sorter.new
puts(sorter.fill(3))
puts(sorter.unsorted(8))
puts(sorter.sort(20))
puts(sorter.unsorted(20))
puts(sorter.place(9))
puts(sorter.place(-4))
puts(sorter.sort(-2147483648))
logic = Logic.new(0, 0)
puts(logic.order(1, 1))
puts(logic.order(2, 1))
puts(logic.order(2, 20))
puts(logic.order(123, 900))
puts(logic.order(1345, 1))
puts(logic.leap(2000))
puts(logic.leap(1900))
puts(logic.leap(2024))
puts(logic.leap(2023))
puts(logic.prime(97))
puts(logic.prime(91))
puts(logic.prime(1))
puts(logic.guarded(0))
puts(logic.guarded(20))
puts(logic.guarded(40))
puts(logic.assigned(3, 9))
puts(logic.assigned(4, 9))
puts(logic.assigned(3, 3))
puts(logic.assigned(5, 2))
puts(logic.assigned(7, -2))
puts(logic.nested(2, 2))
puts(logic.nested(1, 1))
puts(logic.nested(3, 5))
puts(logic.nested(5, 5))
puts(logic.grid(6))
puts(logic.grid(0))
