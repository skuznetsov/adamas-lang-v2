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

  def local(x : ::Int32, y : ::Int32) : ::Int32
    a = ::Node.new(10)
    b = ::Node.new(20)
    c = ::Node.new(30)
    d = ::Node.new(40)
    hub = ::Node.new(50)
    hub2 = ::Node.new(60)
    b_alias = b
    c_alias = c
    d_alias = d
    a.replace(hub, 0)
    if y > 0
      hub2.replace(b, 0)
    else
      hub2.replace(c, 0)
    end
    if x > 0
      hub.replace(b, 0)
    else
      hub.replace(c, 0)
    end
    a.link(0).link(0).read(1)
    hub.link(0).read(4)
    if y > 0
      hub2.replace(b, 0)
    else
      hub2.replace(c, 0)
    end
    hub2.link(0).read(2)
    a.replace(d, 0)
    hub.link(0).read(3)
    hub2.link(0).read(5)
  end
end

owner = Node.new(10)
puts(owner.local(1, 1))
puts(owner.local(23, -4))
puts(owner.local(-1, 87))
puts(owner.local(0, 0))
puts(owner.read(1))
