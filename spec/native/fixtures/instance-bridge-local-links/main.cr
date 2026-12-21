class SelfLink
  def initialize(@value : ::Int32)
    @link = self
  end

  def link(unused : ::Int32) : ::SelfLink
    @link
  end

  def step(delta : ::Int32) : ::Int32
    if @value > 0
      @value = @value + delta
    else
      @value = @value &- delta
    end
    @value
  end

  def read(delta : ::Int32) : ::Int32
    @value + delta
  end

  def local(value : ::Int32) : ::Int32
    item = ::SelfLink.new(value)
    alias_item = item
    alias_item.step(2)
    barrier = ::SelfLink.new(99)
    barrier.read(0)
    item.step(3)
    alias_item.link(0).read(1)
  end
end

class Payload
  def initialize(@value : ::Int32)
  end

  def read(delta : ::Int32) : ::Int32
    @value + delta
  end
end

class Holder
  def initialize(@value : ::Int32, @link : ::Payload)
  end

  def link(unused : ::Int32) : ::Payload
    @link
  end

  def step(delta : ::Int32) : ::Int32
    @value = @value + delta
    @value
  end

  def local(child : ::Payload, value : ::Int32) : ::Int32
    item = ::Holder.new(value, child)
    alias_item = item
    alias_item.step(2)
    barrier = ::Holder.new(99, child)
    barrier.step(3)
    item.link(0).read(2)
    item.link(0).read(1)
  end
end

owner = SelfLink.new(10)
first = Payload.new(37)
second = Payload.new(71)
holder = Holder.new(20, first)
puts(owner.local(7))
puts(owner.local(-8))
puts(holder.local(first, 13))
puts(holder.local(second, 29))
puts(first.read(2))
puts(second.read(3))
