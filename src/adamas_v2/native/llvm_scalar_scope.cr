module AdamasV2
  private class ScalarLLVMEmitter
    @cleanup : Tuple(ScalarNode, ScalarEmissionEntry, Array(String))?
    @scope_success = false
    @scope_failure = false

    private def reset_scope : Nil
      @cleanup = nil
      @owned = nil
      @owned_args = nil
      @owned_loop_exit = nil
      @scope_success = false
      @scope_failure = false
    end

    # The single direct registration dominates every subsequently emitted
    # exit. Its SSA operands retain the values before later local writes.
    private def register_cleanup(call : ScalarNode) : Nil
      target = resolve_call_entry(call)
      unless @project_program && !@cleanup && call.kind.function_call? && !target.body.failure_type
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "invalid deferred call")
      end
      captures = call.children.map do |ref|
        value = emit_value(ref).not_nil!
        "#{llvm_type(@tree.value_type(ref))} #{value}"
      end
      @cleanup = {call, target, captures}
    end

    private def emit_success_exit(type : ScalarValueType, value : String) : Nil
      if @cleanup || @owned
        @scope_success = true
        emit_store(type, value, "%scope.value")
        @lines << "  br label %scope.ok"
      else
        publish_success(type, value)
      end
    end

    private def publish_success(type : ScalarValueType, value : String) : Nil
      @tree.contracts.try { |checks| emit_contract_checks(checks.postconditions, value) }
      if @direct_export
        @lines << "  ret #{llvm_type(type)} #{value}"
      else
        emit_store(type, value, "%result")
        @lines << (@status_map ? "  ret i32 0" : (@tree.failure_type ? "  ret i2 0" : "  ret i1 false"))
      end
    end

    private def emit_typed_failure_exit : Nil
      if @cleanup || @owned
        @scope_failure = true
        @lines << "  br label %scope.failed"
      else
        @lines << "  ret i2 1"
      end
    end

    # Overflow and traps deliberately do not branch here. Preserve the
    # original error slot, or the staged success until after release.
    private def emit_scope_completion(type : ScalarValueType) : Nil
      return unless @scope_success || @scope_failure
      if @scope_success && @scope_failure
        emit_label("scope.ok")
        @lines << "  br label %scope.release"
        emit_label("scope.failed")
        @lines << "  br label %scope.release"
        emit_label("scope.release")
        @lines << "  %scope.error = phi i1 [ false, %scope.ok ], [ true, %scope.failed ]"
      else
        emit_label(@scope_success ? "scope.ok" : "scope.failed")
      end
      if cleanup = @cleanup
        emit_invocation(*cleanup)
      else
        emit_owned_release
      end
      if @scope_success && @scope_failure
        @lines << "  br i1 %scope.error, label %scope.propagate, label %scope.publish"
        emit_label("scope.propagate")
      end
      @lines << "  ret i2 1" if @scope_failure
      if @scope_success
        emit_label("scope.publish") if @scope_failure
        value = temp
        @lines << "  #{value} = load #{llvm_type(type)}, ptr %scope.value, align #{llvm_alignment(type)}"
        publish_success(type, value)
      end
    end
  end
end
