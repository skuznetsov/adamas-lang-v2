class Counter
  def initialize(@value : ::Int32)
  end

  def bump(delta : ::Int32) : ::Int32
    @value + delta
  end
end

class Holder
  def initialize(@item : ::Counter)
  end

  def item(unused : ::Int32) : ::Counter
    @item
  end
end

first = Counter.new(11)
second = Counter.new(37)
selected = second
holder = Holder.new(selected)
kept = holder.item(0)
puts(kept.bump(1))
