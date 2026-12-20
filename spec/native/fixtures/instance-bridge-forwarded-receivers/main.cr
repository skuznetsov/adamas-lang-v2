class Payload
  def initialize(@value : ::Int32)
  end

  def keep(other : ::Payload) : ::Payload
    self
  end

  def pick(other : ::Payload) : ::Payload
    other
  end

  def create(value : ::Int32) : ::Payload
    made = ::Payload.new(value)
    made
  end

  def add(delta : ::Int32) : ::Int32
    @value = @value + delta
    @value
  end
end

class Holder
  def initialize(@item : ::Payload)
  end

  def fresh(item : ::Payload) : ::Holder
    made = ::Holder.new(item)
    made
  end

  def item(unused : ::Int32) : ::Payload
    @item
  end

  def replace(item : ::Payload, unused : ::Int32) : ::Int32
    @item = item
    23
  end
end

class State
  def initialize(@value : ::Int32)
  end

  def mark(delta : ::Int32) : ::Int32
    @value = @value + delta
    @value
  end

  def value(unused : ::Int32) : ::Int32
    @value &+ unused
  end
end

first = Payload.new(11)
second = Payload.new(37)
state = State.new(0)
factory = Holder.new(first)
saved = first.keep(second.create(state.mark(1))).pick(second)
puts(saved.add(2))
puts(first.add(3))
made = factory.fresh(first.pick(factory.item(0).keep(second.create(state.mark(2)))))
puts(factory.replace(second, 0))
puts(made.item(0).add(4))
puts(factory.item(0).keep(first).add(5))
puts(first.pick(second).keep(first).pick(first).add(6))
puts(state.value(0))
puts(first.create(state.mark(4)).pick(second.create(state.mark(8))).add(1))
puts(state.value(0))
