class Holder
  def initialize(@value : ::Int32)
    @link = self
  end

  def choose(choice : ::Int32) : ::Holder
    a = ::Holder.new(11)
    b = ::Holder.new(22)
    c = ::Holder.new(33)
    d = ::Holder.new(44)
    if choice > 20
      if choice > 10
        a
      else
        d
      end
    else
      unless choice > 10
        unless choice > 15
          c
        else
          d
        end
      else
        b
      end
    end
  end

  def read(delta : ::Int32) : ::Int32
    @value + delta
  end
end

factory = Holder.new(0)
isolated = Holder.new(99)
high = factory.choose(21)
upper = factory.choose(20)
upper_neighbor = factory.choose(19)
lower_neighbor = factory.choose(11)
low = factory.choose(10)
low_neighbor = factory.choose(9)
puts(high.read(1))
puts(upper.read(1))
puts(upper_neighbor.read(1))
puts(lower_neighbor.read(1))
puts(low.read(1))
puts(low_neighbor.read(1))
puts(isolated.read(1))
