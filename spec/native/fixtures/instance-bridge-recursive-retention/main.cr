class RecursionPayload
  def initialize(@value : ::Int32)
  end

  def bump(delta : ::Int32) : ::Int32
    @value + delta
  end
end

class RecursionHolder
  def initialize(@item : ::RecursionPayload)
  end

  def item(unused : ::Int32) : ::RecursionPayload
    @item
  end

  def left(item : ::RecursionPayload, depth : ::Int32) : ::Int32
    if depth > 0
      self.right(item, depth &- 1)
    else
      11
    end
  end

  def right(item : ::RecursionPayload, depth : ::Int32) : ::Int32
    @item = item
    if depth > 0
      self.left(item, depth &- 1)
    else
      37
    end
  end
end

initial = RecursionPayload.new(3)
retained = RecursionPayload.new(71)
holder = RecursionHolder.new(initial)
puts(holder.left(retained, 3))
after = holder.item(0)
puts(after.bump(1))
