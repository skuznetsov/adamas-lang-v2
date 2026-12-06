class ThreadCounter
  def initialize(@value : ::Int32)
  end

  def bump(delta : ::Int32) : ::Int32
    @value &+ delta
  end

  def add_again(delta : ::Int32) : ::Int32
    @value &+ delta
  end
end

first = ::ThreadCounter.new(11)
second = ::ThreadCounter.new(37)
selected = second
result = 0
::Thread.new { result = selected.bump(1) }.join
puts(result)
puts(first.add_again(2))
