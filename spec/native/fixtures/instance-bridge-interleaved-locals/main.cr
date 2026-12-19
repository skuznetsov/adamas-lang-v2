class Alpha
  def initialize(@value : ::Int32)
  end

  def local(value : ::Int32) : ::Int32
    result = ::Alpha.new(value)
    result.bump(1)
  end

  def fresh(value : ::Int32) : ::Alpha
    result = ::Alpha.new(value)
    result
  end

  def bump(delta : ::Int32) : ::Int32
    @value + delta
  end
end

class Beta
  def initialize(@value : ::Int32)
  end

  def local(value : ::Int32) : ::Int32
    result = ::Beta.new(value)
    result.bump(1)
  end

  def bump(delta : ::Int32) : ::Int32
    @value + delta
  end
end

a = Alpha.new(1)
b = Beta.new(2)
puts(a.local(10))
first = a.fresh(20)
alias_first = first
puts(b.local(30))
puts(a.local(40))
puts(b.local(50))
puts(alias_first.bump(1))
