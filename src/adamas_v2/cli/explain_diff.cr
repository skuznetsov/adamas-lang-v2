require "digest/sha256"

module AdamasV2
  # A site can have several decisions in one lowering. Keep all its rows,
  # indexed into the original explanation, separate from its source identity.
  private class ExplainSites
    alias Key = Tuple(String, String?, String)
    record Site, rows : Array(Int32), body : String, offset : Int64
    getter groups = {} of Key => Array(Site)

    # Exactly one identity per distinct location, in first report-row order.
    # Rows and group membership are derived, never loaded as external indices.
    alias Identity = NamedTuple(owner: String?, expression_sha256: String, body_sha256: String, offset: Int64)
    getter output : ExplainReport
    getter identities : Array(Identity)

    def self.capture(output : ExplainOutput) : self
      snapshot = output.snapshot
      parses = snapshot.parses
      locations = output.report.awaits.map(&.location).uniq
      by_location = {} of SchedulerLocation => Identity
      snapshot.sources.units.each_value do |unit|
        path = unit.canonical_absolute_path
        bytes = String.new(unit.revision.bytes)
        owners = parses[unit.key].tree.not_nil!.nodes.select { |n| n.kind.function_def? || n.kind.method_def? }
        bodies = {} of NodeRef => String
        locations.each do |location|
          next unless location.path == path
          owner = owners.find { |n| n.span.start_byte <= location.start_byte && location.end_byte <= n.span.end_byte }
          origin = owner.try(&.span.start_byte) || 0_i64
          body = if owner
                   bodies[owner.ref] ||= Digest::SHA256.hexdigest(bytes.byte_slice(origin, owner.span.end_byte - origin))
                 else
                   unit.content_sha256
                 end
          expression = bytes.byte_slice(location.start_byte, location.end_byte - location.start_byte)
          by_location[location] = {owner: owner.try(&.name), expression_sha256: Digest::SHA256.hexdigest(expression),
                                   body_sha256: body, offset: location.start_byte - origin}
        end
      end
      new(output, locations.map { |location| by_location[location] })
    end

    def initialize(@output, @identities)
      locations = @output.report.awaits.each_index.group_by { |i| @output.report.awaits[i].location }
      raise ArgumentError.new("incomplete await identities") unless locations.size == @identities.size
      locations.each_with_index do |(location, rows), index|
        id = @identities[index]
        key = {@output.unit_name(location.path), id[:owner], id[:expression_sha256]}
        (groups[key] ||= [] of Site) << Site.new(rows, id[:body_sha256], id[:offset])
      end
    end

    def facts(site : Site)
      site.rows.map do |i|
        row = @output.report.awaits[i]
        {row.callee, row.handle, row.declaration.try { |d| @output.unit_name(d.path) },
         row.decision, row.reason, row.instances, row.success_type, row.success_words,
         row.error_type, row.error_words}
      end
    end
  end

  private class ExplainDiff
    private record Change, status : String, before : Array(Int32), after : Array(Int32), group_changed : Bool? = nil
    getter before : ExplainReport
    getter sites = [] of Change

    def initialize(left : ExplainSites, @after : ExplainOutput)
      @before = left.output
      right = ExplainSites.capture(@after)
      (left.groups.keys | right.groups.keys).each do |key|
        a = left.groups[key]? || [] of ExplainSites::Site
        b = right.groups[key]? || [] of ExplainSites::Site
        if a.empty?
          b.each { |site| @sites << Change.new("added", [] of Int32, site.rows) }
        elsif b.empty?
          a.each { |site| @sites << Change.new("removed", site.rows, [] of Int32) }
        elsif a.size == b.size && (a.size == 1 || a.zip(b).all? { |x, y| x.offset == y.offset && x.body == y.body })
          a.zip(b) do |x, y|
            status = left.facts(x) == right.facts(y) ? "unchanged" : "changed"
            @sites << Change.new(status, x.rows, y.rows)
          end
        else
          # Repeated, indistinguishable awaits in an edited body. Pairing
          # by occurrence number could turn an insertion into a false change.
          # Even without a pairing, a different multiset proves a change.
          different = a.map { |site| left.facts(site) }.tally != b.map { |site| right.facts(site) }.tally
          @sites << Change.new("ambiguous", a.flat_map(&.rows), b.flat_map(&.rows), different)
        end
      end
      @sites.sort_by! { |s| {s.before.first? || Int32::MAX, s.after.first? || Int32::MAX} }
    end

    private def counts
      {
        changed:   @sites.count { |s| s.status == "changed" },
        added:     @sites.count { |s| s.status == "added" },
        removed:   @sites.count { |s| s.status == "removed" },
        unchanged: @sites.count { |s| s.status == "unchanged" },
        ambiguous: @sites.count { |s| s.status == "ambiguous" },
      }
    end

    private def memory_delta
      a, b = @before.report.memory, @after.report.memory
      left_heap, right_heap = @before.report.heap, @after.report.heap
      {
        run_bytes: b.run_bytes - a.run_bytes, task_bytes: b.task_bytes - a.task_bytes,
        task_capacity: b.task_capacity - a.task_capacity, pool_bytes: b.pool_bytes - a.pool_bytes,
        frame_capacity_words: b.frame_capacity_words - a.frame_capacity_words,
        frame_words: @after.report.frame_words - @before.report.frame_words,
        heap_peak_bytes: numeric_delta(left_heap.try(&.peak_bytes), right_heap.try(&.peak_bytes)),
        total_peak_bytes: numeric_delta(@before.total_peak_bytes, @after.total_peak_bytes),
        heap_owner_slots: left_heap && right_heap ? right_heap.owner_slots.to_i64 - left_heap.owner_slots.to_i64 : nil,
        heap_transfers: left_heap && right_heap ? right_heap.transfers.to_i64 - left_heap.transfers.to_i64 : nil,
        heap_sites: left_heap && right_heap ? right_heap.sites.size.to_i64 - left_heap.sites.size.to_i64 : nil,
      }
    end

    private def heap_comparison
      left_heap, right_heap = @before.report.heap, @after.report.heap
      status = if left_heap.nil? || right_heap.nil?
                 "unavailable"
               elsif left_heap.peak_bytes.nil? || right_heap.peak_bytes.nil?
                 "unknown"
               else
                 "comparable"
               end
      heap_changed = if left_heap.nil? || right_heap.nil?
                       nil
                     elsif heap_site_facts(@before, left_heap) != heap_site_facts(@after, right_heap) ||
                           left_heap.transfers != right_heap.transfers || left_heap.owner_slots != right_heap.owner_slots
                       true
                     elsif left_heap.peak_bytes && right_heap.peak_bytes
                       left_heap.peak_bytes != right_heap.peak_bytes
                     elsif left_heap.peak_bytes.nil? != right_heap.peak_bytes.nil?
                       true
                     end
      {status: status, changed: heap_changed}
    end

    private def numeric_delta(before : Int64?, after : Int64?) : Int64?
      return unless before && after
      after - before
    end

    private def heap_site_facts(output : ExplainReport, heap : SchedulerHeapExplanation)
      heap.sites.map { |site| {output.unit_name(site.location.path), site.operation, site.capacity_bytes} }.tally
    end

    private def buffer_facts(output : ExplainReport)
      output.report.buffer_operations.map { |site| {output.unit_name(site.location.path), site.operation, site.bytes_bound} }.tally
    end

    private def proof_delta
      a, b = @before.report, @after.report
      # An unchecked build has no verified helper inventory.
      comparable = a.no_alloc? && b.no_alloc?
      added = comparable ? b.ir_kernel_helpers - a.ir_kernel_helpers : [] of String
      removed = comparable ? a.ir_kernel_helpers - b.ir_kernel_helpers : [] of String
      {
        changed: a.no_alloc? != b.no_alloc? || a.units != b.units || !added.empty? || !removed.empty?,
        source_units: b.units - a.units, helpers_comparable: comparable, helpers_added: added, helpers_removed: removed,
      }
    end

    def payload
      summary = counts
      memory, heap, proof = memory_delta, heap_comparison, proof_delta
      complete = summary[:ambiguous] == 0 && heap[:status] == "comparable"
      static_memory_changed = {
        memory[:run_bytes], memory[:task_bytes], memory[:task_capacity], memory[:pool_bytes],
        memory[:frame_capacity_words], memory[:frame_words],
      }.any? { |value| value != 0 }
      difference = @sites.any? { |s| s.group_changed || !s.status.in?("unchanged", "ambiguous") } ||
                   static_memory_changed || heap[:changed] == true || proof[:changed] || buffer_facts(@before) != buffer_facts(@after)
      before = @before.payload.merge({source: @before.source})
      if checksum = @before.baseline_sha256
        before = before.merge({baseline_sha256: checksum})
      end
      {
        schema_version: 1, status: "compared", changed: difference || (complete ? false : nil), complete: complete,
        before: before,
        after: @after.payload.merge({source: @after.source}),
        awaits: summary.merge({sites: @sites.map { |s| {status: s.status, before: s.before, after: s.after, group_changed: s.group_changed} }}),
        memory_delta: memory, heap_delta: heap, no_alloc_delta: proof,
      }
    end

    def write(io : IO, human : Bool) : Nil
      if human
        write_text(io)
      else
        payload.to_json(io)
        io << '\n'
      end
    end

    private def describe(io : IO, output : ExplainReport, rows : Array(Int32), side : String) : Nil
      rows.each do |i|
        site = output.report.awaits[i]
        io << "    " << side << "  " << output.location(site.location) << "  await " << (site.callee || site.handle || "handle")
        io << "  " << site.decision
        io << "  (#{site.instances} static copies)" if site.instances > 1
        io << "\n      "
        io << "result #{site.success_type} (#{site.success_words}w)"
        if error = site.error_type
          io << "  error #{error} (#{site.error_words}w)"
          io << ", separate observation turn" if site.separate_observation?
        end
        io << '\n'
        io.puts "      #{site.reason}"
        site.declaration.try { |d| io.puts "      declared at #{output.location(d)}" }
      end
    end

    private def measure(io : IO, label : String, a : Int32, b : Int32, unit : String) : Nil
      io.puts "  #{label}  #{a} -> #{b} #{unit} (#{b > a ? "+" : ""}#{b - a})"
    end

    private def write_text(io : IO) : Nil
      a, b = @before.report, @after.report
      io.puts "Before  #{@before.baseline_sha256 ? "(saved)  " : ""}#{@before.source_label}  #{a.entry || "main"}  #{@before.variant}"
      io.puts "After   #{@after.source_label}  #{b.entry || "main"}  #{@after.variant}"
      io.puts "#{@before.target}  #{@before.mode}  (after minus before)"
      c = counts
      io.puts "\nAwait decisions  #{c[:changed]} changed, #{c[:added]} added, #{c[:removed]} removed, #{c[:unchanged]} unchanged"
      io.puts "  #{c[:ambiguous]} ambiguous groups, individual changes unknown" if c[:ambiguous] > 0
      @sites.each do |s|
        next if s.status == "unchanged"
        if s.status == "changed"
          io.puts "  #{s.before.map { |i| a.awaits[i].decision }.join(", ")} -> #{s.after.map { |i| b.awaits[i].decision }.join(", ")}"
        elsif s.group_changed
          io.puts "  ambiguous pairing, group changed"
        else
          io.puts "  #{s.status}"
        end
        describe(io, @before, s.before, "before")
        describe(io, @after, s.after, "after ")
      end

      io.puts "\nScheduler memory (static layout)"
      x, y = a.memory, b.memory
      measure(io, "ad_run", x.run_bytes, y.run_bytes, "bytes")
      measure(io, "Task slot", x.task_bytes, y.task_bytes, "bytes")
      measure(io, "Capacity", x.task_capacity, y.task_capacity, "tasks")
      measure(io, "Pool", x.pool_bytes, y.pool_bytes, "bytes")
      measure(io, "Largest assigned frame", a.frame_words, b.frame_words, "words")
      measure(io, "Frame capacity", x.frame_capacity_words, y.frame_capacity_words, "words")
      a.frame_peak.try { |p| io.puts "    before  #{@before.location(p)}" }
      b.frame_peak.try { |p| io.puts "    after   #{@after.location(p)}" }
      io.puts "
