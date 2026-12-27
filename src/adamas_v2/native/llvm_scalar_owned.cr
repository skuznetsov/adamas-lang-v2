module AdamasV2
  private class ScalarLLVMEmitter
    @owned : ScalarOwnedPlan? = nil
    @owned_loop_exit : String?
    @owned_args : Array(String)?

    # All cursor slots are private to one invocation. A terminal pull and
    # the close result occupy separate slots so either operation can replay.
    private def emit_owned_allocations : Nil
      plan = @tree.owned_cursor.not_nil!
      read = resolve_call_entry(@tree.resolve(plan.read))
      close = resolve_call_entry(@tree.resolve(plan.close))
      read_error = read.body.failure_type.not_nil!
      close_error = close.body.failure_type.not_nil!
      {
        {"read.out", read.result_type}, {"read.err", read_error},
        {"close.out", close.result_type}, {"close.err", close_error},
      }.each do |name, type|
        @lines << "  %owned.#{name} = alloca #{llvm_type(type)}, align #{llvm_alignment(type)}"
      end
      @lines << "  %owned.closed = alloca i1, align 1"
      @lines << "  %owned.close.status = alloca i2, align 1"
      @lines << "  %owned.pull.status = alloca i2, align 1"
      @lines << "  store i1 false, ptr %owned.closed, align 1"
    end

    private def register_owned(node : ScalarNode) : Nil
      plan = @tree.owned_cursor.not_nil!
      unless !@owned && node.children == [plan.read, plan.close]
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "invalid owned cursor registration")
      end
      if @pending_owner
        # The validated loop resumes before the first pull. Reload the
        # handle on both paths without replaying the transfer or setup.
        @lines << "  br label %pending.continue"
        emit_label("pending.continue")
        @lines << "  store i64 1, ptr %pending.state, align 8"
      end
      # Both adapters have the same checked slots and parameter types.
      @owned_args = @tree.resolve(plan.read).children.map do |ref|
        value = emit_value(ref).not_nil!
        "#{llvm_type(@tree.value_type(ref))} #{value}"
      end
      @owned = plan
    end

    private def owned_label_id : Int32
      id = @next_label
      @next_label += 1
      id
    end

    private def owned_load(type : ScalarValueType, pointer : String) : String
      value = temp
      @lines << "  #{value} = load #{llvm_type(type)}, ptr #{pointer}, align #{llvm_alignment(type)}"
      value
    end

    # Call the raw closer at most once. Overflow is forwarded to the normal
    # overflow path and is never recorded as a completed close.
    private def emit_owned_close_once(known_open : Bool = false) : String
      plan = @owned.not_nil!
      target = resolve_call_entry(@tree.resolve(plan.close))
      args = @owned_args.not_nil!.dup
      args << "ptr %owned.close.out" << "ptr %owned.close.err"
      id = owned_label_id
      unless known_open
        closed = temp
        @lines << "  #{closed} = load i1, ptr %owned.closed, align 1"
        @lines << "  br i1 #{closed}, label %owned.close.cached.#{id}, label %owned.close.call.#{id}"
        emit_label("owned.close.call.#{id}")
      end
      status = temp
      @lines << "  #{status} = call i2 @#{transport_symbol(target)}(#{args.join(", ")})"
      @lines << "  switch i2 #{status}, label %owned.close.invalid.#{id} ["
      @lines << "    i2 0, label %owned.close.record.#{id}"
      @lines << "    i2 1, label %owned.close.record.#{id}"
      @lines << "    i2 2, label %owned.close.overflow.#{id}"
      @lines << "  ]"
      emit_label("owned.close.record.#{id}")
      @lines << "  store i2 #{status}, ptr %owned.close.status, align 1"
      @lines << "  store i1 true, ptr %owned.closed, align 1"
      @lines << "  br label %owned.close.cached.#{id}"
      emit_label("owned.close.overflow.#{id}")
      emit_overflow_exit
      emit_label("owned.close.invalid.#{id}")
      @lines << "  unreachable"
      emit_label("owned.close.cached.#{id}")
      result = temp
      @lines << "  #{result} = load i2, ptr %owned.close.status, align 1"
      result
    end

    # A primary failure may already be C or Combined. Only the declared E
    # tags acquire a cleanup field, preserving an existing combination.
    private def emit_owned_merge(primary_pointer : String, cleanup_pointer : String) : Nil
      plan = @owned.not_nil!
      type = ScalarValueType::EnumValue
      primary = owned_load(type, primary_pointer)
      tag = emit_enum_tag(primary)
      id = owned_label_id
      @lines << "  switch i32 #{tag}, label %owned.merge.done.#{id} ["
      plan.primary_tags.each { |value| @lines << "    i32 #{value}, label %owned.merge.build.#{id}" }
      @lines << "  ]"
      emit_label("owned.merge.build.#{id}")
      cleanup = owned_load(type, cleanup_pointer)
      combined = enum_tag_constant(plan.combined_tag.to_s)
      plan.primary_width.times do |index|
        combined = emit_enum_insert(combined, emit_enum_word(primary, index), 1 + index)
      end
      plan.cleanup_width.times do |index|
        combined = emit_enum_insert(combined, emit_enum_word(cleanup, index), 1 + plan.primary_width + index)
      end
      emit_store(type, combined, primary_pointer)
      @lines << "  br label %owned.merge.done.#{id}"
      emit_label("owned.merge.done.#{id}")
    end

    # Finalize a terminal pull after the close attempt. The read slots hold
    # the original failure until a possible combined value is constructed.
    private def emit_owned_finish_pull(close_status : String, failed : String? = nil) : Nil
      plan = @owned.not_nil!
      type = ScalarValueType::EnumValue
      id = owned_label_id
      close_ok = temp
      @lines << "  #{close_ok} = icmp eq i2 #{close_status}, 0"
      @lines << "  br i1 #{close_ok}, label %owned.finish.ok.#{id}, label %owned.finish.failed.#{id}"
      emit_label("owned.finish.ok.#{id}")
      if failed
        @lines << "  br i1 #{failed}, label %owned.finish.primary.#{id}, label %owned.finish.end.#{id}"
        emit_label("owned.finish.primary.#{id}")
        @lines << "  store i2 1, ptr %owned.pull.status, align 1"
        @lines << "  br label %owned.finish.done.#{id}"
        emit_label("owned.finish.end.#{id}")
      end
      emit_store(type, enum_tag_constant(plan.end_tag.to_s), "%owned.read.out")
      @lines << "  store i2 0, ptr %owned.pull.status, align 1"
      @lines << "  br label %owned.finish.done.#{id}"
      emit_label("owned.finish.failed.#{id}")
      if failed
        @lines << "  br i1 #{failed}, label %owned.finish.merge.#{id}, label %owned.finish.cleanup.#{id}"
        emit_label("owned.finish.merge.#{id}")
        emit_owned_merge("%owned.read.err", "%owned.close.err")
        @lines << "  br label %owned.finish.record.#{id}"
        emit_label("owned.finish.cleanup.#{id}")
      end
      error = owned_load(type, "%owned.close.err")
      emit_store(type, error, "%owned.read.err")
      @lines << "  br label %owned.finish.record.#{id}"
      emit_label("owned.finish.record.#{id}")
      @lines << "  store i2 1, ptr %owned.pull.status, align 1"
      @lines << "  br label %owned.finish.done.#{id}"
      emit_label("owned.finish.done.#{id}")
    end

    private def emit_owned_pull : String
      plan = @owned.not_nil!
      target = resolve_call_entry(@tree.resolve(plan.read))
      args = @owned_args.not_nil!.dup
      args << "ptr %owned.read.out" << "ptr %owned.read.err"
      args << "ptr %pending.buffer" << "ptr %pending.position" << "ptr %pending.budget" if @pending_owner
      id = owned_label_id
      closed = temp
      @lines << "  #{closed} = load i1, ptr %owned.closed, align 1"
      @lines << "  br i1 #{closed}, label %owned.pull.cached.#{id}, label %owned.pull.call.#{id}"
      emit_label("owned.pull.call.#{id}")
      status = temp
      @lines << "  #{status} = call i2 @#{transport_symbol(target)}(#{args.join(", ")})"
      @lines << "  switch i2 #{status}, label %owned.pull.invalid.#{id} ["
      @lines << "    i2 0, label %owned.pull.success.#{id}"
      @lines << "    i2 1, label %owned.pull.failed.#{id}"
      @lines << "    i2 2, label %owned.pull.overflow.#{id}"
      @lines << "    i2 3, label %owned.pull.pending.#{id}" if @pending_owner
      @lines << "  ]"
      if @pending_owner
        emit_label("owned.pull.pending.#{id}")
        @lines << "  store i64 2, ptr %pending.state, align 8"
        @lines << "  ret i2 3"
      end
      emit_label("owned.pull.success.#{id}")
      step = owned_load(ScalarValueType::EnumValue, "%owned.read.out")
      tag = emit_enum_tag(step)
      is_end = temp
      @lines << "  #{is_end} = icmp eq i32 #{tag}, #{plan.end_tag}"
      @lines << "  br i1 #{is_end}, label %owned.pull.end.#{id}, label %owned.pull.item.#{id}"
      emit_label("owned.pull.item.#{id}")
      @lines << "  store i2 0, ptr %owned.pull.status, align 1"
      @lines << "  br label %owned.pull.cached.#{id}"
      emit_label("owned.pull.end.#{id}")
      @lines << "  br label %owned.pull.terminal.#{id}"
      emit_label("owned.pull.failed.#{id}")
      @lines << "  br label %owned.pull.terminal.#{id}"
      emit_label("owned.pull.terminal.#{id}")
      failed = temp
      @lines << "  #{failed} = icmp eq i2 #{status}, 1"
      close_status = emit_owned_close_once(known_open: true)
      emit_owned_finish_pull(close_status, failed)
      @lines << "  br label %owned.pull.cached.#{id}"
      emit_label("owned.pull.overflow.#{id}")
      emit_overflow_exit
      emit_label("owned.pull.invalid.#{id}")
      @lines << "  unreachable"
      emit_label("owned.pull.cached.#{id}")
      result = temp
      @lines << "  #{result} = load i2, ptr %owned.pull.status, align 1"
      result
    end

    private def emit_owned_explicit_close : String
      id = owned_label_id
      closed = temp
      @lines << "  #{closed} = load i1, ptr %owned.closed, align 1"
      status = emit_owned_close_once
      @lines << "  br i1 #{closed}, label %owned.explicit.done.#{id}, label %owned.explicit.finish.#{id}"
      emit_label("owned.explicit.finish.#{id}")
      emit_owned_finish_pull(status)
      @lines << "  br label %owned.explicit.done.#{id}"
      emit_label("owned.explicit.done.#{id}")
      status
    end

    # A bare break in the pull loop observes the same terminal state as
    # explicit close. A close fault prevents the success continuation.
    private def emit_owned_break : Nil
      destination = @owned_loop_exit || raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "missing owned loop")
      status = emit_owned_explicit_close
      success = temp
      id = owned_label_id
      @lines << "  #{success} = icmp eq i2 #{status}, 0"
      @lines << "  br i1 #{success}, label %#{destination}, label %owned.break.failed.#{id}"
      emit_label("owned.break.failed.#{id}")
      type = ScalarValueType::EnumValue
      emit_store(type, owned_load(type, "%owned.close.err"), "%error")
      emit_typed_failure_exit
    end

    private def emit_owned_status(node : ScalarNode) : String?
      plan = @owned
      return nil unless plan
      read = @tree.resolve(plan.read)
      close = @tree.resolve(plan.close)
      if node.function_ref == read.function_ref
        status = emit_owned_pull
        target = resolve_call_entry(read)
        out_pointer = "%owned.read.out"
        error_pointer = "%owned.read.err"
      elsif node.function_ref == close.function_ref
        status = emit_owned_explicit_close
        target = resolve_call_entry(close)
        out_pointer = "%owned.close.out"
        error_pointer = "%owned.close.err"
      else
        return nil
      end
      error_type = target.body.failure_type.not_nil!
      id = owned_label_id
      @lines << "  switch i2 #{status}, label %owned.deliver.done.#{id} ["
      @lines << "    i2 0, label %owned.deliver.ok.#{id}"
      @lines << "    i2 1, label %owned.deliver.failed.#{id}"
      @lines << "  ]"
      emit_label("owned.deliver.ok.#{id}")
      value = owned_load(target.result_type, out_pointer)
      emit_store(target.result_type, value, "%callout#{node.ref.index}")
      @lines << "  br label %owned.deliver.done.#{id}"
      emit_label("owned.deliver.failed.#{id}")
      error = owned_load(error_type, error_pointer)
      emit_store(error_type, error, "%callerr#{node.ref.index}")
      @lines << "  br label %owned.deliver.done.#{id}"
      emit_label("owned.deliver.done.#{id}")
      status
    end

    # A successful close reuses the normal scope exit. A close failure
    # either replaces a staged success or augments the existing work error.
    private def emit_owned_release : Nil
      status = emit_owned_close_once
      success = temp
      @lines << "  #{success} = icmp eq i2 #{status}, 0"
      @lines << "  br i1 #{success}, label %owned.released, label %owned.release.failed"
      emit_label("owned.release.failed")
      if @scope_success && @scope_failure
        @lines << "  br i1 %scope.error, label %owned.merge, label %owned.report"
        emit_label("owned.merge")
      end
      if @scope_failure
        emit_owned_merge("%error", "%owned.close.err")
        @lines << "  ret i2 1"
      end
      if @scope_success
        emit_label("owned.report") if @scope_failure
        type = ScalarValueType::EnumValue
        emit_store(type, owned_load(type, "%owned.close.err"), "%error")
        @lines << "  ret i2 1"
      end
      emit_label("owned.released")
    end
  end
end
