# Methods link their own Leaf into their own Branch. The field starts with
# the caller's Leaf because a constructor takes only formals and literals.
class Leaf
  def initialize(@n : ::Int32, @more : ::Int32)
  end

  def read(delta : ::Int32) : ::Int32
    @n + delta
  end

  def add(delta : ::Int32) : ::Int32
    @n = @n + delta
    @n
  end
end

class Branch
  def initialize(@tag : ::Int32, @leaf : ::Leaf)
    @peer = self
  end

  def leaf(unused : ::Int32) : ::Leaf
    @leaf
  end

  def peer(unused : ::Int32) : ::Branch
    @peer
  end

  def put(other : ::Leaf, unused : ::Int32) : ::Int32
    @leaf = other
    3
  end

  def link(other : ::Branch, unused : ::Int32) : ::Int32
    @peer = other
    5
  end
end

class Node
  def initialize(@value : ::Int32)
  end

  # The same path reaches the caller's Leaf first and the private one later.
  def swap(leaf : ::Leaf, value : ::Int32) : ::Int32
    branch = ::Branch.new(7, leaf)
    branch.leaf(0).read(0)
    own = ::Leaf.new(value, 1)
    branch.put(own, 0)
    own.add(2)
    branch.leaf(0).read(100)
  end

  def choose(leaf : ::Leaf, value : ::Int32) : ::Int32
    branch = ::Branch.new(8, leaf)
    first = ::Leaf.new(value, 1)
    second = ::Leaf.new(50, 2)
    if value > 3
      branch.put(first, 0)
    else
      branch.put(second, 0)
    end
    branch.leaf(0).read(1)
  end

  def share(leaf : ::Leaf, value : ::Int32) : ::Int32
    left = ::Branch.new(9, leaf)
    right = ::Branch.new(10, leaf)
    own = ::Leaf.new(value, 3)
    left.put(own, 0)
    right.put(own, 0)
    left.leaf(0).read(0)
    own.add(5)
    right.leaf(0).read(200)
  end

  # A cycle of one class leads to a link to another.
  def ring(leaf : ::Leaf, value : ::Int32) : ::Int32
    a = ::Branch.new(1, leaf)
    b = ::Branch.new(2, leaf)
    own = ::Leaf.new(value, 4)
    a.link(b, 0)
    b.link(a, 0)
    b.put(own, 0)
    a.peer(0).peer(0).leaf(0).read(0)
    a.peer(0).peer(0).peer(0).leaf(0).read(300)
  end
end

node = Node.new(1)
leaf = Leaf.new(20, 21)
other = Leaf.new(30, 31)
branch = Branch.new(6, leaf)
puts(node.swap(leaf, 40))
puts(node.choose(leaf, 3))
puts(node.choose(leaf, 4))
puts(node.share(leaf, 60))
puts(node.ring(leaf, 70))
puts(branch.put(other, 0))
puts(leaf.read(0))
puts(branch.leaf(0).read(0))
