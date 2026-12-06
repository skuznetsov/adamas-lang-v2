lib ForeignSlot
  fun gc_base = GC_base(pointer : ::Void*) : ::Void*
  fun pthread_key_create(key : ::UInt64*, destructor : ::Void* ->) : ::Int32
  fun pthread_setspecific(key : ::UInt64, value : ::Void*) : ::Int32
  fun pthread_getspecific(key : ::UInt64) : ::Void*
  fun pthread_key_delete(key : ::UInt64) : ::Int32
  fun exit(status : ::Int32) : ::NoReturn
end

class ForeignCounter
  def initialize(@value : ::Int32)
  end

  def bump(delta : ::Int32) : ::Int32
    @value &+ delta
  end
end

first = ForeignCounter.new(11)
second = ForeignCounter.new(37)
selected = second
::ForeignSlot.exit(1) unless ::ForeignSlot.gc_base(first.as(::Void*)) == first.as(::Void*)
key = 0_u64
::ForeignSlot.exit(1) unless ::ForeignSlot.pthread_key_create(pointerof(key), nil) == 0
::ForeignSlot.exit(1) unless ::ForeignSlot.pthread_setspecific(key, selected.as(::Void*)) == 0
::ForeignSlot.exit(1) unless ::ForeignSlot.pthread_getspecific(key) == selected.as(::Void*)
::ForeignSlot.exit(1) unless ::ForeignSlot.pthread_key_delete(key) == 0
puts(selected.bump(1))
puts(first.bump(1))
