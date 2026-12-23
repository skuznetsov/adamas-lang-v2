class Payload
  def initialize(@value : ::Int32)
  end

  def bump(delta : ::Int32) : ::Int32
    @value &+ delta
  end
end

class Holder
  def initialize(@payload : ::Payload)
  end

  def get(unused : ::Int32) : ::Payload
    @payload
  end
end

payload = Payload.new(17)
left = Holder.new(payload)
right = Holder.new(payload)
first = left.get(0)
second = right.get(0)
puts(first.bump(1) + second.bump(2) + first.bump(1))
