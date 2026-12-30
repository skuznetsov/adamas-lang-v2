module AdamasV2
  private class ScalarLLVMEmitter
    # The plan binds each tag to the checked result or failure layout. These
    # adapters use Darwin's read, close, and thread-local errno directly.
    private def emit_descriptor_adapter(plan : ScalarDescriptorPlan) : Nil
      case plan.kind
      when .take_fd?
        emit_descriptor_take(plan)
      when .read_bytes?, .await_bytes?
        emit_descriptor_read(plan)
      when .close_fd?
        emit_descriptor_close(plan)
      else
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "invalid descriptor adapter")
      end
    end

    private def emit_descriptor_take(plan : ScalarDescriptorPlan) : Nil
      @lines << "  %descriptor.fd = load volatile i32, ptr %arg0, align 4"
      @lines << "  %descriptor.invalid = icmp slt i32 %descriptor.fd, 0"
      @lines << "  br i1 %descriptor.invalid, label %descriptor.take.failed, label %descriptor.take.ok"
      emit_label("descriptor.take.failed")
      emit_store(ScalarValueType::EnumValue, enum_tag_constant(plan.error_tag.to_s), "%error")
      @lines << "  ret i2 1"
      emit_label("descriptor.take.ok")
      @lines << "  store volatile i32 -1, ptr %arg0, align 4"
      emit_store(ScalarValueType::Int32, "%descriptor.fd", "%result")
      @lines << "  ret i2 0"
    end

    private def emit_descriptor_read(plan : ScalarDescriptorPlan) : Nil
      width = plan.width
      awaiting = plan.kind.await_bytes?
      buffer = awaiting ? "%pending.buffer" : "%descriptor.buffer"
      if awaiting
        # Validate the saved prefix before computing any buffer address.
        @lines << "  %descriptor.saved.position = load i64, ptr %pending.position, align 1"
        @lines << "  %descriptor.position.valid = icmp ult i64 %descriptor.saved.position, #{width}"
        @lines << "  br i1 %descriptor.position.valid, label %descriptor.read.start, label %descriptor.read.invalid"
        emit_label("descriptor.read.start")
      else
        @lines << "  %descriptor.buffer = alloca [#{width} x i8], align 1"
      end
      @lines << "  br label %descriptor.read.loop"
      emit_label("descriptor.read.loop")
      # An interrupted read retains the position reached by earlier reads.
      initial = awaiting ? "%descriptor.saved.position, %descriptor.read.start" : "0, %entry"
      @lines << "  %descriptor.position = phi i64 [ #{initial} ], [ %descriptor.next, %descriptor.read.advance ], [ %descriptor.position, %descriptor.read.errno ]"
      if awaiting
        # Charge every syscall, including an interrupted read. The sentinel
        # -1 keeps the ordinary pump's unlimited behavior.
        @lines << "  %descriptor.budget = load i64, ptr %pending.budget, align 8"
        @lines << "  %descriptor.can.read = icmp ne i64 %descriptor.budget, 0"
        @lines << "  br i1 %descriptor.can.read, label %descriptor.read.charge, label %descriptor.read.pending"
        emit_label("descriptor.read.charge")
        @lines << "  %descriptor.unlimited = icmp eq i64 %descriptor.budget, -1"
        @lines << "  %descriptor.budget.decremented = sub i64 %descriptor.budget, 1"
        @lines << "  %descriptor.budget.next = select i1 %descriptor.unlimited, i64 -1, i64 %descriptor.budget.decremented"
        @lines << "  store i64 %descriptor.budget.next, ptr %pending.budget, align 8"
      end
      @lines << "  %descriptor.remaining = sub i64 #{width}, %descriptor.position"
      @lines << "  %descriptor.destination = getelementptr i8, ptr #{buffer}, i64 %descriptor.position"
      @lines << "  %descriptor.count = call i64 @read(i32 %arg0, ptr %descriptor.destination, i64 %descriptor.remaining)"
      @lines << "  %descriptor.has.bytes = icmp sgt i64 %descriptor.count, 0"
      @lines << "  br i1 %descriptor.has.bytes, label %descriptor.read.received, label %descriptor.read.no.bytes"
      emit_label("descriptor.read.received")
      # A read implementation returning more than requested would violate the
      # buffer bound and invalidate the position on the next iteration.
      @lines << "  %descriptor.count.valid = icmp ule i64 %descriptor.count, %descriptor.remaining"
      @lines << "  br i1 %descriptor.count.valid, label %descriptor.read.advance, label %descriptor.read.invalid"
      emit_label("descriptor.read.advance")
      @lines << "  %descriptor.next = add i64 %descriptor.position, %descriptor.count"
      @lines << "  %descriptor.full = icmp eq i64 %descriptor.next, #{width}"
      @lines << "  br i1 %descriptor.full, label %descriptor.read.item, label %descriptor.read.loop"
      emit_label("descriptor.read.no.bytes")
      @lines << "  %descriptor.eof = icmp eq i64 %descriptor.count, 0"
      @lines << "  br i1 %descriptor.eof, label %descriptor.read.eof, label %descriptor.read.errno"
      emit_label("descriptor.read.eof")
      @lines << "  %descriptor.empty = icmp eq i64 %descriptor.position, 0"
      @lines << "  br i1 %descriptor.empty, label %descriptor.read.end, label %descriptor.read.short"
      emit_label("descriptor.read.end")
      emit_store(ScalarValueType::EnumValue, enum_tag_constant(plan.end_tag.to_s), "%result")
      @lines << "  ret i2 0"
      emit_label("descriptor.read.short")
      short = enum_tag_constant(plan.short_tag.to_s)
      short = emit_enum_insert(short, "%descriptor.position", 1)
      emit_store(ScalarValueType::EnumValue, short, "%error")
      @lines << "  ret i2 1"
      emit_label("descriptor.read.errno")
      @lines << "  %descriptor.errno.ptr = call ptr @__error()"
      @lines << "  %descriptor.errno = load i32, ptr %descriptor.errno.ptr, align 4"
      # Darwin EINTR is 4. A retry uses the same position and remaining size.
      @lines << "  %descriptor.interrupted = icmp eq i32 %descriptor.errno, 4"
      if awaiting
        @lines << "  br i1 %descriptor.interrupted, label %descriptor.read.loop, label %descriptor.read.not.interrupted"
        emit_label("descriptor.read.not.interrupted")
        # Darwin EAGAIN and EWOULDBLOCK are both 35.
        @lines << "  %descriptor.would.block = icmp eq i32 %descriptor.errno, 35"
        @lines << "  br i1 %descriptor.would.block, label %descriptor.read.pending, label %descriptor.read.failed"
        emit_label("descriptor.read.pending")
        @lines << "  store i64 %descriptor.position, ptr %pending.position, align 1"
        @lines << "  ret i2 3"
      else
        @lines << "  br i1 %descriptor.interrupted, label %descriptor.read.loop, label %descriptor.read.failed"
      end
      emit_label("descriptor.read.failed")
      error = enum_tag_constant(plan.error_tag.to_s)
      error = emit_enum_insert(error, emit_to_word(ScalarValueType::Int32, "%descriptor.errno"), 1)
      error = emit_enum_insert(error, "%descriptor.position", 2)
      emit_store(ScalarValueType::EnumValue, error, "%error")
      @lines << "  ret i2 1"
      emit_label("descriptor.read.item")
      item = enum_tag_constant(plan.item_tag.to_s)
      width.times do |index|
        pointer = temp
        byte = temp
        word = temp
        @lines << "  #{pointer} = getelementptr i8, ptr #{buffer}, i64 #{index}"
        @lines << "  #{byte} = load i8, ptr #{pointer}, align 1"
        @lines << "  #{word} = zext i8 #{byte} to i64"
        item = emit_enum_insert(item, word, index + 1)
      end
      @lines << "  store i64 0, ptr %pending.position, align 1" if awaiting
      emit_store(ScalarValueType::EnumValue, item, "%result")
      @lines << "  ret i2 0"
      emit_label("descriptor.read.invalid")
      @lines << "  call void @llvm.trap()"
      @lines << "  unreachable"
    end

    private def emit_descriptor_close(plan : ScalarDescriptorPlan) : Nil
      # A close failure may already have released the descriptor. Never retry.
      @lines << "  %descriptor.close.status = call i32 @close(i32 %arg0)"
      @lines << "  %descriptor.close.ok = icmp eq i32 %descriptor.close.status, 0"
      @lines << "  br i1 %descriptor.close.ok, label %descriptor.close.success, label %descriptor.close.failed"
      emit_label("descriptor.close.success")
      emit_store(ScalarValueType::Int32, "0", "%result")
      @lines << "  ret i2 0"
      emit_label("descriptor.close.failed")
      @lines << "  %descriptor.errno.ptr = call ptr @__error()"
      @lines << "  %descriptor.errno = load i32, ptr %descriptor.errno.ptr, align 4"
      error = enum_tag_constant(plan.error_tag.to_s)
      error = emit_enum_insert(error, emit_to_word(ScalarValueType::Int32, "%descriptor.errno"), 1)
      emit_store(ScalarValueType::EnumValue, error, "%error")
      @lines << "  ret i2 1"
    end
  end
end
