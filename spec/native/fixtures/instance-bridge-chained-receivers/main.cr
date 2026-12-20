class Payload
  def initialize(@value : ::Int32)
  end

  def create(value : ::Int32) : ::Payload
    made = ::Payload.new(value)
    made
  end

  def value(unused : ::Int32) : ::Int32
    @value &+ unused
  end
end

class Holder
  def initialize(@item : ::Payload, @tag : ::Int32)
  end

  def fresh(item : ::Payload) : ::Holder
    made = ::Holder.new(item, 17)
    made
  end

  def item(unused : ::Int32) : ::Payload
    @item
  end

  def tag(unused : ::Int32) : ::Int32
    @tag &+ unused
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
second = Payload.new(71)
state = State.new(0)
factory = Holder.new(first, 99)
alias_factory = factory
saved = factory.item(0)
puts(alias_factory.replace(second, 0))
from_factory = factory.fresh(saved).item(0)
from_getter = factory.item(0).create(state.mark(1))
nested = factory.fresh(first).fresh(second.create(state.mark(2)))
last = nested.item(0)
puts(from_factory.value(0))
puts(from_getter.value(0))
puts(last.value(0))
puts(factory.fresh(first).tag(0))
puts(factory.fresh(first).item(0).value(0))
puts(state.value(0))
