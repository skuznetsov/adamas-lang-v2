# Pouch and Crate have no Int32 field. Methods use them only to reach a Leaf.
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

class Pouch
  def initialize(@leaf : ::Leaf)
  end

  def leaf(unused : ::Int32) : ::Leaf
    @leaf
  end

  def put(other : ::Leaf, unused : ::Int32) : ::Int32
    @leaf = other
    3
  end
end

class Crate
  def initialize(@pouch : ::Pouch)
    @peer = self
  end

  def pouch(unused : ::Int32) : ::Pouch
    @pouch
  end

  def peer(unused : ::Int32) : ::Crate
    @peer
  end
end

class Node
  def initialize(@value : ::Int32)
  end

  # The holder leads to the caller's object.
  def borrow(leaf : ::Leaf, value : ::Int32) : ::Int32
    pouch = ::Pouch.new(leaf)
    pouch.leaf(0).read(100)
  end

  # The holder has nothing to do with the arithmetic.
  def beside(leaf : ::Leaf, value : ::Int32) : ::Int32
    own = ::Leaf.new(value, 1)
    own.add(1)
    pouch = ::Pouch.new(leaf)
    own.add(2)
    own.read(200)
  end

  def inside(value : ::Int32) : ::Int32
    own = ::Leaf.new(value, 1)
    pouch = ::Pouch.new(own)
    own.add(1)
    pouch.leaf(0).read(300)
  end

  # The path crosses two holders and a link from one of them to itself.
  def deep(value : ::Int32) : ::Int32
    own = ::Leaf.new(value, 1)
    pouch = ::Pouch.new(own)
    crate = ::Crate.new(pouch)
    own.add(1)
    crate.peer(0).pouch(0).leaf(0).read(400)
  end

  def choose(value : ::Int32) : ::Int32
    first = ::Leaf.new(value, 1)
    second = ::Leaf.new(50, 2)
    pouch = ::Pouch.new(first)
    if value > 3
      pouch.put(second, 0)
    else
      pouch.put(first, 0)
    end
    first.add(1)
    pouch.leaf(0).read(500)
  end

  # Only one arm leads to the caller's object.
  def differ(leaf : ::Leaf, value : ::Int32) : ::Int32
    own = ::Leaf.new(value, 1)
    pouch = ::Pouch.new(own)
    if value > 3
      pouch.put(leaf, 0)
    else
      pouch.put(own, 0)
    end
    own.add(1)
    pouch.leaf(0).read(600)
  end

  def unread(value : ::Int32) : ::Int32
    own = ::Leaf.new(value, 1)
    pouch = ::Pouch.new(own)
    own.add(1)
  end
end

node = Node.new(1)
leaf = Leaf.new(20, 21)
puts(node.borrow(leaf, 0))
puts(leaf.add(3))
puts(node.borrow(leaf, 0))
puts(node.beside(leaf, 30))
puts(node.inside(40))
puts(node.deep(50))
puts(node.choose(3))
puts(node.choose(4))
puts(node.differ(leaf, 3))
puts(node.differ(leaf, 4))
puts(node.unread(60))
puts(leaf.read(0))
