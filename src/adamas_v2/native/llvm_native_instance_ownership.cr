require "./native_instance_ownership"

module AdamasV2
  # A counter precedes the measured object, leaving its class header and field
  # layout intact. No owned pointer crosses into the GC ABI.
  class LLVMNativeInstanceOwnership
    private PREFIX_BYTES = 8_u64

    def initialize(@proof : NativeInstanceOwnership | NativeInstanceMainFrame, @elide : Bool, @lines : Array(String?))
      @stack = @proof.as?(NativeInstanceMainFrame)
      raise ArgumentError.new("frame storage requires ownership elision") if @stack && !@elide
    end

    private def heap : NativeInstanceOwnership
      @proof.as(NativeInstanceOwnership)
    end

    def declarations(joined : Bool) : Nil
      return if @stack
      # LLVM 22 can still infer allocator semantics and fold away the
      # null trap if nobuiltin appears only at the call sites.
      @lines << "declare ptr @malloc(i64) nobuiltin"
      @lines << "declare void @free(ptr) nobuiltin"
      return if @elide
      counters(atomic: false)
      counters(atomic: true) if joined
    end

    # Extra owners are local aliases, immutable field edges or a joined
    # capture. Even Int32::MAX constructions with Int32::MAX fields each
    # plus one alias per instruction fit in a signed 64-bit count.
    private def counters(*, atomic : Bool) : Nil
      name = atomic ? "atomic" : "arc"
      {"retain", "release"}.each do |operation|
        retain = operation == "retain"
        op = retain ? "add" : "sub"
        @lines << "define internal void @adamas_#{name}_#{operation}(ptr %object) {"
        @lines << "  %base = getelementptr inbounds i8, ptr %object, i64 -#{PREFIX_BYTES}"
        if atomic
          order = retain ? "monotonic" : "acq_rel"
          @lines << "  %old = atomicrmw #{op} ptr %base, i64 1 #{order}, align 8"
        else
          @lines << "  %old = load i64, ptr %base, align 8"
          @lines << "  %next = #{op} i64 %old, 1"
          @lines << "  store i64 %next, ptr %base, align 8"
        end
        unless retain
          @lines << "  %last = icmp eq i64 %old, 1"
          @lines << "  br i1 %last, label %destroy, label %done"
          @lines << "destroy:"
          @lines << "  call void @free(ptr %base)"
          @lines << "  br label %done"
          @lines << "done:"
        end
        @lines << "  ret void"
        @lines << "}"
      end
    end

    def begin_main : Nil
      return unless frame = @stack
      # Separate entry allocas give each object a distinct origin. A single
      # arena with interior pointers retained dead stores after LLVM O2.
      frame.each_object do |id, bytes|
        @lines << "  #{pointer(id)} = alloca i8, i64 #{bytes}, align 8"
      end
      frame.each_factory_site do |result_id, site_index, bytes|
        @lines << "  #{factory_result_pointer(result_id, site_index)} = alloca i8, i64 #{bytes}, align 8"
      end
    end

    def factory_results? : Bool
      @stack.try(&.factory_results?) || false
    end

    def factory_site_count(result_id : Int32) : Int32
      @stack.try(&.factory_site_count(result_id)) || 0
    end

    def factory_result_pointer(result_id : Int32, site_index : Int32 = 0) : String
      raise ArgumentError.new("factory result site index must be nonnegative") if site_index < 0
      site_index == 0 ? "%factory_result_#{result_id}" : "%factory_result_#{result_id}_#{site_index}"
    end

    def allocate(id : Int32, bytes : UInt64, &check : String ->) : String
      object = pointer(id)
      return object if @stack
      base = @elide ? object : "%counted_#{id}"
      size = @elide ? bytes : bytes + PREFIX_BYTES
      # Keep the allocator and its checked failure observable at O2.
      @lines << "  #{base} = call ptr @malloc(i64 #{size})"
      yield base
      unless @elide
        @lines << "  store i64 1, ptr #{base}, align 8"
        @lines << "  #{object} = getelementptr inbounds i8, ptr #{base}, i64 #{PREFIX_BYTES}"
      end
      object
    end

    def pointer(id : Int32) : String
      "%allocated_#{id}"
    end

    def retain(reference : ProjectNativeInstanceReference) : Nil
      return if @elide
      retain_owner(heap.origin(reference))
    end

    def retain_fields(id : Int32) : Nil
      return if @elide
      heap.each_child(id) { |child| retain_owner(child) }
    end

    private def retain_owner(id : Int32) : Nil
      @lines << "  call void @adamas_#{family(id)}_retain(ptr #{pointer(id)})"
    end

    private def release_owner(id : Int32) : Nil
      @lines << "  call void @adamas_#{family(id)}_release(ptr #{pointer(id)})"
    end

    private def family(id : Int32) : String
      heap.atomic?(id) ? "atomic" : "arc"
    end

    def drop_capture : Nil
      @lines << "  call void @adamas_atomic_release(ptr %worker_receiver)" unless @elide
    end

    def finish_instruction(index : Int32) : Nil
      return if @stack
      heap.each_drop(index) do |id, aliases|
        if @elide
          @lines << "  call void @free(ptr #{pointer(id)})"
        else
          # Release aliases and the dominating owner after all uses and joins.
          (aliases + 1).times { release_owner(id) }
          # A holder dies after all incoming owners. Its immutable outgoing
          # references are known before emission, so no freed memory is read.
          heap.each_child(id) { |child| release_owner(child) }
        end
      end
    end
  end
end
