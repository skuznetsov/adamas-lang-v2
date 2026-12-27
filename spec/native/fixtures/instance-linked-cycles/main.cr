# The object in a field can be the caller itself, or lead back to it.
class Ring
  def initialize(@value : ::Int32)
    @next = self
  end

  def link(ring : ::Ring, unused : ::Int32) : ::Int32
    @next = ring
    7
  end

  def value : ::Int32
    @value
  end

  def put(x : ::Int32) : ::Int32
    @value += x
  end

  def pass(x : ::Int32) : ::Int32
    @next.put(x)
  end

  # The object in the field can be this one, so the second read is a new one.
  def around(x : ::Int32) : ::Int32
    before = @value
    result = @next.put(x)
    before &* 10_000 &+ @value &* 100 &+ result
  end

  # Two links away can be this one too.
  def across(x : ::Int32) : ::Int32
    before = @value
    result = @next.pass(x)
    before &* 10_000 &+ @value &* 100 &+ result
  end
end

ring = Ring.new(3)
puts(ring.around(4))
puts(ring.across(5))
next_ring = Ring.new(1)
puts(ring.link(next_ring, 0))
puts(ring.around(2))
puts(ring.across(2))
puts(next_ring.link(ring, 0))
puts(ring.across(6))
puts(next_ring.value)
