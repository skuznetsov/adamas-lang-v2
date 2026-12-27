class Table
  def initialize
    @items = StaticArray(::Int32, 8).new(0)
    @marks = StaticArray(::Int32, 8).new(0)
    @short = StaticArray(::Int32, 5).new(0)
  end

  def set(index : ::Int32, value : ::Int32) : ::Int32
    @items[index] = value
    value
  end

  # Both the element and its use as an index occur twice.
  def count(index : ::Int32) : ::Int32
    @marks[@items[index]] = @marks[@items[index]] &+ 1
    @marks[@items[index]]
  end

  # Two arrays of one length share a check, a shorter one does not.
  def lengths(index : ::Int32) : ::Int32
    first = @items[index]
    second = @marks[index]
    first &+ second &+ @short[index]
  end

  # The store can change the element, so its use as an index is checked again.
  def stored(index : ::Int32, value : ::Int32) : ::Int32
    first = @marks[@items[index]]
    @items[value] = value
    first &+ @marks[@items[index]]
  end

  # A store to the other array keeps the element.
  def kept(index : ::Int32, value : ::Int32) : ::Int32
    first = @short[@items[index]]
    @marks[value] = value
    first &+ @short[@items[index]]
  end

  # The local has another value.
  def moved(index : ::Int32) : ::Int32
    place = index
    first = @items[place]
    place = place + 1
    first &+ @items[place]
  end

  # An access in one arm says nothing after the branch.
  def arm(index : ::Int32, value : ::Int32) : ::Int32
    result = 0
    if value > 0
      result = @items[index]
      result = result &+ @items[index]
    else
      result = value
    end
    result &+ @items[index]
  end

  # An access before the branch covers both arms and what follows.
  def arms(index : ::Int32, value : ::Int32) : ::Int32
    result = @items[index]
    if value > 0
      result = result &+ @marks[index]
    else
      @marks[index] = value
    end
    result &+ @marks[index]
  end

  # The loop moves one index and keeps the other. Its store reaches the
  # element that the next iteration reads.
  def rounds(index : ::Int32, count : ::Int32) : ::Int32
    place = index
    total = @items[place]
    turn = 0
    while count > turn
      total = total &+ @items[index]
      total = total &+ @marks[@items[place]]
      @items[place] = turn
      place = place &- 1
      turn = turn + 1
    end
    total &+ @items[place]
  end

  # The method that it calls can store into the array. The index is the same.
  def renewed(index : ::Int32, value : ::Int32) : ::Int32
    first = @marks[@items[index]]
    set(index, value)
    first &+ @marks[@items[index]]
  end

  # A later iteration reads the element that the call stores.
  def called(index : ::Int32, count : ::Int32) : ::Int32
    total = @marks[@items[index]]
    turn = 0
    while count > turn
      total = total &+ @marks[@items[index]]
      set(index, turn)
      turn = turn + 1
    end
    total
  end

  # A loop that may not run proves nothing after it.
  def maybe(index : ::Int32, count : ::Int32) : ::Int32
    total = 0
    turn = 0
    while count > turn
      total = total &+ @items[index]
      turn = turn + 1
    end
    total &+ @items[index]
  end
end

table = Table.new
puts(table.set(0, 3))
puts(table.set(1, 4))
puts(table.set(2, -1))
puts(table.set(7, 2))
puts(table.count(0))
puts(table.count(-8))
puts(table.count(2))
puts(table.count(-6))
puts(table.lengths(3))
puts(table.lengths(-5))
puts(table.stored(0, 1))
puts(table.stored(0, 0))
puts(table.kept(-1, 4))
puts(table.moved(6))
puts(table.arm(1, 1))
puts(table.arm(1, 0))
puts(table.arms(3, 0))
puts(table.arms(3, 1))
puts(table.arms(-4, 1))
puts(table.rounds(1, 2))
puts(table.rounds(1, 0))
puts(table.maybe(7, 3))
puts(table.maybe(7, 0))
puts(table.renewed(2, 0))
puts(table.set(2, 7))
puts(table.called(2, 5))
