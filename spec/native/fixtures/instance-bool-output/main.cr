# The main program prints the Bool result of a method, as `puts` of a Bool does.
class Inner
  def initialize(@on : ::Bool, @n : ::Int32)
  end

  def on? : ::Bool
    @on
  end

  def big?(x : ::Int32) : ::Bool
    @n > x
  end

  def flip(x : ::Int32) : ::Bool
    @on = !@on
  end

  def add(x : ::Int32) : ::Int32
    @n += x
  end

  def same?(a : ::Bool, b : ::Bool) : ::Bool
    a == b
  end

  def even?(x : ::Int32) : ::Bool
    x > 1 ? even?(x - 2) : x == 0
  end
end

class Outer
  def initialize(@inner : ::Inner, @n : ::Int32)
  end

  def inner(x : ::Int32) : ::Inner
    @inner
  end

  def lit?(x : ::Int32) : ::Bool
    @inner.on? && @n > x
  end
end

inner = Inner.new(true, 5)
outer = Outer.new(inner, 7)
puts(inner.on?)
puts(inner.big?(5))
puts(inner.add(3))
puts((inner.big?(5)))
puts(inner.flip(1))
puts(outer.lit?(1))
puts(inner.flip(1))
puts(outer.lit?(1))
puts(outer.lit?(7))
puts(outer.inner(0).big?(8))
puts(1 + inner.add(1))
puts(outer.inner(0).big?(8))
puts(inner.same?(true, false))
puts(inner.same?(false, false))
puts(inner.even?(6))
puts(inner.even?(7))
