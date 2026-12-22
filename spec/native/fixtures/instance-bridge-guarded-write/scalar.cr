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

  def change(delta : ::Int32) : ::Int32
    if @value > delta
      @value = @value + delta
    else
      @value &+ delta
    end
    @value
  end

  def local(value : ::Int32) : ::Int32
    a = ::Node.new(0)
    b = ::Node.new(value)
    c = ::Node.new(30)
    if value > 10
      a.replace(c, 0)
    else
      a.replace(b, 0)
    end
    a.link(0).read(1)
    b.change(10)
    a.link(0).read(2)
  end
end

owner = Node.new(0)
puts(owner.local(9))
puts(owner.local(10))
puts(owner.local(11))
