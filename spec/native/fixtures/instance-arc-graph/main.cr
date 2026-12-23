class GraphPayload
  def initialize(@value : ::Int32)
  end

  def bump(delta : ::Int32) : ::Int32
    @value + delta
  end
end

class GraphHolder
  def initialize(@item : ::GraphPayload)
  end

  def item(unused : ::Int32) : ::GraphPayload
    @item
  end
end

payload = GraphPayload.new(17)
first = GraphHolder.new(payload)
second = GraphHolder.new(payload)
left = first.item(0)
right = second.item(0)
puts(left.bump(1))
puts(right.bump(2))
