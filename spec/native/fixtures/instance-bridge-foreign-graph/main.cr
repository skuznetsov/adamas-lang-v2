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

class Envelope
  def initialize(@holder : ::Holder)
  end

  def holder(unused : ::Int32) : ::Holder
    @holder
  end
end

first = Payload.new(11)
second = Payload.new(37)
third = Payload.new(71)
holder = Holder.new(first)
other_holder = Holder.new(third)
envelope = Envelope.new(holder)
other_envelope = Envelope.new(other_holder)
alias_holder = holder
puts(alias_holder.replace(second, 0))
selected = envelope
before_holder = selected.holder(0)
before_payload = before_holder.item(0)
puts(before_payload.bump(1))
::ForeignSlot.exit(1) unless ::ForeignSlot.gc_base(first.as(::Void*)) == first.as(::Void*)
key = 0_u64
::ForeignSlot.exit(1) unless ::ForeignSlot.pthread_key_create(pointerof(key), nil) == 0
::ForeignSlot.exit(1) unless ::ForeignSlot.pthread_setspecific(key, selected.as(::Void*)) == 0
::ForeignSlot.exit(1) unless ::ForeignSlot.pthread_getspecific(key) == selected.as(::Void*)
::ForeignSlot.exit(1) unless ::ForeignSlot.pthread_key_delete(key) == 0
puts(alias_holder.replace(third, 0))
after_holder = envelope.holder(0)
after_payload = after_holder.item(0)
puts(after_payload.bump(1))
