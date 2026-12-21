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
    b_alias = b
    c = ::Node.new(30)
    a.replace(b_alias, 0)
    b.replace(a, 0)
    c.replace(b, 0)
    c.link(1).link(2).link(3).read(2)
    b_alias.step(3)
    d = ::Node.new(40)
    d.replace(c, 0)
    a.replace(c, 0)
    c.replace(d, 0)
    c_alias = c
    c_alias.step(3)
    barrier = ::Node.new(99)
    a.link(4).link(5).read(1)
  end
end

owner = Node.new(10)
puts(owner.local(10))
puts(owner.read(1))
