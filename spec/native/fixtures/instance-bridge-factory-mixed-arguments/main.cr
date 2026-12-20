class Payload
  def initialize(@value : ::Int32)
  end

  def bump(delta : ::Int32) : ::Int32
    @value &+ delta
  end
end

class Holder
  def initialize(@tag : ::Int32, @right : ::Payload, @count : ::Int32, @left : ::Payload)
    @link = self
  end

  def fresh(left : ::Payload, first : ::Int32, right : ::Payload, second : ::Int32) : ::Holder
    made = ::Holder.new(second, right, first, left)
    made
  end

  def from_ref(value : ::Payload, number : ::Int32) : ::Holder
    made = ::Holder.new(37, value, number, value)
    made
  end

  def from_number(number : ::Int32, value : ::Payload) : ::Holder
    made = ::Holder.new(number, value, 41, value)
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

  def count(unused : ::Int32) : ::Int32
    @count &+ unused
  end

  def link(unused : ::Int32) : ::Holder
    @link
  end

  def replace(other : ::Payload, unused : ::Int32) : ::Int32
    @left = other
    23
  end
end

first = Payload.new(11)
second = Payload.new(71)
replacement = Payload.new(31)
factory = Holder.new(99, first, 101, second)
made = factory.fresh(first, 13, second, 17)
duplicate = factory.fresh(second, 19, first, 29)
ref_first = factory.from_ref(first, 43)
number_first = factory.from_number(47, second)
saved = made.left(0)
alias_holder = made
puts(alias_holder.replace(replacement, 0))
left = made.left(0)
right = made.right(0)
link = made.link(0)
duplicate_left = duplicate.left(0)
duplicate_right = duplicate.right(0)
ref_item = ref_first.left(0)
number_item = number_first.right(0)
puts(saved.bump(1))
puts(left.bump(2))
puts(right.bump(3))
puts(link.tag(0))
puts(link.count(0))
puts(duplicate_left.bump(4))
puts(duplicate_right.bump(5))
puts(duplicate.tag(0))
puts(duplicate.count(0))
puts(ref_item.bump(6))
puts(ref_first.tag(0))
puts(ref_first.count(0))
puts(number_item.bump(7))
puts(number_first.tag(0))
puts(number_first.count(0))
