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

class Node
  def initialize(@item : ::Payload)
    @link = self
  end

  def replace(other : ::Node, unused : ::Int32) : ::Int32
    @link = other
    17
  end

  def link(unused : ::Int32) : ::Node
    @link
  end

  def item(unused : ::Int32) : ::Payload
    @item
  end
end

first = Payload.new(11)
second = Payload.new(37)
self_payload = Payload.new(71)
borrowed = Payload.new(93)
a = Node.new(first)
b = Node.new(second)
c = Node.new(self_payload)
puts(a.replace(b, 0))
puts(b.replace(a, 0))
a_next = a.link(0)
b_next = b.link(0)
c_next = c.link(0)
a_next_item = a_next.item(0)
b_next_item = b_next.item(0)
c_next_item = c_next.item(0)
puts(a_next_item.bump(1))
puts(b_next_item.bump(1))
puts(c_next_item.bump(1))
::ForeignSlot.exit(1) unless ::ForeignSlot.gc_base(borrowed.as(::Void*)) == borrowed.as(::Void*)
key = 0_u64
::ForeignSlot.exit(1) unless ::ForeignSlot.pthread_key_create(pointerof(key), nil) == 0
::ForeignSlot.exit(1) unless ::ForeignSlot.pthread_setspecific(key, a.as(::Void*)) == 0
::ForeignSlot.exit(1) unless ::ForeignSlot.pthread_getspecific(key) == a.as(::Void*)
::ForeignSlot.exit(1) unless ::ForeignSlot.pthread_key_delete(key) == 0
a_back = a_next.link(0)
b_back = b_next.link(0)
c_back = c_next.link(0)
a_back_item = a_back.item(0)
b_back_item = b_back.item(0)
c_back_item = c_back.item(0)
puts(a_back_item.bump(1))
puts(b_back_item.bump(1))
puts(c_back_item.bump(1))
