lib ForeignSlot
  fun gc_base = GC_base(pointer : ::Void*) : ::Void*
  fun pthread_key_create(key : ::UInt64*, destructor : ::Void* ->) : ::Int32
  fun pthread_setspecific(key : ::UInt64, value : ::Void*) : ::Int32
  fun pthread_getspecific(key : ::UInt64) : ::Void*
  fun pthread_key_delete(key : ::UInt64) : ::Int32
  fun exit(status : ::Int32) : ::NoReturn
end

class Payload
  def initialize(@value : ::Int32)
  end

  def bump(delta : ::Int32) : ::Int32
    @value &+ delta
  end
end

class Holder
  def initialize(@item : ::Payload)
  end

  def replace(item : ::Payload, unused : ::Int32) : ::Int32
    @item = item
    17
  end

  def item(unused : ::Int32) : ::Payload
    @item
  end
end

class Pair
  def initialize(@left : ::Holder, @right : ::Holder)
  end

  def left(unused : ::Int32) : ::Holder
    @left
  end

  def right(unused : ::Int32) : ::Holder
    @right
  end
end

first = Payload.new(11)
second = Payload.new(37)
unretained = Payload.new(71)
left = Holder.new(first)
right = Holder.new(second)
unused_holder = Holder.new(unretained)
pair = Pair.new(left, right)
replacement = Payload.new(93)
left_before = pair.left(0)
right_before = pair.right(0)
first_before = left_before.item(0)
second_before = right_before.item(0)
puts(first_before.bump(1))
puts(second_before.bump(1))
::ForeignSlot.exit(1) unless ::ForeignSlot.gc_base(unretained.as(::Void*)) == unretained.as(::Void*)
key = 0_u64
::ForeignSlot.exit(1) unless ::ForeignSlot.pthread_key_create(pointerof(key), nil) == 0
::ForeignSlot.exit(1) unless ::ForeignSlot.pthread_setspecific(key, pair.as(::Void*)) == 0
::ForeignSlot.exit(1) unless ::ForeignSlot.pthread_getspecific(key) == pair.as(::Void*)
::ForeignSlot.exit(1) unless ::ForeignSlot.pthread_key_delete(key) == 0
alias_left = left
puts(alias_left.replace(replacement, 0))
left_after = pair.left(0)
right_after = pair.right(0)
left_payload = left_after.item(0)
right_payload = right_after.item(0)
puts(left_payload.bump(1))
puts(right_payload.bump(1))
