# Methods store the caller's object into their own objects with a setter.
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
  end

  def leaf(unused : ::Int32) : ::Leaf
    @leaf
  end

  def tagged(delta : ::Int32) : ::Int32
    @tag + delta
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

  def hold(other : ::Branch, unused : ::Int32) : ::Int32
    @branch = other
    5
  end
end

class Node
  def initialize(@value : ::Int32)
    @next = self
  end

  def next_node(unused : ::Int32) : ::Node
    @next
  end

  def read(delta : ::Int32) : ::Int32
    @value + delta
  end

  def link(other : ::Node, unused : ::Int32) : ::Int32
    @next = other
    4
  end

  # An allocation follows the store.
  def lend(leaf : ::Leaf, value : ::Int32) : ::Int32
    own = ::Leaf.new(value, 1)
    branch = ::Branch.new(7, own)
    branch.leaf(0).read(0)
    branch.put(leaf, 0)
    own.add(1)
    later = ::Leaf.new(5, 6)
    later.add(1)
    branch.leaf(0).read(100)
  end

  # The last link is private again.
  def reclaim(leaf : ::Leaf, value : ::Int32) : ::Int32
    own = ::Leaf.new(value, 1)
    branch = ::Branch.new(7, own)
    branch.put(leaf, 0)
    branch.leaf(0).read(0)
    branch.put(own, 0)
    own.add(2)
    branch.leaf(0).read(10)
  end

  # The path passes a private Branch and ends at the caller's Leaf.
  def deep(leaf : ::Leaf, value : ::Int32) : ::Int32
    own = ::Leaf.new(value, 1)
    branch = ::Branch.new(7, own)
    same = branch
    tree = ::Tree.new(8, same)
    branch.put(leaf, 0)
    tree.branch(0).leaf(0).read(300)
  end

  # The store replaces both results of the choice.
  def settle(leaf : ::Leaf, value : ::Int32) : ::Int32
    first = ::Leaf.new(value, 1)
    second = ::Leaf.new(20, 2)
    branch = ::Branch.new(7, first)
    if value > 3
      branch.put(second, 0)
    else
      branch.put(first, 0)
    end
    branch.put(leaf, 0)
    branch.leaf(0).read(1000)
  end

  # Both holders lead to the caller's object.
  def agree(leaf : ::Leaf, value : ::Int32) : ::Int32
    own = ::Leaf.new(value, 1)
    first = ::Branch.new(7, leaf)
    second = ::Branch.new(8, own)
    tree = ::Tree.new(9, first)
    second.put(leaf, 0)
    if value > 3
      tree.hold(second, 0)
    else
      tree.hold(first, 0)
    end
    tree.branch(0).leaf(0).read(2000)
  end

  # Only one holder leads to the caller's object.
  def differ(leaf : ::Leaf, value : ::Int32) : ::Int32
    own = ::Leaf.new(value, 1)
    first = ::Branch.new(7, leaf)
    second = ::Branch.new(8, own)
    tree = ::Tree.new(9, first)
    if value > 3
      tree.hold(second, 0)
    else
      tree.hold(first, 0)
    end
    tree.branch(0).leaf(0).read(3000)
  end

  # The caller's object is in the lower state, not in the first one.
  def differ_low(leaf : ::Leaf, value : ::Int32) : ::Int32
    own = ::Leaf.new(value, 1)
    first = ::Branch.new(7, leaf)
    second = ::Branch.new(8, own)
    tree = ::Tree.new(9, first)
    if value > 3
      tree.hold(first, 0)
    else
      tree.hold(second, 0)
    end
    tree.branch(0).leaf(0).read(4000)
  end

  # One arm stores the caller's object.
  def pick(leaf : ::Leaf, value : ::Int32) : ::Int32
    own = ::Leaf.new(value, 1)
    branch = ::Branch.new(7, own)
    if value > 3
      branch.put(leaf, 0)
    else
      branch.put(own, 0)
    end
    own.add(1)
    branch.leaf(0).read(5000)
  end

  # A nested arm stores it, and an allocation follows.
  def pick_nested(leaf : ::Leaf, value : ::Int32) : ::Int32
    own = ::Leaf.new(value, 1)
    spare = ::Leaf.new(60, 2)
    branch = ::Branch.new(7, own)
    unless value > 9
      if value > 3
        branch.put(leaf, 0)
      else
        branch.put(spare, 0)
      end
    else
      branch.put(own, 0)
    end
    later = ::Leaf.new(5, 6)
    later.add(1)
    branch.leaf(0).read(6000)
  end

  # Both arms store it.
  def pick_both(leaf : ::Leaf, value : ::Int32) : ::Int32
    own = ::Leaf.new(value, 1)
    branch = ::Branch.new(7, own)
    if value > 3
      branch.put(leaf, 0)
    else
      branch.put(leaf, 0)
    end
    branch.leaf(0).read(7000)
  end

  # The last link is private again.
  def pick_back(leaf : ::Leaf, value : ::Int32) : ::Int32
    own = ::Leaf.new(value, 1)
    branch = ::Branch.new(7, own)
    if value > 3
      branch.put(own, 0)
    else
      branch.put(leaf, 0)
    end
    branch.put(own, 0)
    own.add(2)
    branch.leaf(0).read(8000)
  end

  # Nothing reads the link.
  def ignore(leaf : ::Leaf, value : ::Int32) : ::Int32
    own = ::Leaf.new(value, 1)
    branch = ::Branch.new(7, own)
    branch.put(leaf, 0)
    branch.tagged(1)
  end

  # The holder and the caller's object have the class of the method.
  def same_class(other : ::Node, value : ::Int32) : ::Int32
    item = ::Node.new(value)
    item.next_node(0).read(0)
    item.link(other, 0)
    item.next_node(0).read(1)
  end
end

node = Node.new(1)
leaf = Leaf.new(20, 21)
other = Leaf.new(40, 41)
puts(node.lend(leaf, 5))
puts(leaf.add(3))
puts(node.lend(leaf, 5))
puts(node.lend(other, 5))
puts(node.reclaim(leaf, 50))
puts(node.deep(leaf, 6))
puts(node.settle(leaf, 3))
puts(node.settle(other, 4))
puts(node.agree(leaf, 3))
puts(node.agree(leaf, 4))
puts(node.differ(leaf, 3))
puts(node.differ(leaf, 4))
puts(node.differ_low(leaf, 3))
puts(node.differ_low(leaf, 4))
puts(node.pick(leaf, 3))
puts(node.pick(leaf, 4))
puts(node.pick_nested(leaf, 3))
puts(node.pick_nested(leaf, 4))
puts(node.pick_nested(leaf, 10))
puts(node.pick_both(leaf, 3))
puts(node.pick_back(leaf, 3))
puts(node.ignore(other, 1))
puts(node.same_class(node, 9))
puts(leaf.read(0))
puts(other.read(0))
