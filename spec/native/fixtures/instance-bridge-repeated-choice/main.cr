class Node
  def initialize(@value : ::Int32)
  end

  def read(delta : ::Int32) : ::Int32
    @value + delta
  end
end

class Holder
  def initialize(@item : ::Node, @link : ::Node)
  end

  def choose(left : ::Node, right : ::Node, choice : ::Int32) : ::Holder
    first = ::Holder.new(left, left)
    second = ::Holder.new(right, left)
    third = ::Holder.new(right, right)
    if choice > 1
      first
    else
      if choice > 0
        second
      else
        third
      end
    end
  end

  def item(unused : ::Int32) : ::Node
    @item
  end

  def link(unused : ::Int32) : ::Node
    @link
  end
end

left = Node.new(11)
right = Node.new(71)
factory = Holder.new(left, right)
a = factory.choose(left, right, 2)
b = factory.choose(left, right, 1)
c = factory.choose(left, right, 0)
ai = a.item(0)
bi = b.item(0)
ci = c.item(0)
al = a.link(0)
bl = b.link(0)
cl = c.link(0)
barrier = Node.new(99)
puts(ai.read(1))
puts(bi.read(1))
puts(ci.read(1))
puts(al.read(2))
puts(bl.read(2))
puts(cl.read(2))
puts(barrier.read(1))
