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
    unrelated = ::Node.new(40)
    other = ::Node.new(50)
    if value > 0
      if value > 10
        a.replace(b, 0)
      else
        a.replace(c, 0)
      end
    else
      a.replace(c, 0)
    end
    barrier = ::Node.new(99)
    a.link(0).read(1)
    unrelated.step(5)
    a.link(0).read(2)
    unrelated.replace(other, 0)
    a.link(0).read(3)
    b_alias.step(3)
    a.link(0).read(4)
  end
end

owner = Node.new(10)
puts(owner.local(11))
puts(owner.local(1))
puts(owner.local(0))
