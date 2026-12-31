require "file/tempfile"

module AdamasV2
  # Only the allocating standalone route has a live payload. Recompile one
  # edit at a time from its captured bytes through normal product admission.
  private class ExplainHeapAdvice
    MAX_TRIALS = 6
    ASSUMPTION = "Assume the same inputs, I/O readiness, timer events and allocation outcomes. An earlier free can turn an allocation failure into success."
    private alias Row = NamedTuple(code: String, location: String, later_release: String?,
      before_bytes: Int64, after_bytes: Int64, estimated_savings_bytes: Int64,
      run_bytes: Int32, before_total_bytes: Int64, after_total_bytes: Int64,
      recommendation: String, semantics: String, reason: String)

    @checked = [] of Row
    @review = [] of Row
    @status = "analyzed"
    @blocked = [] of String
    @trials = 0

    def initialize(@current : ExplainOutput)
    end

    private def replace(text : String, site : SchedulerLocation, replacement : String) : String
      text.byte_slice(0, site.start_byte) + replacement + text.byte_slice(site.end_byte, text.bytesize - site.end_byte)
    end

    private def edited(text : String, edit : SchedulerHeapEdit) : String
      if body = edit.loop_body
        sequence = text.byte_slice(body.start_byte, body.end_byte - body.start_byte)
        return replace(text, body, "scope do\n#{sequence}\nend")
      end
      swap = edit.code == :ReleaseAtYield
      if later = edit.later_release
        text = replace(text, later, swap ? "yield_now()" : "")
      end
      pos = edit.location
      release = "#{edit.owner}.release"
      return replace(text, pos, release) if swap
      text.byte_slice(0, pos.start_byte) + release + "\n" + text.byte_slice(pos.start_byte, text.bytesize - pos.start_byte)
    end

    private def compile_trial(text : String, options : CompileCommandOptions,
                              compile : Proc(CompileCommandOptions, ProductCompileResult)) : SchedulerExplanation?
      trial = File.tempfile("adamas-heap", ".adm")
      begin
        trial.print(text)
        trial.close
        path = File.realpath(trial.path)
        args = CompileCommandOptions.new(File.dirname(path), File.basename(path), "",
          options.toolchain_manifest, options.target, options.mode, options.pinned_profile,
          experimental_adamas: true, explain: true)
        result = compile.call(args)
        return unless result.compiled?
        sources = result.snapshot.sources
        return unless sources.unit_count == 1 && sources.units[sources.root].revision.bytes == text.to_slice
        result.native_result.try(&.explanation)
      ensure
        trial.close
        trial.delete
      end
    end

    def analyze(options : CompileCommandOptions, compile : Proc(CompileCommandOptions, ProductCompileResult)) : Nil
      heap = @current.report.heap
      return unless heap && (before = heap.peak_bytes) && before > 0
      sources = @current.snapshot.sources
      evidence = heap.evidence
      unless sources.unit_count == 1 && @current.variant == "native" && !@current.report.no_alloc? && evidence
        @status = "unavailable"
        return
      end
      run = @current.report.memory.run_bytes
      text = String.new(sources.units[sources.root].revision.bytes)
      edits = evidence.edits.sort_by { |edit| {edit.code == :ReleaseAtYield ? 0 : 1, edit.location.start_byte} }
      edits.each do |edit|
        if edit.loop_body && evidence.drain_hazard?
          @blocked << "#{@current.location(edit.location)}  Keep the outer scope. A drain can change progress, cancellation or failure observation."
          next
        end
        if @trials >= MAX_TRIALS
          @status = "partial"
          break
        end
        @trials += 1
        candidate = compile_trial(edited(text, edit), options, compile)
        unless candidate && candidate.entry == @current.report.entry && !candidate.no_alloc? && !candidate.replay &&
               candidate.memory == @current.report.memory && (trial_heap = candidate.heap) &&
               trial_heap.transfers == heap.transfers && (after = trial_heap.peak_bytes)
          @blocked << "#{@current.location(edit.location)}  The trial could not establish a comparable heap bound."
          next
        end
        # Comparable layouts make heap and total deltas agree. Reject
        # any tradeoff against the user's run or total budget.
        next unless after < before && candidate.memory.run_bytes.to_i64 + after < run.to_i64 + before
        checked = edit.code == :ReleaseAtYield && (other = trial_heap.evidence) && evidence.release_only?(edit, other)
        later = edit.later_release.try { |pos| @current.location(pos) }
        case edit.code
        when :DrainLoop
          recommendation = "Review a scope around the loop body to drain each iteration."
          reason = "Draining serializes iterations and can change FIFO, slot limits, cancellation and when failures are observed."
        when :ReleaseAtYield
          recommendation = "Replace yield_now() with #{edit.owner}.release."
          recommendation += " Replace the release at #{later} with yield_now()." if later
          if checked
            reason = "The owner is no longer used or borrowed. All dispatcher turns match except the specified release and yield actions."
          else
            recommendation = "Review this change. " + recommendation
            reason = "The dispatcher changes. Check FIFO, cancellation and error observation."
          end
        else
          recommendation = later ? "Review moving #{edit.owner}.release from #{later} before this statement." : "Review inserting #{edit.owner}.release before this statement."
          reason = "The owner is no longer used or borrowed. The release changes scheduler turns. Check FIFO, cancellation and error observation."
        end
        row = {code: edit.code.to_s, location: @current.location(edit.location), later_release: later,
               before_bytes: before, after_bytes: after, estimated_savings_bytes: before - after,
               run_bytes: run, before_total_bytes: run.to_i64 + before, after_total_bytes: run.to_i64 + after,
               recommendation: recommendation, semantics: checked ? "checked" : "review_required", reason: reason}
        (checked ? @checked : @review) << row
      end
    end

    def payload
      heap = @current.report.heap
      status = heap.nil? ? "unavailable" : (heap.peak_bytes.nil? ? "unknown" : @status)
      {status: status, scope: "requested_bytebuffer_payload_bytes", before_bytes: @current.heap_peak_bytes,
       assumptions: ASSUMPTION, trials: @trials, trial_limit: MAX_TRIALS,
       suggestions: @checked, review_required: @review, blocked: @blocked}
    end

    def write(io : IO) : Nil
      heap = @current.report.heap
      return if heap.try(&.peak_bytes) == 0
      io.puts "\nLive ByteBuffer peak bound"
      unless heap && (peak = heap.peak_bytes)
        io.puts "  No estimate. #{heap.try(&.reason) || "Heap evidence unavailable."}"
        return
      end
      io.puts "  #{peak} bytes. Trials start from the original source. Do not add the estimated reductions."
      unless @checked.empty? && @review.empty?
        io.puts "  #{ASSUMPTION}"
      end
      {@checked, @review}.each do |rows|
        rows.each do |row|
          label = row[:semantics] == "checked" ? "Checked" : "Review required"
          io.puts "  #{label}  #{row[:location]}  #{row[:before_bytes]} -> #{row[:after_bytes]} bytes (bound reduced by #{row[:estimated_savings_bytes]} bytes)"
          io.puts "    Total bound  #{row[:before_total_bytes]} -> #{row[:after_total_bytes]} bytes including unchanged ad_run (#{row[:run_bytes]} bytes)"
          io.puts "    #{row[:recommendation]}"
          io.puts "    #{row[:reason]}"
        end
      end
      @blocked.each { |message| io.puts "  #{message}" }
      io.puts "  No checked reduction found." if @checked.empty?
      io.puts "  Trial limit reached. Some edits were not tested." if @status == "partial"
    end
  end
end
