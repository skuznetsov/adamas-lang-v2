lib ForeignSlot
  fun gc_base = GC_base(pointer : ::Void*) : ::Void*
  fun pthread_key_create(key : ::UInt64*, destructor : ::Void* ->) : ::Int32
  fun pthread_setspecific(key : ::UInt64, value : ::Void*) : ::Int32
  fun pthread_getspecific(key : ::UInt64) : ::Void*
  fun pthread_key_delete(key : ::UInt64) : ::Int32
  fun exit(status : ::Int32) : ::NoReturn
end

class Node
  def initialize
    @link = self
  end

  def replace(other : ::Node, unused : ::Int32) : ::Int32
    @link = other
    17
  end
end

borrowed = Node.new
a = Node.new
b = Node.new
puts(a.replace(b, 0))
::ForeignSlot.exit(1) unless ::ForeignSlot.gc_base(borrowed.as(::Void*)) == borrowed.as(::Void*)
key = 0_u64
::ForeignSlot.exit(1) unless ::ForeignSlot.pthread_key_create(pointerof(key), nil) == 0
::ForeignSlot.exit(1) unless ::ForeignSlot.pthread_setspecific(key, a.as(::Void*)) == 0
::ForeignSlot.exit(1) unless ::ForeignSlot.pthread_getspecific(key) == a.as(::Void*)
::ForeignSlot.exit(1) unless ::ForeignSlot.pthread_key_delete(key) == 0
