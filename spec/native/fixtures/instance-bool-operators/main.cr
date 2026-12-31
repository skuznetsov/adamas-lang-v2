# Operators between Bool values. `&`, `|`, `^`, `==` and `!=` evaluate both
# sides, and `||=` and `&&=` only the sides that they need.
class Adder
  def initialize(@carry : ::Bool, @carries : ::Int32)
  end

  # The sum of three bits. The carry stays in the field.
  def step(a : ::Bool, b : ::Bool) : ::Bool
    sum = a ^ b ^ @carry
    @carry = (a & b) | (@carry & (a ^ b))
    @carries += 1 if @carry
    sum
  end

  def add(x : ::Int32, y : ::Int32) : ::Int32
    @carry = false
    result = 0
    bit = 1
    while bit < 65536
      result |= bit if step(x & bit != 0, y & bit != 0)
      bit *= 2
    end
    result
  end

  def carries : ::Int32
    @carries
  end
end

class Gate
  def initialize(@open : ::Bool, @tests : ::Int32, @last : ::Bool)
  end

  # Counts its calls, so a skipped side shows in `state`.
  def test(on : ::Bool) : ::Bool
    @tests += 1
    @last = on
  end

  def state : ::Int32
    @tests * 100 + (@open ? 10 : 0) + (@last ? 1 : 0)
  end

  def table(a : ::Bool, b : ::Bool) : ::Int32
    code = a & b ? 1 : 0
    code += 10 if a | b
    code += 100 if a ^ b
    code += 1000 if a == b
    code += 10000 unless a == b
    code += 100000 if a != b
    code
  end

  # `&` and `|` call `test` twice, `&&` and `||` once here.
  def sides(x : ::Int32) : ::Int32
    @tests = 0
    first = test(x > 9) & test(x > 1)
    second = test(x > 1) | test(x > 9)
    third = test(x > 9) && test(x > 1)
    fourth = test(x > 1) || test(x > 9)
    same = test(first) == test(third)
    other = (test(second) != test(fourth)) == false
    @open = same & other
    state
  end

  # The set bits of x: all, any and an odd number of them.
  def bits(x : ::Int32) : ::Int32
    all = true
    any = odd = false
    while x > 0
      bit = x % 2 == 1
      all &= bit
      any |= bit
      odd ^= bit
      x //= 2
    end
    (all ? 100 : 200) + (any ? 10 : 20) + (odd ? 1 : 2)
  end

  def decide(x : ::Int32) : ::Int32
    @tests = 0
    @open ||= test(x > 3)
    @open ||= test(x > 5)
    @open &&= test(x > 4)
    @open &&= test(x < 9)
    kept = @open
    kept ||= (@last ||= test(x == 0))
    kept ? state : -state
  end

  # Assignments as conditions, and logical operators as statements.
  def drain(x : ::Int32) : ::Int32
    @tests = 0
    while more = test(x > 3)
      x -= 2
      x == 5 && test(more)
      x == 5 || test(!more)
    end
    if (even = x % 2 == 0) == more
      x += 10
    elsif @open = even
      x += 20
    end
    x * 1000 + state
  end
end

adder = Adder.new(true, 0)
puts(adder.add(1234, 4321))
puts(adder.add(255, 1))
puts(adder.carries)
gate = Gate.new(false, 0, false)
puts(gate.table(false, false))
puts(gate.table(false, true))
puts(gate.table(true, false))
puts(gate.table(true, true))
puts(gate.sides(0))
puts(gate.sides(5))
puts(gate.sides(10))
puts(gate.bits(0))
puts(gate.bits(7))
puts(gate.bits(10))
puts(gate.decide(0))
puts(gate.decide(4))
puts(gate.decide(7))
puts(gate.decide(12))
puts(gate.drain(2))
puts(gate.drain(8))
puts(gate.drain(9))
