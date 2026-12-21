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
    c_alias = c
    if value > 0
      a.replace(b, 0)
    else
      a.replace(c, 0)
    end
    b_alias.step(3)
    c_alias.step(4)
    barrier = ::Node.new(99)
    a.link(0).read(1)
  end
end

owner = Node.new(10)
puts(owner.local(10))
puts(owner.read(1))
