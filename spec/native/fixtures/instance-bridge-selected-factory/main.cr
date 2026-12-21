class Payload
  def initialize(@value : ::Int32)
  end

  def bump(delta : ::Int32) : ::Int32
    @value &+ delta
  end
end

class Holder
  def initialize(@item : ::Payload, @tag : ::Int32)
    @link = self
  end

  def fresh(other : ::Payload, another : ::Payload) : ::Holder
    discarded = ::Holder.new(other, 17)
    made = ::Holder.new(another, 29)
    chosen = made
    chosen
  end

  def item(unused : ::Int32) : ::Payload
    @item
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
second_payload = Payload.new(71)
factory = Holder.new(first_payload, 99)
first = factory.fresh(second_payload, first_payload)
second = factory.fresh(first_payload, second_payload)
saved = second.item(0)
first_link = first.link(0)
second_link = second.link(0)
puts(first_link.tag(0))
puts(second_link.tag(0))
first_item = first.item(0)
second_item = second.item(0)
puts(first_item.bump(1))
puts(second_item.bump(1))
alias_holder = second
puts(alias_holder.replace(first_payload, 0))
current = second.item(0)
puts(current.bump(2))
puts(saved.bump(3))
