class Counter
  def initialize(@value : ::Int32, @other : ::Int32)
  end

  def advance(delta : ::Int32) : ::Int32
    if @value > 0
      if @other > delta
        @value = @value + delta
      else
        @value = @value &- delta
      end
    else
      @value = @value &+ delta
    end
    @value
  end
end

owner = Counter.new(10, 5)
copy = owner
puts(copy.advance(3))
puts(owner.advance(14))
puts(copy.advance(4))
