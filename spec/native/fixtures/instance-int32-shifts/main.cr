class Shift
  def initialize(@n : ::Int32)
  end

  def left(x : ::Int32, y : ::Int32) : ::Int32
    x << y
  end

  def right(x : ::Int32, y : ::Int32) : ::Int32
    x >> y
  end

  # Every count from below -32 to above 32, in both directions.
  def digest(x : ::Int32, limit : ::Int32) : ::Int32
    seed = 17
    count = 0 - limit
    while count <= limit
      seed = seed &* 31 &+ (x << count)
      seed = seed &* 31 &+ (x >> count)
      count = count + 1
    end
    seed
  end

  # The counts are literals.
  def literals(x : ::Int32) : ::Int32
    seed = (x << 0) &+ (x >> 0) &* 3
    seed = seed &* 31 &+ (x << 5) &+ (x >> 5) &* 3
    seed = seed &* 31 &+ (x << 31) &+ (x >> 31) &* 3
    seed = seed &* 31 &+ (x << 32) &+ (x >> 32) &* 3
    seed &* 31 &+ (x << -3) &+ (x >> -3) &* 3
  end

  # A shift binds tighter than `&` and looser than `+`.
  def mixed(x : ::Int32, y : ::Int32) : ::Int32
    x &+ 1 << y & 255 | x >> y &+ 1 ^ -x >> 2
  end

  # The bytes of a value, the highest one first.
  def swapped(x : ::Int32) : ::Int32
    (x << 24) | ((x << 8) & 16711680) | ((x >> 8) & 65280) | ((x >> 24) & 255)
  end

  def ones(x : ::Int32) : ::Int32
    count = 0
    index = 0
    while index < 32
      count += x >> index & 1
      index += 1
    end
    count
  end

  # A shift of the seed by three counts mixes its bits.
  def random(rounds : ::Int32) : ::Int32
    while rounds > 0
      @n ^= @n << 13
      @n ^= (@n >> 17) & 32767
      @n ^= @n << 5
      rounds -= 1
    end
    @n
  end

  def compound(x : ::Int32, y : ::Int32) : ::Int32
    x <<= y
    @n = x
    @n >>= y + 1
    x &+ @n
  end
end

shift = Shift.new(1)
puts(shift.left(1, 31))
puts(shift.left(-3, 4))
puts(shift.left(5, 32))
puts(shift.left(-80, -4))
puts(shift.left(-1, -32))
puts(shift.right(-8000, 1))
puts(shift.right(-1, 31))
puts(shift.right(-1, 32))
puts(shift.right(2147483647, 2147483647))
puts(shift.right(3, -30))
puts(shift.right(3, -2147483647))
puts(shift.digest(1, 40))
puts(shift.digest(-2147483648, 40))
puts(shift.digest(-1234567891, 40))
puts(shift.literals(-987654321))
puts(shift.literals(7))
puts(shift.mixed(1000, 3))
puts(shift.mixed(-77, -2))
puts(shift.swapped(19088743))
puts(shift.swapped(-2))
puts(shift.ones(-1))
puts(shift.ones(1431655765))
puts(shift.random(1))
puts(shift.random(1000))
puts(shift.compound(-5, 3))
puts(shift.compound(2147483647, 30))
