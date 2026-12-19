class Payload
  def initialize(@value : ::Int32)
  end

  def bump(delta : ::Int32) : ::Int32
    @value + delta
  end

  def local(value : ::Int32) : ::Int32
    tmp = ::Payload.new(value)
    tmp.bump(1)
  end
end

class Holder
  def initialize(@item : ::Payload)
  end

  def item(unused : ::Int32) : ::Payload
    @item
  end

  def replace(item : ::Payload, depth : ::Int32) : ::Int32
    @item = item
    17
  end
end

first = Payload.new(11)
puts(first.local(90))
second = Payload.new(37)
left = Holder.new(first)
right = Holder.new(first)
copy = left
saved = copy.item(0)
replacement = second
puts(copy.replace(replacement, 0))
current = left.item(0)
untouched = right.item(0)
puts(saved.bump(1))
puts(current.bump(1))
puts(untouched.bump(1))
previous = saved
puts(left.replace(previous, 0))
again = copy.item(0)
puts(again.bump(2))
puts(current.bump(2))
