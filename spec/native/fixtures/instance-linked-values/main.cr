# Methods that end a linked call by computing with one field of the object
# they reach. None of them writes a field or creates an object.
class Item
  def initialize(@value : ::Int32)
  end

  def value : ::Int32
    @value
  end

  def add(x : ::Int32) : ::Int32
    @value + x
  end

  def wrap(x : ::Int32) : ::Int32
    @value &+ x
  end

  def from(x : ::Int32) : ::Int32
    x - @value
  end

  def scaled(x : ::Int32) : ::Int32
    (@value * 3 + x * 2 - 1) // 2
  end

  def negated : ::Int32
    -@value
  end

  def set(x : ::Int32) : ::Int32
    @value = x
    x
  end
end

class Node
  def initialize(@tag : ::Int32, @item : ::Item)
    @link = self
  end

  def tag : ::Int32
    @tag
  end

  def item : ::Item
    @item
  end

  def link : ::Node
    @link
  end

  def link_at(n : ::Int32) : ::Node
    @link
  end

  def join(other : ::Node, n : ::Int32) : ::Int32
    @link = other
    0
  end

  def wrap(item : ::Item, n : ::Int32) : ::Node
    made = ::Node.new(n, item)
    made.item.value
    made
  end

  # Reads the same field before and after a store.
  def stores(x : ::Int32) : ::Int32
    item = ::Item.new(x)
    node = ::Node.new(1, item)
    node.item.wrap(2147483647)
    item.set(40)
    node.item.value
    node.item.scaled(x)
  end

  # The choice decides which object the last call reads.
  def choose(x : ::Int32) : ::Int32
    low = ::Item.new(100)
    high = ::Item.new(x)
    near = ::Node.new(1, low)
    far = ::Node.new(2, high)
    own = ::Node.new(3, low)
    if x > 5
      own.join(far, 0)
    else
      own.join(near, 0)
    end
    own.link.tag
    own.link.item.negated
    own.link_at(7).item.value
  end

  def leads(other : ::Node, x : ::Int32) : ::Int32
    item = ::Item.new(x)
    own = ::Node.new(3, item)
    own.join(other, 0)
    own.link.tag
  end

  def beyond(other : ::Node, x : ::Int32) : ::Int32
    item = ::Item.new(x)
    own = ::Node.new(3, item)
    own.join(other, 0)
    own.link.link.item.from(x)
  end

  def factory(x : ::Int32) : ::Int32
    item = ::Item.new(x)
    own = ::Node.new(3, item)
    made = own.wrap(item, 8)
    made.item.negated
    made.link.tag
  end
end

first = Item.new(11)
second = Item.new(20)
one = Node.new(1, first)
two = Node.new(2, second)
puts(one.stores(9))
puts(one.choose(5))
puts(one.choose(6))
puts(one.leads(two, 4))
puts(one.beyond(two, 4))
puts(one.factory(-7))
made = one.wrap(second, 30)
puts(made.item.value)
