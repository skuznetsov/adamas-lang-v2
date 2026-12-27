module AdamasV2
  private class ScalarLLVMEmitter
    # The caller owns the state storage and must leave it at the same address
    # until completion or cancellation. No caller memory is changed on an
    # invalid call or when the descriptor cannot be used nonblockingly.
    private def emit_pending_export_wrapper(entry : ScalarEmissionEntry, export : ProjectScalarExport, pending : ScalarPendingPlan) : Nil
      state_bytes = pending.words.to_i64 * 8
      @lines << <<-LLVM
      define i32 @#{export.name}(ptr %state, i32 %action, ptr %slot, ptr %out) {
      entry:
        %missing.state = icmp eq ptr %state, null
        %missing.out = icmp eq ptr %out, null
        %missing = or i1 %missing.state, %missing.out
        br i1 %missing, label %invalid, label %ranges
      ranges:
        %state.addr = ptrtoint ptr %state to i64
        %slot.addr = ptrtoint ptr %slot to i64
        %out.addr = ptrtoint ptr %out to i64
        %state.align = and i64 %state.addr, 7
        %scalar.addr = or i64 %slot.addr, %out.addr
        %scalar.align = and i64 %scalar.addr, 3
        %alignment = or i64 %state.align, %scalar.align
        %aligned = icmp eq i64 %alignment, 0
        ; With aligned pointers, either scalar overlaps iff its start is inside.
        %slot.offset = sub i64 %slot.addr, %state.addr
        %out.offset = sub i64 %out.addr, %state.addr
        %slot.clear = icmp uge i64 %slot.offset, #{state_bytes}
        %out.clear = icmp uge i64 %out.offset, #{state_bytes}
        %distinct = icmp ne ptr %out, %slot
        %clear = and i1 %slot.clear, %out.clear
        %disjoint = and i1 %clear, %distinct
        %valid.memory = and i1 %aligned, %disjoint
        br i1 %valid.memory, label %dispatch, label %invalid
      dispatch:
        %phase = load i64, ptr %state, align 8
        %identity.ptr = getelementptr i64, ptr %state, i64 1
        %position.ptr = getelementptr i64, ptr %state, i64 2
        %has.slot = icmp ne ptr %slot, null
        %starting = icmp eq i32 %action, #{ScalarPendingPlan::Action::Start.value}
        switch i32 %action, label %invalid [
          i32 #{ScalarPendingPlan::Action::Start.value}, label %start
          i32 #{ScalarPendingPlan::Action::Resume.value}, label %active
          i32 #{ScalarPendingPlan::Action::Cancel.value}, label %active
        ]
      start:
        %fresh = icmp eq i64 %phase, 0
        %can.start = and i1 %fresh, %has.slot
        br i1 %can.start, label %start.fd, label %invalid
      start.fd:
        %fd.start = load volatile i32, ptr %slot, align 4
        %negative.start = icmp slt i32 %fd.start, 0
        br i1 %negative.start, label %start.transfer, label %flags
      active:
        %pending = icmp eq i64 %phase, 2
        %no.slot = icmp eq ptr %slot, null
        %can.continue = and i1 %pending, %no.slot
        br i1 %can.continue, label %owner, label %invalid
      owner:
        %identity = load ptr, ptr %identity.ptr, align 8
        %same = icmp eq ptr %identity, %state
        %handle.ptr = getelementptr i64, ptr %state, i64 #{pending.handle_word}
        %saved = load i32, ptr %handle.ptr, align 4
        %valid.fd = icmp sge i32 %saved, 0
        %owned = and i1 %same, %valid.fd
        br i1 %owned, label %continue, label %invalid
      continue:
        %cancel = icmp eq i32 %action, #{ScalarPendingPlan::Action::Cancel.value}
        br i1 %cancel, label %close, label %resume
      resume:
        %position = load i64, ptr %position.ptr, align 8
        %valid.position = icmp ult i64 %position, #{pending.width}
        br i1 %valid.position, label %flags, label %invalid
      flags:
        ; Darwin F_GETFL = 3, O_NONBLOCK = 4. Never change shared flags.
        %fd = phi i32 [ %fd.start, %start.fd ], [ %saved, %resume ]
        %flags.value = call i32 (i32, i32, ...) @fcntl(i32 %fd, i32 3)
        %flags.ok = icmp sge i32 %flags.value, 0
        %bit = and i32 %flags.value, 4
        %nonblocking = icmp ne i32 %bit, 0
        %can.read = and i1 %flags.ok, %nonblocking
        br i1 %can.read, label %ready, label %not.nonblocking
      ready:
        br i1 %starting, label %start.transfer, label %invoke
      start.transfer:
        store ptr %state, ptr %identity.ptr, align 8
        store i64 0, ptr %position.ptr, align 8
        store i64 1, ptr %state, align 8
        br label %invoke
      close:
        store i64 3, ptr %state, align 8
        %close.status = call i32 @close(i32 %saved)
        %close.ok = icmp eq i32 %close.status, 0
        br i1 %close.ok, label %cancelled, label %close.failed
      cancelled:
        store i32 0, ptr %out, align 4
        ret i32 #{ScalarPendingPlan::Status::Cancelled.value}
      close.failed:
        %errno.ptr = call ptr @__error()
        %errno = load i32, ptr %errno.ptr, align 4
        store i32 %errno, ptr %out, align 4
        ret i32 #{ScalarPendingPlan::Status::CloseFailed.value}
      invoke:
        %result = alloca i32, align 4
        %overflow = call i1 @#{transport_symbol(entry)}(ptr %slot, ptr %result, ptr %state)
        br i1 %overflow, label %overflow.exit, label %returned
      overflow.exit:
        call void @llvm.trap()
        unreachable
      returned:
        %phase.returned = load i64, ptr %state, align 8
        %still.pending = icmp eq i64 %phase.returned, 2
        br i1 %still.pending, label %waiting, label %done
      waiting:
        ret i32 #{ScalarPendingPlan::Status::Pending.value}
      done:
        %value = load i32, ptr %result, align 4
        store i32 %value, ptr %out, align 4
        store i64 3, ptr %state, align 8
        ret i32 #{ScalarPendingPlan::Status::Done.value}
      invalid:
        ret i32 #{ScalarPendingPlan::Status::Invalid.value}
      not.nonblocking:
        ret i32 #{ScalarPendingPlan::Status::NotNonblocking.value}
      }
      LLVM
      @lines << ""
    end
  end
end
