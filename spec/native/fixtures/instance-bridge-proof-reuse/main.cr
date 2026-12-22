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

  def local(x : ::Int32, y : ::Int32) : ::Int32
    d = ::Node.new(x)
    a = ::Node.new(10)
    hub = ::Node.new(50)
    b = ::Node.new(20)
    c = ::Node.new(30)
    hub2 = ::Node.new(60)
    if y > 0
      hub.replace(b, 0)
    else
      hub.replace(c, 0)
    end
    hub2.replace(b, 0)
    if x > 0
      a.replace(hub, 0)
    else
      a.replace(d, 0)
    end
    a.link(0).link(0).read(1)
    if x > 20
      a.replace(hub, 0)
    else
      if x > 10
        a.replace(hub2, 0)
      else
        if x > 0
          a.replace(hub, 0)
        else
          a.replace(c, 0)
        end
      end
    end
    a.link(0).link(0).read(2)
  end
end

owner = Node.new(0)
puts(owner.local(1, -1))
puts(owner.local(11, -1))
puts(owner.local(21, 1))
