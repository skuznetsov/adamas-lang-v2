module AdamasV2
  record SchedulerMemoryLayout,
    run_bytes : Int32,
    task_bytes : Int32,
    task_capacity : Int32,
    frame_capacity_words : Int32,
    pool_bytes : Int32 do
    WITNESS_SOURCE = <<-C
      #include "scheduled.c"

      const unsigned long long adamas_layout_run_bytes = (unsigned long long)sizeof(ad_run);
      const unsigned long long adamas_layout_task_bytes = (unsigned long long)sizeof(ad_task);
      const unsigned long long adamas_layout_task_capacity = (unsigned long long)AD_MAX_TASKS;
      const unsigned long long adamas_layout_frame_capacity_words = (unsigned long long)AD_LOCALS;
      const unsigned long long adamas_layout_pool_bytes = (unsigned long long)sizeof(((ad_run *)0)->pool);
      C

    def self.from_llvm!(llvm : String, source_llvm : String, span : SourceSpan) : self
      {"target triple", "target datalayout"}.each do |label|
        source_value = target_metadata!(source_llvm, label, span)
        probe_value = target_metadata!(llvm, label, span)
        unless probe_value == source_value
          raise NativeBackendAbort.new(NativeDiagnosticCode::TargetMismatch,
            "scheduler memory layout #{label} differs from generated module", span)
        end
      end

      layout = new(
        integer_constant!(llvm, "adamas_layout_run_bytes", span),
        integer_constant!(llvm, "adamas_layout_task_bytes", span),
        integer_constant!(llvm, "adamas_layout_task_capacity", span),
        integer_constant!(llvm, "adamas_layout_frame_capacity_words", span),
        integer_constant!(llvm, "adamas_layout_pool_bytes", span),
      )
      # The pool and the task array occupy disjoint fields of ad_run.
      # The frame belongs to each task. Widen before checking the products.
      if layout.task_bytes.to_i64 * layout.task_capacity + layout.pool_bytes > layout.run_bytes ||
         layout.frame_capacity_words.to_i64 * 4 > layout.task_bytes
        malformed!(span)
      end
      layout
    end

    private def self.integer_constant!(llvm : String, name : String, span : SourceSpan) : Int32
      definitions = llvm.lines.select(&.starts_with?("@#{name} ="))
      malformed!(span) unless definitions.size == 1

      match = Regex.new("^@#{name} = [^\\n]*\\bconstant i64 ([0-9]+)(?:,|$)").match(definitions.first)
      malformed!(span) unless match
      value = match.not_nil![1].to_i64?
      malformed!(span) unless value && value > 0 && value <= Int32::MAX
      value.not_nil!.to_i32
    end

    private def self.malformed!(span : SourceSpan) : NoReturn
      raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure,
        "scheduler memory layout probe returned malformed LLVM metadata", span)
    end

    private def self.target_metadata!(llvm : String, label : String, span : SourceSpan) : String
      definitions = llvm.lines.select(&.starts_with?("#{label} = \""))
      unless definitions.size == 1
        raise NativeBackendAbort.new(NativeDiagnosticCode::TargetMismatch,
          "scheduler memory layout has missing or ambiguous #{label}", span)
      end

      match = case label
              when "target triple"
                /^target triple = "([^"]+)"$/.match(definitions.first)
              when "target datalayout"
                /^target datalayout = "([^"]+)"$/.match(definitions.first)
              else
                nil
              end
      unless match
        raise NativeBackendAbort.new(NativeDiagnosticCode::TargetMismatch,
          "scheduler memory layout has malformed #{label}", span)
      end
      match.not_nil![1]
    end
  end

  private class SchedulerProgram
    @memory_layout : SchedulerMemoryLayout?

    def memory_layout : SchedulerMemoryLayout?
      @memory_layout
    end

    def memory_layout=(layout : SchedulerMemoryLayout?) : Nil
      @memory_layout = layout
    end
  end
end
