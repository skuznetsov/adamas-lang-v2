class Gate
  def initialize(@limit : ::Int32)
  end

  def open?(force : ::Bool) : ::Bool
    force || @limit > 5
  end

  def pass(count : ::Int32, force : ::Bool) : ::Int32
    return 0 unless open?(force)
    count > @limit ? @limit : count
  end
end

class Meter
  def initialize(@gate : ::Gate, @total : ::Int32)
  end

  def flip(on : ::Bool) : ::Bool
    !on
  end

  def both?(left : ::Bool, right : ::Bool) : ::Bool
    left && right
  end

  # One method reads each of its parameters in every kind of condition.
  def code(a : ::Bool, b : ::Bool, c : ::Bool) : ::Int32
    code = a ? 1 : 0
    code += 10 if b
    code += 100 unless c
    if a && !b || c
      code += 1000
    elsif !(a || b)
      code += 2000
    end
    code
  end

  # A step has an effect, so the order and the number of the calls show.
  def step?(add : ::Int32) : ::Bool
    @total += add
    @total % 2 == 0
  end

  def mix(first : ::Bool, x : ::Int32, second : ::Bool, y : ::Int32) : ::Int32
    (first ? x : y) * 100 + (second ? y : x)
  end

  # The parameters that the body assigns.
  def search(found : ::Bool, x : ::Int32, up : ::Bool) : ::Int32
    until found
      x += up ? 3 : -2
      up = !up if x > 9
      found = x == 4 || x < -20
    end
    x + (up ? 1000 : 0)
  end

  def scan(stop : ::Bool, skip : ::Bool, count : ::Int32) : ::Int32
    sum = 0
    index = 0
    while index < count
      index += 1
      if skip
        skip = false
        next
      end
      sum += index
      break if stop && sum > 6
    end
    sum
  end

  def settle(on : ::Bool, x : ::Int32) : ::Bool
    before = on
    on = x > 3 ? false : flip(before)
    return before if before && on
    on || step?(x)
  end

  def total(x : ::Int32) : ::Int32
    @total + x
  end

  # Conditions, literals, locals and other calls as arguments.
  def run(x : ::Int32, on : ::Bool) : ::Int32
    puts_code = code(on, x > 2, false)
    puts_code += code(both?(on, x < 9), flip(on), true) * 3
    late = on && x > 5
    puts_code += mix(late, x, on ? late : flip(late), x + 1)
    puts_code += mix(step?(1), @total, step?(2), @total)
    puts_code += @gate.pass(x * 3, late)
    puts_code += @gate.open?(!on) ? 7 : 9
    settle(on, x) ? puts_code : -puts_code
  end
end

gate = Gate.new(4)
wide = Gate.new(20)
meter = Meter.new(gate, 10)
other = Meter.new(wide, 3)
puts(gate.pass(9, true))
puts(gate.pass(9, false))
puts(wide.pass(9, false))
puts(meter.code(true, true, true))
puts(meter.code(true, true, false))
puts(meter.code(true, false, false))
puts(meter.code(false, true, false))
puts(meter.code(false, false, true))
puts(meter.code(false, false, false))
puts(meter.mix(true, 1, false, 2))
puts(meter.mix((false), 1, true, 2))
puts(meter.search(true, 5, false))
puts(meter.search(false, 5, false))
puts(meter.search(false, 5, true))
puts(meter.scan(false, false, 6))
puts(meter.scan(true, false, 6))
puts(meter.scan(true, true, 6))
puts(meter.run(1, true))
puts(meter.run(7, true))
puts(meter.run(7, false))
puts(other.run(3, false))
puts(other.run(8, true))
puts(meter.total(0))
puts(other.total(0))
