class Payload
  def initialize(@value : ::Int32)
  end

  def create(value : ::Int32) : ::Payload
    made = ::Payload.new(value)
    made
  end

  def keep(other : ::Payload) : ::Payload
    self
  end

  def pick(other : ::Payload) : ::Payload
    other
  end

  def add(delta : ::Int32) : ::Int32
    @value = @value + delta
    @value
  end

  def read(delta : ::Int32) : ::Int32
    @value &+ delta
  end

  def checked(delta : ::Int32) : ::Int32
    @value + delta
  end

  def temporary(value : ::Int32) : ::Int32
    first = ::Payload.new(value)
    second = ::Payload.new(value)
    first.add(1)
    second.add(3)
  end
end

class Holder
  def initialize(@item : ::Payload)
  end

  def item(unused : ::Int32) : ::Payload
    @item
  end

  def replace(item : ::Payload, unused : ::Int32) : ::Int32
    @item = item
    17
  end

  def probe(item : ::Payload, unused : ::Int32) : ::Int32
    private_holder = ::Holder.new(item)
    private_holder.item(0).checked(100)
  end
end

first = Payload.new(10)
second = Payload.new(20)
holder = Holder.new(first)
picked = first.pick(second)
kept = first.keep(second)
puts(picked.temporary(30))
puts(picked.add(1))
puts(kept.add(2))
puts(holder.probe(picked, 0))
again = first.keep(picked)
puts(holder.probe(again, 0))
made = kept.create(40)
saved = holder.item(0).pick(made)
puts(holder.replace(saved, 0))
current = holder.item(0)
puts(holder.probe(current, 0))
puts(saved.add(3))
puts(made.read(0))
chosen = saved.keep(first).pick(holder.item(0))
puts(chosen.temporary(7))
result = 0
::Thread.new { result = chosen.read(5) }.join
puts(result)
puts(first.read(0))
puts(second.read(0))
