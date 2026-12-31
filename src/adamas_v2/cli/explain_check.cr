module AdamasV2
  private record ExplainPolicy, limits : Hash(Symbol, Int64), require_no_alloc : Bool do
    LIMITS = {
      "--max-run-bytes"     => :run_bytes,
      "--max-heap-bytes"    => :heap_peak_bytes,
      "--max-total-bytes"   => :total_peak_bytes,
      "--max-task-bytes"    => :task_bytes,
      "--max-pool-bytes"    => :pool_bytes,
      "--max-frame-words"   => :frame_words,
      "--min-elided-awaits" => :elided_awaits,
    }
  end

  # Evaluate only complete, successful explanations. Never reconstruct proof
  # state, source identity or copy counts from rendered diagnostics.
  private class ExplainCheck
    private record Violation, code : String, message : String, field : Symbol? = nil,
      actual : Int64? = nil, limit : Int64? = nil, site : Int32? = nil do
      include JSON::Serializable
    end

    @violations = [] of Violation

    def initialize(@policy : ExplainPolicy, @candidate : ExplainOutput, @diff : ExplainDiff? = nil)
    end

    def run(io : IO, human : Bool) : Int32
      report = @candidate.report
      memory = report.memory
      elided = report.awaits.group_by(&.location).count do |_, rows|
        rows.all? { |row| row.decision.in?("serial", "private") }
      end
      check_limits(report, elided)
      diff = @diff
      unless report.no_alloc?
        if diff.try(&.before.report.no_alloc?)
          @violations << Violation.new("NoAllocLost", "baseline proved no alloc, candidate did not request it")
        elsif @policy.require_no_alloc
          @violations << Violation.new("NoAllocRequired", "candidate did not request a no alloc proof")
        end
      end
      protect_awaits(diff) if diff

      passed = @violations.empty?
      if human
        io.puts "#{passed ? "PASS" : "FAIL"}  #{@candidate.source_label}  #{@candidate.target}  #{@candidate.mode}  #{@candidate.variant}"
        io.puts "  Baseline  #{diff.before.baseline_sha256 ? "(saved)  " : ""}#{diff.before.source_label}  #{diff.before.variant}" if diff
        io.puts "  no alloc  #{@candidate.proof[:status]}  |  #{elided} fully elided await sites"
        io.puts "  Static scheduler layout  #{memory.run_bytes} run bytes, #{memory.task_bytes} bytes per task, #{memory.pool_bytes} pool bytes, #{report.frame_words} peak frame words"
        io.puts
        @candidate.write_dynamic_memory_text(io)
        @candidate.write_buffer_operations(io)
        @violations.each { |v| io.puts "  #{v.code}  #{v.message}" }
      else
        {
          schema_version: 1, status: passed ? "passed" : "failed",
          policy: {protect_baseline: !diff.nil?, require_no_alloc: @policy.require_no_alloc, limits: @policy.limits},
          elided_awaits: elided, violations: @violations,
          report: diff ? diff.payload : @candidate.payload,
        }.to_json(io)
        io << '\n'
      end
      passed ? 0 : 3
    end

    private def check_limits(report : SchedulerExplanation, elided : Int32) : Nil
      memory = report.memory
      measures = {
        :run_bytes => memory.run_bytes, :task_bytes => memory.task_bytes,
        :pool_bytes => memory.pool_bytes, :frame_words => report.frame_words,
        :elided_awaits => elided,
      }
      measures.each do |field, actual|
        next unless limit = @policy.limits[field]?
        if field == :elided_awaits
          next if actual.to_i64 >= limit
          @violations << Violation.new("TooFewElidedAwaits", "#{actual} fully elided await sites, minimum #{limit}", field, actual.to_i64, limit)
        elsif actual.to_i64 > limit
          @violations << Violation.new("MemoryLimitExceeded", "#{field} is #{actual}, maximum #{limit}", field, actual.to_i64, limit)
        end
      end
      if limit = @policy.limits[:heap_peak_bytes]?
        check_heap_limit(:heap_peak_bytes, @candidate.heap_peak_bytes, limit)
      end
      if limit = @policy.limits[:total_peak_bytes]?
        check_heap_limit(:total_peak_bytes, @candidate.total_peak_bytes, limit)
      end
    end

    private def check_heap_limit(field : Symbol, actual : Int64?, limit : Int64) : Nil
      unless actual
        @violations << Violation.new("HeapPeakUnknown", "#{field} is unknown, maximum #{limit}", field, nil, limit)
        return
      end
      return if actual <= limit
      @violations << Violation.new("MemoryLimitExceeded", "#{field} is #{actual}, maximum #{limit}", field, actual, limit)
    end

    # A location may have split decisions. Compare all copies, including
    # retained ones, without letting an unrelated new elision pay for a loss.
    private def copies(rows)
      serial = rows.sum { |row| row.decision == "serial" ? row.instances : 0 }
      private_count = rows.sum { |row| row.decision == "private" ? row.instances : 0 }
      retained = rows.sum { |row| row.decision == "retained" ? row.instances : 0 }
      {serial: serial, elided: serial + private_count, retained: retained}
    end

    private def bindings(output, rows)
      rows.map { |row| {row.callee, row.declaration.try { |d| output.unit_name(d.path) }} }.to_set
    end

    private def decisions(rows) : String
      rows.join(", ") { |row| row.instances == 1 ? row.decision : "#{row.decision} x #{row.instances}" }
    end

    private def protect_awaits(diff : ExplainDiff) : Nil
      diff.sites.each_with_index do |site, index|
        next if site.status.in?("added", "unchanged")
        left = site.before.map { |i| diff.before.report.awaits[i] }
        original = left.find { |row| row.decision.in?("serial", "private") } || next
        source = diff.before.location(original.location)
        label = "#{source}  await #{original.callee}"
        if site.status == "ambiguous"
          @violations << Violation.new("AwaitSiteAmbiguous", "#{label}  cannot pair repeated awaits after edits", site: index)
          next
        end
        right = site.after.map { |i| @candidate.report.awaits[i] }
        if right.empty? || bindings(diff.before, left) != bindings(@candidate, right)
          @violations << Violation.new("AwaitSiteUnmatched", "#{label}  no matching call and declaration in candidate", site: index)
          next
        end
        a, b = copies(left), copies(right)
        next if b[:serial] >= a[:serial] && b[:elided] >= a[:elided] && b[:retained] <= a[:retained]
        reasons = right.map(&.reason).uniq.join(" / ")
        destination = @candidate.location(right.first.location)
        label += " -> #{destination}" if destination != source
        message = "#{label}  #{decisions(left)} -> #{decisions(right)}  #{reasons}"
        @violations << Violation.new("AwaitElisionRegressed", message, site: index)
      end
    end
  end
end
