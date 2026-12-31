require "./explain_heap_advice"

module AdamasV2
  # Advice describes a checked decision. Only a second compilation can
  # measure a change to the static layout, and only for the whole variant.
  private class ExplainSuggest
    @native_rows = {} of SchedulerLocation => Array(Int32)

    def initialize(@current : ExplainOutput, @native : ExplainOutput? = nil, @unavailable : String? = nil)
      @heap = ExplainHeapAdvice.new(@current)
      if other = @native
        if @current.variant != "replay" || other.variant != "native"
          @unavailable = "VariantMismatch"
        elsif !@current.report.no_alloc? || !other.report.no_alloc?
          @unavailable = "NoAllocNotProved"
        else
          other.report.awaits.each_with_index do |site, index|
            (@native_rows[site.location] ||= [] of Int32) << index
          end
        end
        @native = nil if @unavailable
      end
    end

    def check_heap(options : CompileCommandOptions, compile : Proc(CompileCommandOptions, ProductCompileResult)) : Nil
      @heap.analyze(options, compile)
    end

    private def recommendation(code : Symbol) : String
      case code
      when :Replay
        "Keep replay for trace checks. Compare the native build when the full trace is optional."
      when :ExistingHandle
        "Keep the handle for concurrency, cancellation or separate observation. Consider a direct await only if launch order and overlap are unchanged."
      when :ParallelEntry
        "Check which launches can overlap the entry. Keep independent work concurrent and only isolate a private chain inside a worker if ordering is preserved."
      when :IndirectOperand
        "Use await worker(args) for a single immediate call if only grouping intervenes. Preserve operand evaluation order."
      when :NoAllocRequired
        "Audit the entry and all reachable workers for allocation, then compile with no alloc and verify the proof."
      when :WorkerBody
        "Try a single equivalent expression only for pure work. Preserve side effects, suspension and failure order."
      when :FrameLimit
        "Reduce live temporaries or payload width where lossless. Recheck the largest frame and keep the full failure domain."
      when :CaseLimit, :DispatcherGrowth
        "Check for repeated expansion of shared workers. Keep a materialized worker if expansion duplicates too much code."
      when :MaterializedWorker
        "Keep the worker entry for independent calls. Check which other sites still need to launch it."
      when :SynchronousHelpers
        "Inspect synchronous helpers across the project. Recheck a self-contained async chain only if separating it preserves effects."
      when :ShadowedAwait
        "Check bindings before renaming a declaration that shadows contextual await."
      when :DescriptorIO, :Timer, :EventListener
        "Keep scheduler arbitration for readiness and cancellation. Evaluate isolated pure work separately if its ordering is independent."
      when :TypedOperation
        "Inspect the indicated operation. Keep observable calls and suspension points. Only isolate pure expressions when order is unchanged."
      when :TypedArguments, :TypedResult
        "Check the worker signature. Keep typed errors and ownership intact if the supported scalar inputs or result shapes are insufficient."
      when :ExpansionDepth, :LaunchLimit, :ScopeLimit, :RecursiveChain
        "Check expansion depth and repeated launches. Keep explicit task boundaries when flattening would change scope or cancellation."
      else
        "Check for independent launches, suspension or shared workers. Keep the task unless a serial invocation or private chain can be proved."
      end
    end

    private def advice(blocker : SchedulerAwaitBlocker)
      {code: blocker.code.to_s, reason: blocker.reason, recommendation: recommendation(blocker.code),
       blocker_location: blocker.location.try { |pos| @current.location(pos) }}
    end

    private def blockers(site : SchedulerAwaitExplanation)
      site.blockers || [SchedulerAwaitBlocker.new(:UnprovedChain, site.reason)]
    end

    # ad_spawn copies AD_LOCALS 32-bit words on success. A retained await
    # of an existing handle does not itself perform this copy. Static
    # instances do not tell us how many times a launch will execute.
    private def copy_bytes
      @current.report.memory.frame_capacity_words * 4
    end

    private def suggestions
      @current.report.awaits.each_with_index.compact_map do |site, row|
        next unless site.decision == "retained"
        reasons = blockers(site).map { |blocker| advice(blocker) }
        matches = @native_rows[site.location]?.try &.map do |index|
          other = @native.not_nil!.report.awaits[index]
          remaining = other.decision == "retained" ? blockers(other).map { |item| advice(item) } : nil
          {row: index, decision: other.decision, blockers: remaining}
        end
        reasons.first.merge({
          row: row, additional_blockers: reasons.skip(1), native_rows: matches,
          avoidable_copy_bytes_per_launch: site.declaration ? copy_bytes : nil,
        })
      end.to_a
    end

    private def task_array_bytes(output : ExplainOutput) : Int32
      layout = output.report.memory
      layout.task_capacity * layout.task_bytes
    end

    private def comparison
      if code = @unavailable
        {status: "unavailable", code: code}
      elsif native = @native
        {status: "measured", scope: "whole_variant", native: native.payload,
         task_array_bytes_saved: task_array_bytes(@current) - task_array_bytes(native),
         run_bytes_saved: @current.report.memory.run_bytes - native.report.memory.run_bytes,
         frame_words_saved: @current.report.frame_words - native.report.frame_words}
      end
    end

    def write(io : IO, human : Bool) : Nil
      rows = suggestions
      unless human
        memory = {fixed_task_array_savings_bytes: 0, frame_copy_bytes_per_launch: copy_bytes,
                  assumption: "unchanged task layout and capacity", run_bytes_saved: nil}
        {schema_version: 1, status: "suggested", report: @current.payload,
         suggestions: rows, memory: memory, comparison: comparison, heap_advice: @heap.payload}.to_json(io)
        io << '\n'
        return
      end
      report = @current.report
      io.puts "#{@current.source_label}  #{@current.target}  #{@current.mode}  #{@current.variant}  no alloc #{report.no_alloc? ? "proved" : "not requested"}"
      io.puts "No retained awaits." if rows.empty?
      rows.each do |row|
        site = report.awaits[row[:row]]
        io << "\n#{@current.location(site.location)}  await #{site.callee || site.handle || "(expression)"}"
        io << "  (#{site.instances} static copies)" if site.instances > 1
        io.puts
        site.declaration.try { |pos| io.puts "  declared at #{@current.location(pos)}" }
        write_advice(io, row)
        shown = Set{row[:code]}
        row[:additional_blockers].each do |item|
          write_advice(io, item) if shown.add?(item[:code])
        end
        io.puts "  Preserve the separate #{site.error_type} observation turn." if site.separate_observation?
        row[:native_rows].try &.each do |match|
          io.puts "  Native  #{match[:decision]}"
          match[:blockers].try &.each do |item|
            write_advice(io, item) if shown.add?(item[:code])
          end
        end
      end
      @current.write_buffer_operations(io)
      @heap.write(io)
      io.puts "\nad_run  #{report.memory.run_bytes} bytes. Savings for uncompiled edits are unknown."
      io.puts "  Fixed task array  0 bytes saved at unchanged capacity and layout."
      if rows.any? { |row| row[:avoidable_copy_bytes_per_launch] }
        io.puts "  Each successful direct launch removed avoids a #{copy_bytes}-byte frame copy. This is copy traffic per launch, independent of static counts."
      end
      if code = @unavailable
        io.puts "  Native comparison unavailable (#{code})."
      elsif native = @native
        bytes = report.memory.run_bytes - native.report.memory.run_bytes
        words = report.frame_words - native.report.frame_words
        io.puts "  Replay to native, whole build including replay bookkeeping"
        slots = task_array_bytes(native)
        io.puts "  Task array  #{slots} bytes (#{change(task_array_bytes(@current) - slots, "byte")})"
        io.puts "  ad_run  #{native.report.memory.run_bytes} bytes (#{change(bytes, "byte")}), largest frame  #{native.report.frame_words} words (#{change(words, "word")})"
      end
    end

    private def change(saved : Int32, unit : String) : String
      return "unchanged" if saved == 0
      "#{saved.abs} #{unit}#{saved.abs == 1 ? "" : "s"} #{saved > 0 ? "saved" : "more"}"
    end

    private def write_advice(io, item)
      io << "  " << item[:code] << "  " << item[:reason]
      item[:blocker_location].try { |pos| io << " at " << pos }
      io.puts
      io.puts "  #{item[:recommendation]}"
    end
  end
end
