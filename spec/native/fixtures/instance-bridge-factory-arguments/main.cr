class Payload
  def initialize(@value : ::Int32)
  end

  def create(value : ::Int32) : ::Payload
    made = ::Payload.new(value)
    made
  end

  def bump(delta : ::Int32) : ::Int32
    @value &+ delta
  end
end

class Token
  def initialize(@value : ::Int32)
  end

  def bump(delta : ::Int32) : ::Int32
    @value &+ delta
  end
end

class Holder
  def initialize(@right : ::Payload, @token : ::Token, @left : ::Payload, @tag : ::Int32)
    @link = self
  end

  def fresh(left : ::Payload, token : ::Token, right : ::Payload) : ::Holder
    made = ::Holder.new(right, token, left, 17)
    made
  end

  def left(unused : ::Int32) : ::Payload
    @left
  end

  def right(unused : ::Int32) : ::Payload
    @right
  end

  def token(unused : ::Int32) : ::Token
    @token
  end

  def link(unused : ::Int32) : ::Holder
    @link
  end

  def tag(unused : ::Int32) : ::Int32
    @tag &+ unused
  end

  def replace(value : ::Payload, unused : ::Int32) : ::Int32
    @left = value
    23
  end
end

first = Payload.new(11)
child = first.create(71)
token = Token.new(101)
factory = Holder.new(first, token, first, 99)
saved_token = factory.token(0)
saved_right = factory.right(0)
made = factory.fresh(saved_right, saved_token, child)
duplicate = factory.fresh(first, token, first)
replacement = Payload.new(31)
saved_left = made.left(0)
alias_holder = made
puts(alias_holder.replace(replacement, 0))
left = made.left(0)
right = made.right(0)
middle = made.token(0)
link = made.link(0)
duplicate_left = duplicate.left(0)
duplicate_right = duplicate.right(0)
puts(saved_left.bump(1))
puts(left.bump(2))
puts(right.bump(3))
puts(middle.bump(4))
puts(link.tag(0))
puts(duplicate_left.bump(5))
puts(duplicate_right.bump(6))
