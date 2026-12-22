class Holder
  def initialize(@value : ::Int32)
    @link = self
  end

  def choose(choice : ::Int32) : ::Holder
    a = ::Holder.new(11)
    b = ::Holder.new(22)
    c = ::Holder.new(33)
    d = ::Holder.new(44)
    if choice > 15
      if choice > 20
        a
      else
        b
      end
    else
      unless choice > 10
        c
      else
        if choice > 20
          d
        else
          b
        end
      end
    end
  end

  def read(delta : ::Int32) : ::Int32
    @value + delta
  end
end

factory = Holder.new(0)
isolated = Holder.new(99)
low = factory.choose(10)
lower = factory.choose(11)
middle = factory.choose(15)
upper = factory.choose(16)
boundary = factory.choose(20)
high = factory.choose(21)
neighbor = factory.choose(9)
puts(low.read(1))
puts(lower.read(1))
puts(middle.read(1))
puts(upper.read(1))
puts(boundary.read(1))
puts(high.read(1))
puts(neighbor.read(1))
puts(isolated.read(1))
