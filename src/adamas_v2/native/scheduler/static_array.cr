module AdamasV2
  # The scheduler encodes even UInt8 as a full word. This layout does
  # not describe an I/O buffer, a native Crystal array or a public C type.
  class SchedulerStaticArrayLayout
    getter element : SchedulerValueType
    getter length : Int32

    private def initialize(@element, @length)
    end

    def self.checked?(element : SchedulerValueType, length : Int32) : self?
      return if element.local_only? || element.width <= 0
      return unless length.in?(1..(64 // element.width))
      new(element, length)
    end

    def stride_words : Int32
      @element.width
    end

    def words : Int32
      stride_words * @length
    end

    # Ask the actual C target to validate the three backing stores. A
    # declared but unused type does not reserve a task frame or a channel.
    def self.emit_carriers(io : IO) : Nil
      {"ad_task.v", "ad_task.message", "ad_run.pool"}.each do |field|
        owner, member = field.split('.')
        bound = owner == "ad_task" ? "AD_LOCALS" : "AD_POOL_WORDS"
        io << "_Static_assert(_Generic(&((#{owner} *)0)->#{member}, int32_t (*)[#{bound}]: 1, default: 0)" \
              " && _Alignof(#{owner}) >= 4 && __builtin_offsetof(#{owner}, #{member}) % 4 == 0," \
              " \"StaticArray carrier #{field}\");\n"
      end
    end

    def emit_abi(io : IO) : Nil
      io << "_Static_assert(sizeof(int32_t[#{stride_words}]) == #{4 * stride_words}" \
            " && sizeof(int32_t[#{@length}][#{stride_words}]) == #{4 * words}" \
            " && _Alignof(int32_t[#{@length}][#{stride_words}]) == 4," \
            " \"StaticArray stride, extent or alignment\");\n"
    end
  end
end
