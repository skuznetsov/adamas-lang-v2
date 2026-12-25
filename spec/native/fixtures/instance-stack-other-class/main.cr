# Only methods create Small, Wide, Holder and Cell. Small is smaller than
# its creator Node, Wide is larger, and the others hold references.
class Small
  def initialize(@n : ::Int32)
  end

  def add(delta : ::Int32) : ::Int32
    @n = @n + delta
    @n
  end
end

class Wide
  def initialize(@a : ::Int32, @b : ::Int32, @c : ::Int32, @d : ::Int32, @e : ::Int32, @f : ::Int32)
  end

  def add(delta : ::Int32) : ::Int32
    @f = @f + delta
    @f
  end

  def first(delta : ::Int32) : ::Int32
    @a + delta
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
end

class Holder
  def initialize(@item : ::Node, @tag : ::Int32)
  end

  def item(unused : ::Int32) : ::Node
    @item
  end

  def tag(delta : ::Int32) : ::Int32
    @tag + delta
  end
end

class Node
  def initialize(@value : ::Int32, @more : ::Int32)
  end

  def read(delta : ::Int32) : ::Int32
    @value + delta
  end

  def small(value : ::Int32) : ::Int32
    made = ::Small.new(value)
    made.add(1)
  end

  def wide(value : ::Int32) : ::Int32
    made = ::Wide.new(value, 2, 3, 4, 5, 6)
    made.add(10)
    made.first(100)
  end

  def mixed(value : ::Int32) : ::Int32
    small = ::Small.new(value)
    wide = ::Wide.new(1, 2, 3, 4, 5, value)
    own = ::Node.new(value, 9)
    small.add(1)
    wide.add(2)
    small.add(3)
    own.read(4)
    wide.add(5)
  end

  def cells(value : ::Int32) : ::Int32
    small = ::Small.new(value)
    first = ::Cell.new(value)
    second = ::Cell.new(40)
    small.add(1)
    first.link(second, 0)
    second.add(2)
    first.next(0).read(100)
  end

  def choose(value : ::Int32) : ::Int32
    first = ::Cell.new(value)
    second = ::Cell.new(40)
    third = ::Cell.new(50)
    if value > 3
      first.link(second, 0)
    else
      first.link(third, 0)
    end
    first.next(0).read(1)
  end

  def hold(item : ::Node, tag : ::Int32) : ::Int32
    holder = ::Holder.new(item, 7)
    holder.tag(1)
    holder.item(0).read(1000)
  end
end

first = Node.new(10, 11)
second = Node.new(20, 21)
puts(first.small(30))
puts(first.wide(40))
puts(second.mixed(50))
puts(second.cells(60))
puts(first.choose(3))
puts(first.choose(4))
puts(first.hold(second, 0))
puts(first.read(0))
puts(second.read(0))