Dynamic heap (requested ByteBuffer payload, allocator metadata excluded)"
      heap_numbers, heap_state = memory_delta, heap_comparison
      write_heap(io, "before", @before)
      write_heap(io, "after ", @after)
      if heap_state[:status] == "comparable"
        io.puts "  Heap payload peak bound  #{@before.heap_peak_bytes} -> #{@after.heap_peak_bytes} bytes (#{signed(heap_numbers[:heap_peak_bytes].not_nil!)} bytes)"
        io.puts "  Total peak bound  #{@before.total_peak_bytes} -> #{@after.total_peak_bytes} bytes (#{signed(heap_numbers[:total_peak_bytes].not_nil!)} bytes)"
      else
        io.puts "  Heap payload and total deltas  unavailable (#{heap_state[:status]})"
      end

      @before.write_buffer_operations(io, "Before  ")
      @after.write_buffer_operations(io, "After  ")
      io.puts "\nWhole-invocation no alloc"
      left, right = @before.proof, @after.proof
      io.puts "  #{left[:status]} -> #{right[:status]}  (#{a.units} -> #{b.units} source units)"
      io.puts "  Source, LLVM IR and #{left[:object_format]}  #{a.no_alloc? ? "checked" : "skipped"} -> #{b.no_alloc? ? "checked" : "skipped"}"
      delta = proof_delta
      io.puts "  IR helpers cannot be compared without two checked builds" unless delta[:helpers_comparable]
      delta[:helpers_added].each { |name| io.puts "  + IR helper #{name}" }
      delta[:helpers_removed].each { |name| io.puts "  - IR helper #{name}" }
    end

    private def signed(value : Int64) : String
      value > 0 ? "+#{value}" : value.to_s
    end

    private def write_heap(io : IO, label : String, output : ExplainReport) : Nil
      heap = output.report.heap
      unless heap
        io.puts "    #{label}  heap payload peak unavailable (legacy report)"
        return
      end
      peak = heap.peak_bytes ? "#{heap.peak_bytes} bytes" : "unknown"
      io.puts "    #{label}  heap payload peak bound #{peak}, #{heap.transfers} static transfer sites"
      io.puts "      owner slots: #{heap.owner_slots}" if heap.owner_slots > 1
      io.puts "      #{heap.reason}"
      heap.sites.each do |site|
        io << "      " << output.location(site.location) << "  " << site.operation << "  requested ByteBuffer capacity bound "
        io << (site.capacity_bytes ? "#{site.capacity_bytes} bytes" : "unknown") << '\n'
      end
    end
  end
end
