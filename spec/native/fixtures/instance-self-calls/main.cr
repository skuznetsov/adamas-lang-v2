# Int32 methods that call other Int32 methods of the same object.
class Tally
  def initialize(@sum : ::Int32, @steps : ::Int32)
  end

  def add(x : ::Int32) : ::Int32
    @steps &+= 1
    @sum += x
  end

  def add_pair(x : ::Int32, y : ::Int32) : ::Int32
    add(x) + add(y)
  end

  def steps : ::Int32
    @steps
  end

  # Every form of a call with this receiver.
  def forms(x : ::Int32) : ::Int32
    add x
    self.add(x)
    self.add x
    steps + self.steps + steps
  end

  # Arguments run from left to right, before the call.
  def order(x : ::Int32) : ::Int32
    weigh(add(x), @sum, add(x))
  end

  def weigh(a : ::Int32, b : ::Int32, c : ::Int32) : ::Int32
    a &* 10_000 &+ b &* 100 &+ c
  end

  # The call changes the field between the two reads.
  def around(x : ::Int32) : ::Int32
    before = @sum
    before &* 1000 &+ add(x) &* 10 &+ (@sum - before)
  end

  def gcd(a : ::Int32, b : ::Int32) : ::Int32
    while b != 0
      rest = a % b
      a = b
      b = rest
    end
    a
  end

  # `&&` and `||` skip a call that they do not need.
  def guarded(x : ::Int32) : ::Int32
    return 0 if x > 0 && add(x) > 100
    x < 0 || add(1) > 0 ? steps : -steps
  end

  def repeated(limit : ::Int32) : ::Int32
    i = 0
    while add(i) < limit
      i += 1
      next if gcd(i, 6) == 1
      break if steps > 40
    end
    i
  end

  def store(x : ::Int32) : ::Int32
    @sum = gcd(x, @steps)
    @steps = gcd(@steps, 4) &+ gcd(gcd(x, 12), 8)
  end

  def clamp(x : ::Int32) : ::Int32
    if x > limit
      limit
    else
      x
    end
  end

  def limit : ::Int32
    50
  end
end

class Cells
  def initialize
    @cells = StaticArray(::Int32, 8).new(0)
  end

  def put(index : ::Int32, value : ::Int32) : ::Int32
    @cells[index] = value
  end

  def get(index : ::Int32) : ::Int32
    @cells[index]
  end

  # The element changes in the callee, so the second read is a new one.
  def refresh(index : ::Int32) : ::Int32
    first = @cells[index]
    put(index, first + 5)
    first * 100 + @cells[index]
  end

  def swap(left : ::Int32, right : ::Int32) : ::Int32
    kept = get(left)
    put(left, get(right))
    put(right, kept)
  end

  def reverse : ::Int32
    left = 0
    right = 7
    while left < right
      swap(left, right)
      left += 1
      right -= 1
    end
    @cells[0]
  end

  def fill(start : ::Int32) : ::Int32
    index = 0
    while index < 8
      put(index, start &+ index)
      index += 1
    end
    @cells[index - 1]
  end
end

tally = Tally.new(1, 0)
puts(tally.add_pair(2, 3))
puts(tally.forms(4))
puts(tally.order(1))
puts(tally.around(5))
puts(tally.gcd(84, 36))
puts(tally.guarded(2))
puts(tally.guarded(200))
puts(tally.guarded(-1))
puts(tally.repeated(400))
puts(tally.store(30))
puts(tally.steps)
puts(tally.clamp(70))
puts(tally.clamp(-70))

cells = Cells.new
puts(cells.fill(3))
puts(cells.reverse)
puts(cells.refresh(2))
puts(cells.get(2))
puts(cells.get(7))
