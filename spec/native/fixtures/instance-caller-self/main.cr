class Node
  def initialize(@value : ::Int32)
    @link = self
  end

  def fresh(value : ::Int32) : ::Node
    made = ::Node.new(value)
    made
  end

  def link(unused : ::Int32) : ::Node
    @link
  end

  def replace(other : ::Node, unused : ::Int32) : ::Int32
    @link = other
    17
  end

  def read(delta : ::Int32) : ::Int32
    @value &+ delta
  end
end

owner = Node.new(0)
first = owner.fresh(10)
saved = first.link(0)
second = owner.fresh(20)
second_saved = second.link(0)
alias_first = first
puts(alias_first.replace(second, 0))
after = alias_first.link(0)
puts(saved.read(1))
puts(second_saved.read(2))
puts(after.read(3))
puts(first.link(0).read(4))
