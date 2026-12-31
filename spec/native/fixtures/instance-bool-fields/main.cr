# The Bool fields stand between fields of four and of eight bytes, so a wrong
# offset or a wide store shows in a neighbour.
class Lamp
  def initialize(@lit : ::Bool, @power : ::Int32, @hot : ::Bool)
  end

  def lit? : ::Bool
    @lit
  end

  def hot? : ::Bool
    @hot
  end

  def press : ::Bool
    @hot = @lit
    @lit = !@lit
  end

  def glow(x : ::Int32) : ::Int32
    return 0 unless @lit
    @hot ? @power + x : @power
  end
end

class Door
  def initialize(@open : ::Bool, @locked : ::Bool, @lamp : ::Lamp, @seen : ::Bool, @count : ::Int32, @last : ::Bool)
  end

  # Every field as one decimal digit, and the count above them.
  def state : ::Int32
    code = @open ? 1 : 0
    code += 10 if @locked
    code += 100 unless !@seen
    code += 1000 if @last
    code += 10000 if @lamp.lit?
    code + @count * 100000
  end

  def push : ::Bool
    return false if @locked && !@open
    @last = @open
    @count += 1
    @open = !@open
    true
  end

  def lock(on : ::Bool) : ::Bool
    @locked = on && !@open
  end

  # Both assignments give one value, and the arms read what they change.
  def reset(x : ::Int32) : ::Int32
    @seen = @last = x > 3
    @open = if @seen
              @locked
            else
              @open || @last
            end
    @seen ? (@locked ? 3 : 2) : 1
  end

  def wait(limit : ::Int32) : ::Int32
    steps = 0
    @seen = false
    until @seen
      steps += 1
      next if push && steps < 3
      @seen = steps >= limit
    end
    steps
  end

  def both?(a : ::Bool, b : ::Bool) : ::Bool
    a && b
  end

  # Fields as arguments, in locals and joined with calls.
  def scan(x : ::Int32) : ::Int32
    before = @open
    @lamp.press if both?(@open, x > 2) || @last
    @seen = @lamp.hot? && before
    @last = x > 5 ? @seen : before
    kept = @last
    @last = !@last
    kept ? @lamp.glow(x) : -@lamp.glow(x)
  end
end

class Shop
  def initialize(@door : ::Door)
  end

  # Private objects with Bool fields.
  def dusk(x : ::Int32) : ::Int32
    lamp = ::Lamp.new(true, x, true)
    lamp.glow(1)
  end

  def night(x : ::Int32) : ::Int32
    lamp = ::Lamp.new(false, x, true)
    door = ::Door.new(true, false, lamp, false, 3, false)
    door.scan(x)
  end

  def visit(x : ::Int32) : ::Int32
    @door.push ? @door.scan(x) : @door.reset(x)
  end
end

lamp = Lamp.new(true, 40, false)
cold = Lamp.new(false, 50, true)
front = Door.new(false, true, lamp, true, 2, false)
back = Door.new(true, false, cold, false, 1, true)
shop = Shop.new(back)
puts(front.state)
puts(back.state)
puts(front.reset(1))
puts(front.state)
puts(front.reset(9))
puts(front.state)
puts(front.wait(4))
puts(front.state)
puts(front.scan(1))
puts(front.state)
puts(back.scan(3))
puts(back.state)
puts(back.scan(8))
puts(back.state)
puts(back.wait(6))
puts(back.state)
puts(shop.visit(4))
puts(shop.visit(7))
puts(back.state)
puts(shop.dusk(5))
puts(shop.night(5))
puts(shop.night(8))
puts(shop.night(1))
puts(back.scan(2))
puts(lamp.glow(3))
puts(cold.glow(3))
puts(front.state)
