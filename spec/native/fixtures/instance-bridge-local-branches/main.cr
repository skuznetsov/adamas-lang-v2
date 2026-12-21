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

  def local(value : ::Int32) : ::Int32
    a = ::Node.new(value)
    b = ::Node.new(20)
    c = ::Node.new(30)
    d = ::Node.new(40)
    e = ::Node.new(50)
    b_alias = b
    e_alias = e
    if value > 10
      if value > 20
        c.replace(b, 0)
      else
        c.replace(e, 0)
      end
    else
      if value > 0
        c.replace(b, 0)
      else
        c.replace(e, 0)
      end
    end
    if value > 20
      d.replace(b, 0)
    else
      d.replace(e, 0)
    end
    if value > 10
      if value > 20
        a.replace(c, 0)
      else
        a.replace(d, 0)
      end
    else
      if value > 0
        a.replace(c, 0)
      else
        a.replace(d, 0)
      end
    end
    b_alias.step(3)
    e_alias.step(4)
    barrier = ::Node.new(99)
    a.link(0).link(0).read(1)
  end
end

owner = Node.new(10)
puts(owner.local(10))
puts(owner.read(1))
