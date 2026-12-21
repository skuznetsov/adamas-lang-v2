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

  def local(x : ::Int32, y : ::Int32, z : ::Int32) : ::Int32
    a = ::Node.new(10)
    b = ::Node.new(20)
    c = ::Node.new(30)
    d = ::Node.new(40)
    hub = ::Node.new(50)
    hub2 = ::Node.new(60)
    b_alias = b
    c_alias = c
    d_alias = d
    a.replace(d, 0)
    if x > 0
      if y > 0
        a.replace(b, 0)
      else
        a.replace(c, 0)
      end
    else
      if z > 0
        a.replace(c, 0)
      else
        a.replace(d, 0)
      end
    end
    if y > 0
      hub2.replace(c, 0)
    else
      hub2.replace(d, 0)
    end
    b_alias.step(3)
    c_alias.step(4)
    d_alias.step(5)
    barrier = ::Node.new(99)
    a.link(0).read(1)
  end
end

owner = Node.new(10)
puts(owner.local(1, 1, 1))
puts(owner.local(1, 1, 0))
puts(owner.local(1, 0, 1))
puts(owner.local(1, 0, 0))
puts(owner.local(0, 1, 1))
puts(owner.local(0, 1, 0))
puts(owner.local(0, 0, 1))
puts(owner.local(0, 0, 0))
