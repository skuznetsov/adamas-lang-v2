module AdamasV2
  private class ExplainBaselineError < Exception
    getter code : String

    def initialize(@code, message : String)
      super(message)
    end
  end

  # A repository baseline is a historical observation. Only a fresh compiler
  # result can supply the candidate, including its IR and final object checks.
  private class ExplainBaseline
    KIND      = "adamas.scheduler.baseline"
    MAX_BYTES = 16 * 1024 * 1024
    getter sites : ExplainSites

    def initialize(@sites)
    end

    private def self.encode(sites : ExplainSites)
      output = sites.output
      data = {
        kind: KIND, schema_version: 1, source: output.source_label,
        report: output.payload(portable: true), identities: sites.identities,
      }
      data.merge({sha256: Digest::SHA256.hexdigest(data.to_json)})
    end

    def self.save(path : String, output : ExplainOutput, io : IO, human : Bool) : Nil
      data = encode(ExplainSites.capture(output))
      text = data.to_pretty_json + "\n"
      # Exercise the reader before publishing, including the size and path rules.
      decode(text)
      publish(path, text)
      if human
        io.puts "Saved baseline  #{path}  #{output.source_label}  #{output.target}  #{output.mode}  #{output.variant}"
      else
        io.puts({schema_version: 1, status: "baseline_saved", path: path, sha256: data[:sha256]}.to_json)
      end
    end

    # Link only a closed, complete sibling. A concurrent writer or an existing
    # file (including a dangling symlink) must win over this creation attempt.
    private def self.publish(path : String, text : String) : Nil
      temp = File.tempfile(".adamas-baseline", ".tmp", dir: File.dirname(path))
      begin
        begin
          temp << text
        ensure
          temp.close
        end
        File.link(temp.path, path)
      ensure
        temp.delete
      end
    rescue File::AlreadyExistsError
      raise ExplainBaselineError.new("OutputExists", "baseline already exists, choose a new file")
    rescue IO::Error
      raise ExplainBaselineError.new("BaselineWriteFailed", "cannot create baseline in the selected directory")
    end

    def self.load(path : String, options : CompileCommandOptions) : self
      info = File.info?(path, follow_symlinks: false)
      unless info && info.file? && info.size <= MAX_BYTES
        raise ExplainBaselineError.new("BaselineUnavailable", "expected an existing regular baseline file of at most 16 MiB")
      end
      text = File.open(path) { |file| IO::Sized.new(file, MAX_BYTES + 1).gets_to_end }
      saved = decode(text)
      before = saved.sites.output
      variant = options.scheduler_replay ? "replay" : (options.scheduler_profile ? "profile" : "native")
      mismatch!("target", before.target, options.target)
      mismatch!("mode", before.mode, options.mode)
      mismatch!("scheduler", before.variant, variant)
      saved
    rescue IO::Error
      raise ExplainBaselineError.new("BaselineUnavailable", "cannot read baseline file")
    end

    def compare(candidate : ExplainOutput) : ExplainDiff
      before = @sites.output
      ExplainBaseline.mismatch!("source", before.source, candidate.source_label)
      ExplainBaseline.mismatch!("entry", before.report.entry, candidate.report.entry)
      ExplainDiff.new(@sites, candidate)
    end

    protected def self.mismatch!(field, expected, actual) : Nil
      return if expected == actual
      raise ExplainBaselineError.new("BaselineMismatch", "different #{field} (saved #{expected.inspect}, candidate #{actual.inspect})")
    end

    private def self.invalid!(detail : String) : NoReturn
      raise ExplainBaselineError.new("InvalidBaseline", detail)
    end

    private def self.decode(text : String) : self
      invalid!("invalid baseline size or encoding") unless text.bytesize <= MAX_BYTES && text.valid_encoding?
      parser = JSON::Parser.new(text)
      parser.max_nesting = 12
      data = parser.parse.as_h
      unless data["kind"].as_s == KIND && data["schema_version"].as_i == 1
        invalid!("unsupported baseline kind or version")
      end
      report = data["report"].as_h
      source = relative_path(data["source"].as_s)
      output = ExplainReport.new(decode_report(report), source, report["target"].as_s,
        report["mode"].as_s, report["variant"].as_s, baseline_sha256: data["sha256"].as_s)
      identities = data["identities"].as_a.map do |item|
        id = item.as_h
        {owner: id["owner"].as_s?, expression_sha256: id["expression_sha256"].as_s,
         body_sha256: id["body_sha256"].as_s, offset: id["offset"].as_i64}
      end
      validate_sites(output.report, identities)
      sites = ExplainSites.new(output, identities)
      # The writer defines canonical v1, including redundant proof fields.
      # A round trip also detects duplicate keys, missing nullable fields,
      # unknown fields and a stale checksum. Git may convert line endings.
      unless encode(sites).to_pretty_json + "\n" == text.gsub("\r\n", "\n")
        invalid!("baseline differs from canonical v1 data or checksum")
      end
      new(sites)
    rescue JSON::Error | KeyError | TypeCastError | OverflowError | ArgumentError
      invalid!("malformed scheduler baseline")
    end

    private def self.relative_path(path : String) : String
      if path.empty? || path.matches?(/[\x00-\x1f\x7f\\]|^[A-Za-z]:/) || path.split('/').any?(&.in?("", ".", ".."))
        invalid!("expected a project-relative source path")
      end
      path
    end

    private def self.location(value : JSON::Any) : SchedulerLocation
      h = value.as_h
      site = SchedulerLocation.new(relative_path(h["path"].as_s), h["line"].as_i, h["column"].as_i,
        h["start_byte"].as_i64, h["end_byte"].as_i64)
      unless site.line > 0 && site.column > 0 && site.start_byte >= 0 && site.end_byte >= site.start_byte
        invalid!("invalid source location")
      end
      site
    end

    private def self.heap_peak_limit(largest : Int64, task_capacity : Int32, owner_slots : Int32) : Int64
      largest * task_capacity.to_i64 * owner_slots.to_i64
    end

    private def self.decode_report(r) : SchedulerExplanation
      memory = r["memory"].as_h
      layout = SchedulerMemoryLayout.new(memory["run_bytes"].as_i, memory["task_bytes"].as_i,
        memory["task_capacity"].as_i, memory["frame_capacity_words"].as_i, memory["pool_bytes"].as_i)
      words = memory["frame_words"].as_i
      unless layout.task_bytes > 0 && layout.task_capacity.in?(1..64) && layout.pool_bytes >= 0 &&
             layout.frame_capacity_words > 0 && 0 <= words <= layout.frame_capacity_words &&
             layout.task_bytes.to_i64 * layout.task_capacity + layout.pool_bytes <= layout.run_bytes &&
             layout.frame_capacity_words.to_i64 * 4 <= layout.task_bytes
        invalid!("inconsistent scheduler memory layout")
      end
      proof = r["no_alloc"].as_h
      proved = proof["status"].as_s == "proved"
      helpers = proof["ir_kernel_helpers"].as_a.map(&.as_s)
      units = r["source_units"].as_i
      variant = r["variant"].as_s
      unless units > 0 && (proved || helpers.empty?) && helpers == helpers.uniq.sort &&
             r["mode"].as_s.in?("debug", "release") && variant.in?("native", "profile", "replay")
        invalid!("inconsistent build or proof metadata")
      end
      rows = r["awaits"].as_a.map do |item|
        a = item.as_h
        declaration = location(a["declaration"]) unless a["declaration"].raw.nil?
        SchedulerAwaitExplanation.new(location(a["location"]), a["callee"].as_s?, declaration,
          a["decision"].as_s, a["reason"].as_s, a["success_type"].as_s, a["success_words"].as_i,
          a["error_type"].as_s?, a["error_words"].as_i, a["instances"].as_i, a["handle"].as_s?)
      end
      peak = location(memory["frame_peak"]) unless memory["frame_peak"].raw.nil?
      heap = nil
      heap_keys = %w(heap_peak_bytes total_peak_bytes heap)
      heap_key_count = heap_keys.count { |key| memory.has_key?(key) }
      if heap_key_count > 0
        invalid!("incomplete heap memory report") unless heap_key_count == heap_keys.size
        heap_peak = memory["heap_peak_bytes"].as_i64? unless memory["heap_peak_bytes"].raw.nil?
        total_peak = memory["total_peak_bytes"].as_i64? unless memory["total_peak_bytes"].raw.nil?
        if heap_peak
          invalid!("invalid heap peak") if heap_peak < 0
        elsif total_peak
          invalid!("total heap peak requires a known heap peak")
        end
        h = memory["heap"].as_h
        unless h["scope"].as_s == "requested_bytebuffer_payload_bytes" && h["allocator_metadata"].as_s == "excluded"
          invalid!("inconsistent heap payload scope")
        end
        owner_slots = h["owner_slots"]?.try(&.as_i) || 1
        invalid!("invalid heap owner slot count") unless owner_slots.in?(1..64)
        invalid!("no-alloc baseline has multiple owner slots") if proved && owner_slots != 1
        heap_sites = h["sites"].as_a.map do |item|
          site = item.as_h
          capacity = site["capacity_bytes"].as_i64? unless site["capacity_bytes"].raw.nil?
          invalid!("invalid heap capacity") if capacity && !(0 <= capacity <= Int32::MAX)
          operation = site["operation"].as_s
          unless operation.in?("ByteBuffer.new", "read", "read_exactly") || SchedulerBufferOperation::OWNED.includes?(operation)
            invalid!("invalid heap operation")
          end
          SchedulerHeapSite.new(location(site["location"]), operation, capacity)
        end
        reason = h["reason"].as_s
        transfers = h["transfers"].as_i
        if heap_peak
          unless heap_peak <= heap_peak_limit(Int32::MAX.to_i64, layout.task_capacity, owner_slots)
            invalid!("heap peak exceeds analysis bound")
          end
          if layout.run_bytes.to_i64 > Int64::MAX - heap_peak
            invalid!("total heap peak overflows")
          end
          expected_total = layout.run_bytes.to_i64 + heap_peak
          invalid!("inconsistent total heap peak") unless total_peak == expected_total
          largest = heap_sites.max_of? { |site| site.capacity_bytes || invalid!("unknown capacity with a known peak") } || 0_i64
          unless largest <= heap_peak <= heap_peak_limit(largest, layout.task_capacity, owner_slots)
            invalid!("heap peak inconsistent with request sizes and task slots")
          end
        end
        unless transfers >= 0 && !reason.empty? &&
               (!proved || (heap_peak == 0 && transfers == 0 && heap_sites.empty?))
          invalid!("inconsistent heap explanation")
        end
        heap = SchedulerHeapExplanation.new(heap_peak, reason, transfers, heap_sites, owner_slots: owner_slots)
      end
      buffers = [] of SchedulerBufferOperation
      if operations = r["buffer_operations"]?
        invalid!("buffer operations require heap accounting") unless heap
        operations.as_a.each do |item|
          name = item["operation"].as_s
          size = item["bytes_bound"].as_i
          loc = location(item["location"])
          unless (SchedulerBufferOperation::OWNED.includes?(name) || SchedulerBufferOperation::BOUNDED.includes?(name)) && size >= 0 &&
                 (!name.starts_with?("copy") || size.in?(1..64)) && loc.start_byte < loc.end_byte
            invalid!("invalid buffer operation")
          end
          site = SchedulerBufferOperation.new(loc, name, size)
          invalid!("allocating operation under no alloc") if proved && site.allocates?
          buffers << site
        end
      end
      by_location = buffers.to_h { |site| {site.location, site} }
      invalid!("duplicate buffer location") unless buffers.size == by_location.size
      charged = 0
      heap.try &.sites.each do |request|
        next unless SchedulerBufferOperation::OWNED.includes?(request.operation)
        site = by_location[request.location]?
        unless site && site.operation == request.operation && request.capacity_bytes == Math.max(1, site.bytes_bound)
          invalid!("inconsistent buffer allocation")
        end
        charged += 1
      end
      # Both collections have unique locations (see validate_sites). An
      # omitted request must fail even when the stored peak is still valid.
      invalid!("missing buffer allocation") unless charged == buffers.count(&.allocates?)
      SchedulerExplanation.new(r["entry"].as_s?, rows, layout, words, peak, units, proved, variant == "replay", helpers, heap, buffers)
    end

    private def self.validate_sites(report, identities) : Nil
      groups = report.awaits.group_by(&.location)
      invalid!("missing or extra await identities") unless groups.size == identities.size
      groups.each_with_index do |(site, rows), i|
        id = identities[i]
        unless 0 <= id[:offset] <= site.start_byte && id[:body_sha256].matches?(/\A[0-9a-f]{64}\z/) &&
               id[:expression_sha256].matches?(/\A[0-9a-f]{64}\z/) && rows.uniq(&.decision).size == rows.size &&
               rows.sum(&.instances.to_i64) <= Int32::MAX
          invalid!("invalid await identity or copy count")
        end
        rows.each do |row|
          unless row.decision.in?("serial", "private", "retained", "io") && row.instances > 0 &&
                 row.success_words >= 0 && row.error_words >= 0 && (row.error_words == 0) == row.error_type.nil?
            invalid!("invalid await decision")
          end
          if row.decision.in?("serial", "private") && (!report.no_alloc? || report.replay || !row.callee || !row.declaration)
            invalid!("invalid elided await")
          end
        end
      end
      report.heap.try do |heap|
        locations = heap.sites.map(&.location)
        invalid!("duplicate heap site location") unless locations.uniq.size == locations.size
        locations.each do |location|
          unless location.line > 0 && location.column > 0 && location.start_byte >= 0 && location.end_byte > location.start_byte
            invalid!("invalid heap source location")
          end
        end
      end
    end
  end
end
