class Payload
  def initialize(@value : ::Int32)
  end

  def read(delta : ::Int32) : ::Int32
    @value + delta
  end
end

class State
  def initialize(@value : ::Int32)
  end

  def mark(delta : ::Int32) : ::Int32
    @value = @value + delta
    @value
  end

  def read(unused : ::Int32) : ::Int32
    @value + unused
  end
end

class Holder
  def initialize(@first : ::Int32, @left : ::Payload, @second : ::Int32, @right : ::Payload, @third : ::Int32)
  end

  def fresh(first : ::Int32, left : ::Payload, second : ::Int32, right : ::Payload, third : ::Int32) : ::Holder
    made = ::Holder.new(third, right, second, left, first)
    made
  end

  def replace(value : ::Payload, unused : ::Int32) : ::Int32
    @left = value
    0
  end

  def left(unused : ::Int32) : ::Payload
    @left
  end

  def right(unused : ::Int32) : ::Payload
    @right
  end

  def first(unused : ::Int32) : ::Int32
    @first + unused
  end

  def second(unused : ::Int32) : ::Int32
    @second + unused
  end

  def third(unused : ::Int32) : ::Int32
    @third + unused
  end
end

original = Payload.new(11)
replacement = Payload.new(71)
state = State.new(10)
factory = Holder.new(31, original, 37, replacement, 41)
saved = factory.left(0)
alias_factory = factory
puts(alias_factory.replace(replacement, 0))
made = factory.fresh(state.mark(1) + 2, saved, (state.mark(2) + 3), saved, state.mark(4) + 5)
left = made.left(0)
right = made.right(0)
puts(made.first(0))
puts(made.second(0))
puts(made.third(0))
puts(left.read(1))
puts(right.read(2))
puts(state.read(0))
