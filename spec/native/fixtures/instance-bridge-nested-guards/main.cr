class Holder
  def initialize(@value : ::Int32)
    @link = self
  end

  def choose(choice : ::Int32) : ::Holder
    a = ::Holder.new(11)
    b = ::Holder.new(22)
    c = ::Holder.new(33)
    d = ::Holder.new(44)
    if choice > 0
      if choice > 0
        a
      else
        b
      end
    else
      unless choice > 0
        c
      else
        d
      end
    end
  end

  def read(delta : ::Int32) : ::Int32
    @value + delta
  end
end

factory = Holder.new(0)
isolated = Holder.new(99)
positive = factory.choose(1)
zero = factory.choose(0)
negative = factory.choose(-1)
puts(positive.read(1))
puts(zero.read(1))
puts(negative.read(1))
puts(isolated.read(1))
