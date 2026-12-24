class Left
  def initialize(@value : ::Int32)
  end

  def read(delta : ::Int32) : ::Int32
    @value &+ delta
  end
end

class Right
  def initialize(@extra : ::Int32, @value : ::Int32)
  end

  def read(delta : ::Int32) : ::Int32
    @value &+ delta
  end
end

class Holder
  def initialize(@tag : ::Int32, @right : ::Right, @left : ::Left)
  end

  def fresh(left : ::Left, tag : ::Int32, right : ::Right) : ::Holder
    made = ::Holder.new(tag, right, left)
    made
  end

  def left(unused : ::Int32) : ::Left
    @left
  end

  def right(unused : ::Int32) : ::Right
    @right
  end

  def tag(delta : ::Int32) : ::Int32
    @tag &+ delta
  end
end

first = Left.new(11)
second = Right.new(23, 71)
factory = Holder.new(91, second, first)
made = factory.fresh(first, 37, second)
item = made.right(0)
other = made.left(0)
puts(item.read(1))
puts(made.tag(2))
puts(other.read(3))
