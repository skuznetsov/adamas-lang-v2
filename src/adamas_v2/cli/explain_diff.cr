module AdamasV2
  # A site can have several decisions in one lowering. Keep all its rows,
  # indexed into the original explanation, separate from its source identity.
  private class ExplainSites
    alias Key = Tuple(String, String?, String)
    record Site, rows : Array(Int32), body : String, offset : Int64
    getter groups = {} of Key => Array(Site)

    def initialize(@output : ExplainOutput)
      snapshot = @output.snapshot
      parses = snapshot.parses
      locations = @output.report.awaits.each_index.group_by { |i| @output.report.awaits[i].location }
      snapshot.sources.units.each_value do |unit|
        path = unit.canonical_absolute_path
        bytes = String.new(unit.revision.bytes)
        owners = parses[unit.key].tree.not_nil!.nodes.select { |n| n.kind.function_def? || n.kind.method_def? }
        bodies = {} of NodeRef => String
        locations.each do |location, rows|
          next unless location.path == path
          owner = owners.find { |n| n.span.start_byte <= location.start_byte && location.end_byte <= n.span.end_byte }
          origin = owner.try(&.span.start_byte) || 0_i64
          body = owner ? (bodies[owner.ref] ||= bytes.byte_slice(origin, owner.span.end_byte - origin)) : bytes
          expression = bytes.byte_slice(location.start_byte, location.end_byte - location.start_byte)
          key = {unit_name(path), owner.try(&.name), expression}
          (groups[key] ||= [] of Site) << Site.new(rows, body, location.start_byte - origin)
        end
      end
    end

    # Entry files may have different names. Private workers in different
    # imported modules must remain distinct across relocated projects.
    private def unit_name(path : String) : String
      return "" if path == @output.source
      Path[path].relative_to(Path[@output.source].parent).to_s
    end

    def facts(site : Site)
      site.rows.map do |i|
        row = @output.report.awaits[i]
        {row.callee, row.handle, row.declaration.try { |d| unit_name(d.path) },
         row.decision, row.reason, row.instances, row.success_type, row.success_words,
         row.error_type, row.error_words}
      end
    end
  end

  private class ExplainDiff
    private record Change, status : String, before : Array(Int32), after : Array(Int32), group_changed : Bool? = nil
    @sites = [] of Change

    def initialize(@before : ExplainOutput, @after : ExplainOutput)
      left, right = ExplainSites.new(@before), ExplainSites.new(@after)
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
      {
        run_bytes: b.run_bytes - a.run_bytes, task_bytes: b.task_bytes - a.task_bytes,
        task_capacity: b.task_capacity - a.task_capacity, pool_bytes: b.pool_bytes - a.pool_bytes,
        frame_capacity_words: b.frame_capacity_words - a.frame_capacity_words,
        frame_words: @after.report.frame_words - @before.report.frame_words,
      }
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

    def write(io : IO, human : Bool) : Nil
      if human
        write_text(io)
      else
        summary = counts
        memory, proof = memory_delta, proof_delta
        complete = summary[:ambiguous] == 0
        difference = @sites.any? { |s| s.group_changed || !s.status.in?("unchanged", "ambiguous") } ||
                     memory.values.any? { |v| v != 0 } || proof[:changed]
        {
          schema_version: 1, status: "compared", changed: difference || (complete ? false : nil), complete: complete,
          before: @before.payload.merge({source: @before.source}),
          after: @after.payload.merge({source: @after.source}),
          awaits: summary.merge({sites: @sites.map { |s| {status: s.status, before: s.before, after: s.after, group_changed: s.group_changed} }}),
          memory_delta: memory, no_alloc_delta: proof,
        }.to_json(io)
        io << '\n'
      end
    end

    private def describe(io : IO, output : ExplainOutput, rows : Array(Int32), side : String) : Nil
      rows.each do |i|
        site = output.report.awaits[i]
        io << "    " << side << "  " << output.location(site.location) << "  await " << (site.callee || site.handle || "handle")
        io << "  " << site.decision
        io << "  (#{site.instances} static copies)" if site.instances > 1
        io << "\n      "
        io << "result #{site.success_type} (#{site.success_words}w)"
        if error = site.error_type
          io << "  error #{error} (#{site.error_words}w), separate observation turn"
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
      io.puts "Before  #{@before.source_label}  #{a.entry || "main"}  #{@before.variant}"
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

      io.puts "\nWhole-invocation no alloc"
      left, right = @before.proof, @after.proof
      io.puts "  #{left[:status]} -> #{right[:status]}  (#{a.units} -> #{b.units} source units)"
      io.puts "  Source, LLVM IR and #{left[:object_format]}  #{a.no_alloc? ? "checked" : "skipped"} -> #{b.no_alloc? ? "checked" : "skipped"}"
      delta = proof_delta
      io.puts "  IR helpers cannot be compared without two checked builds" unless delta[:helpers_comparable]
      delta[:helpers_added].each { |name| io.puts "  + IR helper #{name}" }
      delta[:helpers_removed].each { |name| io.puts "  - IR helper #{name}" }
    end
  end
end
