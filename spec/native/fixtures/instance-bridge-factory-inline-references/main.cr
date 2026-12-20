class Payload
  def initialize(@value : ::Int32)
  end

  def create(value : ::Int32) : ::Payload
    made = ::Payload.new(value)
    made
  end

  def bump(delta : ::Int32) : ::Int32
    @value &+ delta
  end
end

class Holder
  def initialize(@left : ::Payload, @tag : ::Int32, @right : ::Payload)
  end

  def fresh(left : ::Payload, tag : ::Int32, right : ::Payload) : ::Holder
    made = ::Holder.new(left, tag, right)
    made
  end

  def left(unused : ::Int32) : ::Payload
    @left
  end

  def right(unused : ::Int32) : ::Payload
    @right
  end

  def tag(unused : ::Int32) : ::Int32
    @tag &+ unused
  end

  def replace(other : ::Payload, unused : ::Int32) : ::Int32
    @left = other
    23
  end
end

first = Payload.new(11)
second = Payload.new(71)
replacement = Payload.new(31)
factory = Holder.new(first, 99, second)
alias_factory = factory
made = factory.fresh((factory.left(0)), alias_factory.replace(replacement, 0), first.create(37))
siblings = factory.fresh(first.create(41), 43, second.create(47))
saved = made.left(0)
right = made.right(0)
sibling_left = siblings.left(0)
sibling_right = siblings.right(0)
current = factory.left(0)
puts(saved.bump(1))
puts(right.bump(2))
puts(made.tag(0))
puts(sibling_left.bump(3))
puts(sibling_right.bump(4))
puts(siblings.tag(0))
puts(current.bump(5))
