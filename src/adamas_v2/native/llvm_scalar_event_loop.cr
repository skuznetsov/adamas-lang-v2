module AdamasV2
  private class ScalarLLVMEmitter
    # One watch per task, at the same index. The watch array is local to a
    # run, so no kernel registration or borrowed pointer survives its return.
    private def emit_event_loop(export : ProjectScalarExport, pending : ScalarPendingPlan) : Nil
      @lines << <<-LLVM
      ; Darwin arm64 pollfd: int fd, short events, short revents.
      %adamas.watch = type { i32, i16, i16 }
      ; The last word of the C task is tail padding for 8-byte alignment.
      %adamas.task = type { [#{pending.words} x i64], i32, i32, i32, i32 }
      declare i32 @poll(ptr, i32, i32)
      declare i64 @clock_gettime_nsec_np(i32)
      LLVM
      emit_event_loop_admission
      emit_event_loop_poll_fresh
      emit_event_loop_run(export)
    end

    # Check the entire batch before taking any descriptor. Reuse dispatch
    # validation for address identity, prefix bounds, and nonblocking flags.
    # Returns the number of live readers, or a negative protocol status.
    private def emit_event_loop_admission : Nil
      @lines << <<-LLVM
      define internal i32 @.adamas.prepare(ptr %tasks, i32 %count, ptr %watches) {
      entry:
        br label %check
      check:
        %i = phi i32 [ 0, %entry ], [ %next, %advance ]
        %live = phi i32 [ 0, %entry ], [ %updated, %advance ]
        %task = getelementptr %adamas.task, ptr %tasks, i32 %i
        %slot = getelementptr %adamas.task, ptr %task, i32 0, i32 1
        %status.ptr = getelementptr %adamas.task, ptr %task, i32 0, i32 2
        %phase = load i64, ptr %task, align 8
        %status = load i32, ptr %status.ptr, align 4
        %input = load i32, ptr %slot, align 4
        %watch = getelementptr %adamas.watch, ptr %watches, i32 %i
        %events = getelementptr %adamas.watch, ptr %watch, i32 0, i32 1
        %revents = getelementptr %adamas.watch, ptr %watch, i32 0, i32 2
        store i16 1, ptr %events, align 2
        store i16 0, ptr %revents, align 2
        switch i64 %phase, label %invalid [
          i64 0, label %fresh
          i64 2, label %active
          i64 3, label %terminal
        ]
      terminal:
        %transferred = icmp slt i32 %input, 0
        br i1 %transferred, label %terminal.status, label %invalid
      terminal.status:
        switch i32 %status, label %invalid [
          i32 #{ScalarPendingPlan::Status::Done.value}, label %ignore
          i32 #{ScalarPendingPlan::Status::Cancelled.value}, label %ignore
          i32 #{ScalarPendingPlan::Status::CloseFailed.value}, label %ignore
          i32 #{ScalarPendingPlan::Status::DescriptorLost.value}, label %ignore
        ]
      fresh:
        %initial = icmp eq i32 %status, 0
        br i1 %initial, label %probe, label %invalid
      active:
        %waiting = icmp eq i32 %status, #{ScalarPendingPlan::Status::Pending.value}
        %empty = icmp eq i32 %input, -1
        %resumable = and i1 %waiting, %empty
        br i1 %resumable, label %probe, label %invalid
      probe:
        %action = phi i32 [ #{ScalarPendingPlan::Action::Start.value}, %fresh ], [ #{ScalarPendingPlan::Action::Resume.value}, %active ]
        %arg = phi ptr [ %slot, %fresh ], [ null, %active ]
        %check.status = call i32 @.adamas.dispatch(ptr %task, i32 %action, ptr %arg, ptr %watch, i64 -1, i1 true)
        %ok = icmp eq i32 %check.status, #{ScalarPendingPlan::Status::Done.value}
        br i1 %ok, label %checked, label %refused
      refused:
        ret i32 %check.status
      checked:
        %fd = load i32, ptr %watch, align 4
        %negative = icmp slt i32 %fd, 0
        br i1 %negative, label %ignore, label %unique
      unique:
        %j = phi i32 [ 0, %checked ], [ %later, %compare ]
        %end = icmp eq i32 %j, %i
        br i1 %end, label %advance, label %compare
      compare:
        %other = getelementptr %adamas.watch, ptr %watches, i32 %j
        %previous = load i32, ptr %other, align 4
        %duplicate = icmp eq i32 %previous, %fd
        %later = add i32 %j, 1
        br i1 %duplicate, label %invalid, label %unique
      ignore:
        store i32 -1, ptr %watch, align 4
        br label %advance
      advance:
        %add = phi i32 [ 0, %ignore ], [ 1, %unique ]
        %updated = add i32 %live, %add
        %next = add i32 %i, 1
        %complete = icmp eq i32 %next, %count
        br i1 %complete, label %preflight, label %check
      preflight:
        ; Probe fresh descriptors before any slot is transferred. A valid
        ; F_GETFL does not establish that poll can watch the descriptor.
        %admission = call i32 @.adamas.poll_fresh(ptr %tasks, i32 %count, ptr %watches)
        %admitted = icmp eq i32 %admission, 0
        br i1 %admitted, label %register, label %poll.refused
      poll.refused:
        ret i32 %admission
      register:
        %k = phi i32 [ 0, %preflight ], [ %following, %registered ]
        %state = getelementptr %adamas.task, ptr %tasks, i32 %k
        %current = load i64, ptr %state, align 8
        %new = icmp eq i64 %current, 0
        br i1 %new, label %start, label %registered
      start:
        %source = getelementptr %adamas.task, ptr %state, i32 0, i32 1
        %dest = getelementptr %adamas.task, ptr %state, i32 0, i32 2
        %result = getelementptr %adamas.task, ptr %state, i32 0, i32 3
        %started = call i32 @.adamas.dispatch(ptr %state, i32 #{ScalarPendingPlan::Action::Start.value}, ptr %source, ptr %result, i64 0, i1 false)
        store i32 %started, ptr %dest, align 4
        br label %registered
      registered:
        %following = add i32 %k, 1
        %finished = icmp eq i32 %following, %count
        br i1 %finished, label %ready, label %register
      ready:
        ret i32 %updated
      invalid:
        ret i32 #{ScalarPendingPlan::Status::Invalid.value}
      }
      LLVM
    end

    # Only fresh descriptors are polled here. Pending tasks already own their
    # descriptors and retain the normal dispatch checks on every resume.
    private def emit_event_loop_poll_fresh : Nil
      @lines << <<-LLVM
      define internal i32 @.adamas.poll_fresh(ptr %tasks, i32 %count, ptr %watches) {
      entry:
        %fresh.watches = alloca [#{ScalarPendingPlan::MAX_TASKS} x %adamas.watch], align 8
        br label %build
      build:
        %i = phi i32 [ 0, %entry ], [ %next, %build ]
        %any = phi i1 [ false, %entry ], [ %any.next, %build ]
        %task = getelementptr %adamas.task, ptr %tasks, i32 %i
        %phase = load i64, ptr %task, align 8
        %fresh = icmp eq i64 %phase, 0
        %watch = getelementptr %adamas.watch, ptr %watches, i32 %i
        %fd = load i32, ptr %watch, align 4
        %present = icmp sge i32 %fd, 0
        %check = and i1 %fresh, %present
        %probe.fd = select i1 %check, i32 %fd, i32 -1
        %probe = getelementptr [#{ScalarPendingPlan::MAX_TASKS} x %adamas.watch], ptr %fresh.watches, i32 0, i32 %i
        %events = getelementptr %adamas.watch, ptr %probe, i32 0, i32 1
        %bits = getelementptr %adamas.watch, ptr %probe, i32 0, i32 2
        store i32 %probe.fd, ptr %probe, align 4
        store i16 1, ptr %events, align 2
        store i16 0, ptr %bits, align 2
        %any.next = or i1 %any, %check
        %next = add i32 %i, 1
        %built = icmp eq i32 %next, %count
        br i1 %built, label %choose, label %build
      choose:
        br i1 %any.next, label %poll, label %ready
      poll:
        %rc = call i32 @poll(ptr %fresh.watches, i32 %count, i32 0)
        %error = icmp slt i32 %rc, 0
        br i1 %error, label %poll.error, label %scan
      poll.error:
        %errno.ptr = call ptr @__error()
        %errno = load i32, ptr %errno.ptr, align 4
        %interrupted = icmp eq i32 %errno, 4
        br i1 %interrupted, label %poll, label %failed
      scan:
        %j = phi i32 [ 0, %poll ], [ %following, %advance ]
        %probe.watch = getelementptr [#{ScalarPendingPlan::MAX_TASKS} x %adamas.watch], ptr %fresh.watches, i32 0, i32 %j
        %probe.bits = getelementptr %adamas.watch, ptr %probe.watch, i32 0, i32 2
        %revents = load i16, ptr %probe.bits, align 2
        %nval = and i16 %revents, 32
        %bad = icmp ne i16 %nval, 0
        br i1 %bad, label %invalid.fd, label %advance
      advance:
        %following = add i32 %j, 1
        %complete = icmp eq i32 %following, %count
        br i1 %complete, label %ready, label %scan
      invalid.fd:
        ; The caller still owns this descriptor and the whole batch.
        %bad.errno = call ptr @__error()
        store i32 9, ptr %bad.errno, align 4
        br label %failed
      failed:
        ret i32 #{ScalarPendingPlan::Status::PollFailed.value}
      ready:
        ret i32 0
      }
      LLVM
    end

    # A finite wait shares a single monotonic time budget across registration,
    # interrupted polls, and entire ready batches. Never interrupt user code.
    private def emit_event_loop_run(export : ProjectScalarExport) : Nil
      @lines << <<-LLVM
      define i32 @#{export.name}_run(ptr %tasks, i32 %count, i32 %timeout) {
      entry:
        %watches = alloca [#{ScalarPendingPlan::MAX_TASKS} x %adamas.watch], align 8
        %address = ptrtoint ptr %tasks to i64
        %bits = and i64 %address, 7
        %aligned = icmp eq i64 %bits, 0
        %present = icmp ne ptr %tasks, null
        %storage = and i1 %present, %aligned
        %last = sub i32 %count, 1
        %bounded = icmp ult i32 %last, #{ScalarPendingPlan::MAX_TASKS}
        %valid.timeout = icmp sge i32 %timeout, -1
        %valid.args = and i1 %bounded, %valid.timeout
        %valid = and i1 %storage, %valid.args
        %finite = icmp sgt i32 %timeout, 0
        %once = icmp eq i32 %timeout, 0
        br i1 %valid, label %begin, label %invalid
      begin:
        br i1 %finite, label %clock, label %prepare
      clock:
        ; Darwin CLOCK_MONOTONIC = 6.
        %origin = call i64 @clock_gettime_nsec_np(i32 6)
        %clock.error = icmp eq i64 %origin, 0
        br i1 %clock.error, label %clock.failed, label %prepare
      prepare:
        %start = phi i64 [ %origin, %clock ], [ 0, %begin ]
        %initial = call i32 @.adamas.prepare(ptr %tasks, i32 %count, ptr %watches)
        %has.work = icmp sgt i32 %initial, 0
        br i1 %has.work, label %round, label %prepared.exit
      prepared.exit:
        ret i32 %initial
      round:
        %live = phi i32 [ %initial, %prepare ], [ %live, %retry ], [ %remaining, %again ]
        br i1 %finite, label %deadline, label %wait
      deadline:
        %now = call i64 @clock_gettime_nsec_np(i32 6)
        %lost.clock = icmp eq i64 %now, 0
        br i1 %lost.clock, label %clock.failed, label %time
      time:
        %elapsed = sub i64 %now, %start
        %elapsed.ms = udiv i64 %elapsed, 1000000
        %limit = zext i32 %timeout to i64
        %expired = icmp uge i64 %elapsed.ms, %limit
        %spent = trunc i64 %elapsed.ms to i32
        %left = sub i32 %timeout, %spent
        br i1 %expired, label %pending, label %wait
      wait:
        %ms = phi i32 [ %timeout, %round ], [ %left, %time ]
        %rc = call i32 @poll(ptr %watches, i32 %count, i32 %ms)
        %failure = icmp slt i32 %rc, 0
        br i1 %failure, label %error, label %wake
      error:
        %errno.ptr = call ptr @__error()
        %errno = load i32, ptr %errno.ptr, align 4
        %interrupted = icmp eq i32 %errno, 4
        br i1 %interrupted, label %retry, label %failed
      retry:
        br i1 %once, label %pending, label %round
      wake:
        %empty = icmp eq i32 %rc, 0
        br i1 %empty, label %pending, label %scan
      scan:
        %i = phi i32 [ 0, %wake ], [ %next, %advance ]
        %open = phi i32 [ %live, %wake ], [ %remaining, %advance ]
        %watch = getelementptr %adamas.watch, ptr %watches, i32 %i
        %fd = load i32, ptr %watch, align 4
        %skip = icmp slt i32 %fd, 0
        br i1 %skip, label %advance, label %event
      event:
        %task = getelementptr %adamas.task, ptr %tasks, i32 %i
        %result = getelementptr %adamas.task, ptr %task, i32 0, i32 3
        %bits.ptr = getelementptr %adamas.watch, ptr %watch, i32 0, i32 2
        %events = load i16, ptr %bits.ptr, align 2
        %nval = and i16 %events, 32
        %bad = icmp ne i16 %nval, 0
        br i1 %bad, label %bad.fd, label %test
      test:
        ; POLLIN | POLLERR | POLLHUP. Drain buffered bytes before EOF.
        %mask = and i16 %events, 25
        %ready = icmp ne i16 %mask, 0
        br i1 %ready, label %resume, label %advance
      resume:
        %status = call i32 @.adamas.dispatch(ptr %task, i32 #{ScalarPendingPlan::Action::Resume.value}, ptr null, ptr %result, i64 1, i1 false)
        switch i32 %status, label %refused [
          i32 #{ScalarPendingPlan::Status::Pending.value}, label %advance
          i32 #{ScalarPendingPlan::Status::Done.value}, label %finished
        ]
      refused:
        ret i32 %status
      bad.fd:
        ; POLLNVAL means this watch no longer owns an open file. A close
        ; could act on a new owner of the same number. Publish EBADF once.
        store i64 3, ptr %task, align 8
        store i32 9, ptr %result, align 4
        br label %finished
      finished:
        %terminal = phi i32 [ %status, %resume ], [ #{ScalarPendingPlan::Status::DescriptorLost.value}, %bad.fd ]
        %dest = getelementptr %adamas.task, ptr %task, i32 0, i32 2
        store i32 %terminal, ptr %dest, align 4
        store i32 -1, ptr %watch, align 4
        %less = sub i32 %open, 1
        br label %advance
      advance:
        %remaining = phi i32 [ %open, %scan ], [ %open, %test ], [ %open, %resume ], [ %less, %finished ]
        %next = add i32 %i, 1
        %end = icmp eq i32 %next, %count
        br i1 %end, label %batch, label %scan
      batch:
        %complete = icmp eq i32 %remaining, 0
        br i1 %complete, label %done, label %again
      again:
        br i1 %once, label %pending, label %round
      clock.failed:
        ret i32 #{ScalarPendingPlan::Status::ClockFailed.value}
      failed:
        ret i32 #{ScalarPendingPlan::Status::PollFailed.value}
      invalid:
        ret i32 #{ScalarPendingPlan::Status::Invalid.value}
      pending:
        ret i32 #{ScalarPendingPlan::Status::Pending.value}
      done:
        ret i32 #{ScalarPendingPlan::Status::Done.value}
      }
      LLVM
      @lines << ""
    end
  end
end
