# A method that creates objects calls other methods that also create objects.
# Every caller uses its own objects after the nested call returns.
class Tail
  def initialize(@a : ::Int32, @b : ::Int32)
  end

  def add(delta : ::Int32) : ::Int32
    @b = @b + delta
    @b
  end
end

class Leaf
  def initialize(@value : ::Int32)
  end

  def read(delta : ::Int32) : ::Int32
    @value + delta
  end

  def add(delta : ::Int32) : ::Int32
    @value = @value + delta
    @value
  end

  # Main and other methods call this one.
  def pair(value : ::Int32) : ::Int32
    first = ::Leaf.new(value)
    second = ::Leaf.new(value)
    first.add(1)
    second.add(2)
    first.add(3)
  end

  # Only another method calls this one, and only this one creates a Tail.
  def one(value : ::Int32) : ::Int32
    made = ::Tail.new(1, value)
    made.add(5)
  end
end

class Cell
  def initialize(@value : ::Int32)
    @next = self
  end

  def next(unused : ::Int32) : ::Cell
    @next
  end

  def link(other : ::Cell, unused : ::Int32) : ::Int32
    @next = other
    17
  end

  def read(delta : ::Int32) : ::Int32
    @value + delta
  end

  def add(delta : ::Int32) : ::Int32
    @value = @value + delta
    @value
  end

  def work(value : ::Int32) : ::Int32
    leaf = ::Leaf.new(value)
    own = ::Cell.new(9)
    leaf.pair(3)
    own.add(1)
    leaf.add(4)
  end
end

class Node
  def initialize(@value : ::Int32)
  end

  def read(delta : ::Int32) : ::Int32
    @value + delta
  end

  def deep(value : ::Int32) : ::Int32
    first = ::Cell.new(value)
    second = ::Cell.new(40)
    first.link(second, 0)
    first.work(5)
    second.add(2)
    second.work(6)
    first.next(0).read(100)
  end

  def siblings(value : ::Int32) : ::Int32
    leaf = ::Leaf.new(value)
    leaf.pair(1)
    leaf.one(2)
    leaf.add(3)
  end

  def chain(value : ::Int32) : ::Int32
    cell = ::Cell.new(value)
    cell.work(6)
  end

  def last(value : ::Int32) : ::Int32
    leaf = ::Leaf.new(value)
    leaf.add(1)
    leaf.one(7)
  end
end

node = Node.new(10)
leaf = Leaf.new(50)
puts(node.deep(60))
puts(node.siblings(70))
puts(node.chain(80))
puts(node.last(90))
puts(leaf.pair(30))
puts(node.read(0))
puts(leaf.read(0))
