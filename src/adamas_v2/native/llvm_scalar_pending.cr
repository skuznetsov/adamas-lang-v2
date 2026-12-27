module AdamasV2
  private class ScalarLLVMEmitter
    # The caller owns the state storage and must leave it at the same address
    # until completion or cancellation. No caller memory is changed on an
    # invalid call or when the descriptor cannot be used nonblockingly.
    private def emit_pending_export_wrapper(entry : ScalarEmissionEntry, export : ProjectScalarExport, pending : ScalarPendingPlan) : Nil
      state_bytes = pending.words.to_i64 * 8
      @lines << <<-LLVM
      define i32 @#{export.name}(ptr %state, i32 %action, ptr %slot, ptr %out) {
        %status = call i32 @.adamas.dispatch(ptr %state, i32 %action, ptr %slot, ptr %out, i64 -1, i1 false)
        ret i32 %status
      }

      ; A probe validates START or RESUME and writes only the watch fd.
      ; Budget 0 registers a preflighted task, 1 advances a ready reader,
      ; and -1 preserves the public manual drive-to-EAGAIN protocol.
      define internal i32 @.adamas.dispatch(ptr %state, i32 %action, ptr %slot, ptr %out, i64 %budget, i1 %probe) {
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
        %registered = icmp eq i64 %budget, 0
        %skip.flags = or i1 %negative.start, %registered
        br i1 %skip.flags, label %ready, label %flags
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
        ; Darwin F_GETFL = 3. Require O_NONBLOCK and a readable access mode.
        ; O_EVTONLY and O_EXEC/O_SEARCH do not grant read access, even if
        ; their O_ACCMODE bits look like O_RDONLY. Never change shared flags.
        %fd = phi i32 [ %fd.start, %start.fd ], [ %saved, %resume ]
        %flags.value = call i32 (i32, i32, ...) @fcntl(i32 %fd, i32 3)
        %flags.ok = icmp sge i32 %flags.value, 0
        %bit = and i32 %flags.value, 4
        %nonblocking = icmp ne i32 %bit, 0
        %access = and i32 %flags.value, 3
        %read.only = icmp eq i32 %access, 0
        %read.write = icmp eq i32 %access, 2
        %read.mode = or i1 %read.only, %read.write
        %special = and i32 %flags.value, 1073774592
        %ordinary = icmp eq i32 %special, 0
        %readable = and i1 %read.mode, %ordinary
        %usable = and i1 %flags.ok, %nonblocking
        %can.read = and i1 %usable, %readable
        br i1 %can.read, label %ready, label %not.nonblocking
      ready:
        %watch.fd = phi i32 [ %fd.start, %start.fd ], [ %fd, %flags ]
        br i1 %probe, label %watch, label %run
      watch:
        store i32 %watch.fd, ptr %out, align 4
        ret i32 #{ScalarPendingPlan::Status::Done.value}
      run:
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
        ; The budget is invocation-local and never enlarges the saved state.
        %budget.ptr = alloca i64, align 8
        store i64 %budget, ptr %budget.ptr, align 8
        %result = alloca i32, align 4
        %overflow = call i1 @#{transport_symbol(entry)}(ptr %slot, ptr %result, ptr %state, ptr %budget.ptr)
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
