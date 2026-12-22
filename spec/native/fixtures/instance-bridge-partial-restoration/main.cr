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

  def read(delta : ::Int32) : ::Int32
    @value + delta
  end

  def local(value : ::Int32) : ::Int32
    a = ::Node.new(value)
    hub = ::Node.new(10)
    b = ::Node.new(20)
    alternate = ::Node.new(30)
    c = ::Node.new(40)
    d = ::Node.new(50)
    e = ::Node.new(60)
    outer = ::Node.new(70)
    outer.replace(e, 0)
    hub.replace(b, 0)
    alternate.replace(c, 0)
    if value > 20
      a.replace(outer, 0)
    else
      if value > 10
        a.replace(hub, 0)
      else
        a.replace(alternate, 0)
      end
    end
    a.link(0).link(0).read(1)
    if value > 10
      hub.replace(d, 0)
    else
      hub.replace(b, 0)
    end
    a.link(0).link(0).read(2)
    if value > 11
      hub.replace(b, 0)
    else
      hub.replace(d, 0)
    end
    a.link(0).link(0).read(3)
  end
end

owner = Node.new(0)
puts(owner.local(-2147483648))
puts(owner.local(10))
puts(owner.local(11))
puts(owner.local(12))
puts(owner.local(20))
puts(owner.local(21))
puts(owner.local(2147483647))
