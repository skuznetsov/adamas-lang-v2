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
      if choice > 25
        if choice > 35
          a
        else
          if choice > 30
            d
          else
            c
          end
        end
      else
        if choice > 20
          c
        else
          b
        end
      end
    else
      if choice > 10
        b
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
low = factory.choose(9)
lower = factory.choose(10)
first = factory.choose(11)
middle = factory.choose(15)
above = factory.choose(16)
boundary = factory.choose(20)
upper = factory.choose(21)
second = factory.choose(25)
after = factory.choose(26)
last = factory.choose(30)
late = factory.choose(31)
top = factory.choose(35)
high = factory.choose(36)
puts(low.read(1))
puts(lower.read(1))
puts(first.read(1))
puts(middle.read(1))
puts(above.read(1))
puts(boundary.read(1))
puts(upper.read(1))
puts(second.read(1))
puts(after.read(1))
puts(last.read(1))
puts(late.read(1))
puts(top.read(1))
puts(high.read(1))
puts(isolated.read(1))
