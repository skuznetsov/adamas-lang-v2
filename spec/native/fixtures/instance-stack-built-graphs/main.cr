# Methods pass their own objects to later constructors, so a graph can
# consist entirely of private objects of several classes.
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

  def put(other : ::Leaf, unused : ::Int32) : ::Int32
    @leaf = other
    3
  end
end

class Tree
  def initialize(@tag : ::Int32, @branch : ::Branch)
  end

  def branch(unused : ::Int32) : ::Branch
    @branch
  end
end

# The parameters come in the opposite order to the getters.
class Pair
  def initialize(@second : ::Leaf, @first : ::Leaf, @tag : ::Int32)
  end

  def first(unused : ::Int32) : ::Leaf
    @first
  end

  def second(unused : ::Int32) : ::Leaf
    @second
  end
end

class Crate
  def initialize(@leaf : ::Leaf)
  end

  def leaf(unused : ::Int32) : ::Leaf
    @leaf
  end
end

class Node
  def initialize(@value : ::Int32)
  end

  def deep(value : ::Int32) : ::Int32
    own = ::Leaf.new(value, 1)
    branch = ::Branch.new(7, own)
    tree = ::Tree.new(8, branch)
    own.add(2)
    tree.branch(0).leaf(0).read(100)
  end

  def replace(value : ::Int32) : ::Int32
    first = ::Leaf.new(value, 1)
    branch = ::Branch.new(7, first)
    tree = ::Tree.new(8, branch)
    second = ::Leaf.new(60, 2)
    tree.branch(0).leaf(0).read(0)
    branch.put(second, 0)
    second.add(3)
    first.add(1)
    tree.branch(0).leaf(0).read(10)
  end

  def choose(value : ::Int32) : ::Int32
    first = ::Leaf.new(value, 1)
    second = ::Leaf.new(20, 2)
    third = ::Leaf.new(30, 3)
    branch = ::Branch.new(7, first)
    if value > 3
      branch.put(second, 0)
    else
      branch.put(third, 0)
    end
    branch.leaf(0).read(1)
  end

  def pair(value : ::Int32) : ::Int32
    a = ::Leaf.new(value, 1)
    b = ::Leaf.new(80, 2)
    pair = ::Pair.new(a, b, 9)
    twin = ::Pair.new(b, b, 9)
    twin.second(0).read(4)
    pair.first(0).read(0)
    pair.second(0).read(5)
  end

  def crate(value : ::Int32) : ::Int32
    own = ::Leaf.new(value, 1)
    same = own
    crate = ::Crate.new(same)
    own.add(1)
    crate.leaf(0).read(5)
  end

  # The path ends at the caller's Leaf.
  def borrow(leaf : ::Leaf, value : ::Int32) : ::Int32
    branch = ::Branch.new(7, leaf)
    tree = ::Tree.new(8, branch)
    tree.branch(0).leaf(0).read(300)
  end
end

node = Node.new(1)
leaf = Leaf.new(20, 21)
puts(node.deep(40))
puts(node.replace(50))
puts(node.choose(3))
puts(node.choose(4))
puts(node.pair(70))
puts(node.crate(10))
puts(node.borrow(leaf, 0))
puts(leaf.read(0))
