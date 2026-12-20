class SelfMixed
  def initialize(@value : ::Int32)
    @link = self
  end

  def read(delta : ::Int32) : ::Int32
    @value + delta
  end

  def step(delta : ::Int32) : ::Int32
    if @value > 0
      @value = @value + delta
    else
      @value = @value &- delta
    end
    @value
  end

  def local(value : ::Int32) : ::Int32
    item = ::SelfMixed.new(value)
    item.step(2)
    barrier = ::SelfMixed.new(99)
    barrier.read(0)
    item.read(1)
  end
end

class Payload
  def initialize(@value : ::Int32)
  end
end

class Mixed
  def initialize(@value : ::Int32, @link : ::Payload)
  end

  def read(delta : ::Int32) : ::Int32
    @value + delta
  end

  def step(delta : ::Int32) : ::Int32
    if @value > 0
      @value = @value + delta
    else
      @value = @value &- delta
    end
    @value
  end

  def local(link : ::Payload, value : ::Int32) : ::Int32
    item = ::Mixed.new(value, link)
    item.step(2)
    barrier = ::Mixed.new(99, link)
    barrier.read(0)
    item.read(1)
  end
end

owner = SelfMixed.new(10)
payload = Payload.new(37)
other = Mixed.new(20, payload)
puts(owner.local(7))
puts(other.local(payload, 13))
