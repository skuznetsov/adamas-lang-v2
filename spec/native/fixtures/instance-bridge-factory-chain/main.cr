class Payload
  def create(value : ::Int32) : ::Payload
    made = ::Payload.new(value)
    made
  end

  def initialize(@value : ::Int32)
  end

  def bump(delta : ::Int32) : ::Int32
    @value &+ delta
  end
end

class Holder
  def initialize(@tag : ::Int32, @item : ::Payload, @backup : ::Payload)
    @link = self
  end

  def fresh(other : ::Payload) : ::Holder
    made = ::Holder.new(17, other, other)
    made
  end

  def item(unused : ::Int32) : ::Payload
    @item
  end

  def backup(unused : ::Int32) : ::Payload
    @backup
  end

  def tag(unused : ::Int32) : ::Int32
    @tag &+ unused
  end

  def link(unused : ::Int32) : ::Holder
    @link
  end

  def replace(other : ::Payload, unused : ::Int32) : ::Int32
    @item = other
    23
  end
end

first_payload = Payload.new(11)
child = first_payload.create(71)
factory = Holder.new(99, first_payload, first_payload)
made = factory.fresh(child)
saved = made.item(0)
puts(made.replace(first_payload, 0))
backup = made.backup(0)
current = made.item(0)
link = made.link(0)
puts(saved.bump(1))
puts(backup.bump(3))
puts(current.bump(2))
puts(link.tag(0))
