class Node
  def initialize(@value : ::Int32)
    @link = self
  end

  def replace(other : ::Node, unused : ::Int32) : ::Int32
    @link = other
    17
  end

  def link(unused : ::Int32) : ::Node
    @link
  end

  def step(delta : ::Int32) : ::Int32
    @value = @value + delta
    @value
  end

  def read(delta : ::Int32) : ::Int32
    @value + delta
  end

  def local(value : ::Int32) : ::Node
    dead = ::Node.new(20)
    first = ::Node.new(value)
    second = ::Node.new(value)
    first.replace(second, 0)
    second.replace(first, 0)
    second.step(3)
    if value > 30
      second
    else
      first
    end
  end
end

class Holder
  def initialize(@item : ::Node, @tag : ::Int32)
  end

  def wrap(left : ::Node, right : ::Node, choice : ::Int32) : ::Holder
    first = ::Holder.new(left, 17)
    second = ::Holder.new(right, 29)
    if choice > 0
      first
    else
      second
    end
  end

  def item(unused : ::Int32) : ::Node
    @item
  end
end

owner = Node.new(10)
left = owner.local(11)
right = owner.local(71)
factory = Holder.new(owner, 0)
a = factory.wrap(left, right, 1)
b = factory.wrap(left, right, 0)
saved = a.item(0)
prior = saved.link(0)
peer = b.item(0)
later = Node.new(10)
peer_link = b.item(0).link(0)
puts(a.item(0).replace(owner, 0))
puts(saved.read(1))
puts(peer.read(1))
puts(peer_link.read(1))
puts(prior.read(1))
puts(saved.link(0).read(1))
puts(left.link(0).read(1))
puts(right.link(0).read(1))
puts(saved.step(2))
puts(saved.read(1))
puts(later.read(1))
