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

  def choose(x : ::Node, y : ::Node, z : ::Node, choice : ::Int32) : ::Holder
    a = ::Holder.new(y, z)
    b = ::Holder.new(y, y)
    c = ::Holder.new(x, x)
    if choice > 1
      a
    else
      if choice > 0
        b
      else
        c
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

x = Node.new(11)
y = Node.new(71)
z = Node.new(91)
factory = Holder.new(x, y)
a = factory.choose(x, y, z, 2)
b = factory.choose(x, y, z, 1)
c = factory.choose(x, y, z, 0)
ai = a.item(0)
bi = b.item(0)
ci = c.item(0)
barrier = Node.new(99)
al = a.link(0)
bl = b.link(0)
cl = c.link(0)
puts(ai.read(1))
puts(bi.read(1))
puts(ci.read(1))
puts(al.read(2))
puts(bl.read(2))
puts(cl.read(2))
puts(barrier.read(1))
