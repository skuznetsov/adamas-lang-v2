module AdamasV2
  # The saved side of a comparison has no compiler session or source bytes.
  private class ExplainReport
    getter report : SchedulerExplanation
    getter source : String
    getter target : String
    getter mode : String
    getter variant : String
    getter baseline_sha256 : String?

    def initialize(@report, @source, @target, @mode, @variant, @root : Path? = nil, @baseline_sha256 = nil)
    end

    def source_label : String
      relative(@source)
    end

    def relative(path : String) : String
      root = @root
      root ? Path[path].relative_to(root).to_s : path
    end

    # Entry files may have different names. Private workers in different
    # imported modules must remain distinct across relocated projects.
    def unit_name(path : String) : String
      return "" if path == @source
      Path[path].relative_to(Path[@source].parent).to_s
    end

    def write(io : IO, human : Bool) : Nil
      if human
        write_text(io)
      else
        payload.to_json(io)
        io << '\n'
      end
    end

    def location(site : SchedulerLocation) : String
      path = relative(site.path)
      "#{path}:#{site.line}:#{site.column}"
    end

    def heap_peak_bytes : Int64?
      @report.heap.try(&.peak_bytes)
    end

    # The static run allocation and dynamic payload estimate are disjoint.
    def total_peak_bytes : Int64?
      peak = heap_peak_bytes
      peak ? @report.memory.run_bytes.to_i64 + peak : nil
    end

    private def words(count : Int32) : String
      count == 1 ? "1 word" : "#{count} words"
    end

    private def write_text(io : IO) : Nil
      io.puts "#{@report.entry || "main"}  #{@target}  #{@mode}  #{variant}"
      io.puts "\nAwait decisions"
      io.puts "  No prefix await sites" if @report.awaits.empty?
      @report.awaits.each do |site|
        label = case site.decision
                when "serial"  then "elided (serial)"
                when "private" then "elided (private)"
                when "io"      then "I/O"
                else                "retained"
                end
        io << "  " << location(site.location) << "  await " << (site.callee || site.handle || "handle") << "  " << label
        io << "  (#{site.instances} static copies)" if site.instances > 1
        io << '\n'
        io.puts "    #{site.reason}"
        site.declaration.try { |declaration| io.puts "    declared at #{location(declaration)}" }
        io << "    result #{site.success_type} (#{words(site.success_words)})"
        if error = site.error_type
          io << ", error #{error} (#{words(site.error_words)})"
          io << ", separate observation turn" if site.separate_observation?
        end
        io << '\n'
      end

      memory = @report.memory
      io.puts "\nScheduler memory (static layout)"
      io.puts "  ad_run  #{memory.run_bytes} bytes including #{memory.task_capacity} task slots of #{memory.task_bytes} bytes and #{memory.pool_bytes} pool bytes"
      io << "  Largest assigned frame  #{@report.frame_words}/#{memory.frame_capacity_words} words (4 bytes each)"
      @report.frame_peak.try { |peak| io << " at #{location(peak)}" }
      io << '\n'
      io.puts
      write_dynamic_memory_text(io)
      write_buffer_operations(io)
      io.puts "\nWhole-invocation no alloc"
      if @report.no_alloc?
        io.puts "  proved for #{@report.units} source #{@report.units == 1 ? "unit" : "units"}"
        io.puts "  Source   checked the scheduled entry and its workers"
        io.puts "  LLVM IR  checked calls and kernel transitions before optimization"
        unless @report.ir_kernel_helpers.empty?
          io.puts "           #{@report.ir_kernel_helpers.join(", ")}"
        end
        if SchedulerKernel.freestanding?(@target)
          io.puts "  ELF      checked the freestanding object for imports and host transitions"
          io.puts "  Caller   supplies the stack and its protection. ad_run excludes other stack frames."
        else
          io.puts "  #{object_format}  checked the final object against the allowed host effects"
        end
      else
        io.puts "  not requested (IR and object allocation checks skipped)"
      end
    end

    def write_dynamic_memory_text(io : IO) : Nil
      io.puts "Dynamic heap (requested ByteBuffer payload, allocator metadata excluded)"
      if heap = @report.heap
        if peak = heap.peak_bytes
          io.puts "  Heap payload peak bound  #{peak} bytes"
          io.puts "  Total peak bound  #{total_peak_bytes} bytes (static run plus payload)"
        else
          io.puts "  Heap payload peak bound  unknown"
          io.puts "  Total peak bound  unknown"
        end
        io.puts "  Static transfer sites  #{heap.transfers}"
        io.puts "  Owner slots  #{heap.owner_slots}" if heap.owner_slots > 1
        io.puts "  #{heap.reason}"
        heap.sites.each do |site|
          io << "    " << location(site.location) << "  " << site.operation << "  requested ByteBuffer capacity bound "
          io << (site.capacity_bytes ? "#{site.capacity_bytes} bytes" : "unknown") << '\n'
        end
      else
        io.puts "  Heap payload peak bound  unavailable in legacy report"
        io.puts "  Total peak bound  unavailable in legacy report"
      end
    end

    def write_buffer_operations(io : IO, label = "") : Nil
      return if @report.buffer_operations.empty?
      io.puts "\n#{label}Buffer operations (output byte bounds)"
      @report.buffer_operations.each do |site|
        io << "  #{location(site.location)}  #{site.operation}  <= #{site.bytes_bound} bytes  "
        if site.allocates?
          io.puts "owned ByteBuffer, AllocationError"
        else
          io.puts "caller storage, no allocation, BufferError::TooSmall"
        end
      end
    end

    private def object_format : String
      SchedulerKernel.elf?(@target) ? "ELF" : "Mach-O"
    end

    private def coordinates(site : SchedulerLocation?, portable : Bool)
      return unless site
      {path: portable ? relative(site.path) : site.path, line: site.line, column: site.column, start_byte: site.start_byte, end_byte: site.end_byte}
    end

    def proof
      checked = @report.no_alloc?
      {
        status: checked ? "proved" : "not_requested",
        scope: "scheduled_invocation", ir_kernel_helpers: @report.ir_kernel_helpers,
        source: checked, ir: checked, object: checked, object_format: object_format,
      }
    end

    private def heap_payload(heap : SchedulerHeapExplanation, portable : Bool)
      sites = heap.sites.map do |site|
        {
          location:       coordinates(site.location, portable),
          operation:      site.operation,
          capacity_bytes: site.capacity_bytes,
        }
      end
      common = {
        scope:              "requested_bytebuffer_payload_bytes",
        allocator_metadata: "excluded",
        reason:             heap.reason,
        transfers:          heap.transfers,
        sites:              sites,
      }
      heap.owner_slots == 1 ? common : common.merge({owner_slots: heap.owner_slots})
    end

    def payload(portable = false)
      memory = @report.memory
      layout = {
        run_bytes: memory.run_bytes, task_bytes: memory.task_bytes, task_capacity: memory.task_capacity,
        pool_bytes: memory.pool_bytes, frame_capacity_words: memory.frame_capacity_words,
        frame_words: @report.frame_words, frame_peak: coordinates(@report.frame_peak, portable), word_bytes: 4,
      }
      memory_payload = if heap = @report.heap
                         layout.merge({
                           heap_peak_bytes:  heap.peak_bytes,
                           total_peak_bytes: total_peak_bytes,
                           heap:             heap_payload(heap, portable),
                         })
                       else
                         # Keep legacy v1 baselines byte-for-byte canonical.
                         layout
                       end
      result = {
        schema_version: 1, status: "explained", entry: @report.entry, target: @target,
        mode: @mode, variant: variant, source_units: @report.units,
        awaits: @report.awaits.map do |site|
          {
            location: coordinates(site.location, portable), callee: site.callee, handle: site.handle, declaration: coordinates(site.declaration, portable),
            decision: site.decision, reason: site.reason, instances: site.instances,
            success_type: site.success_type, success_words: site.success_words,
            error_type: site.error_type, error_words: site.error_words,
            separate_observation: site.separate_observation?,
          }
        end,
        memory: memory_payload,
        no_alloc: proof,
      }
      return result if @report.buffer_operations.empty?
      result.merge({
        buffer_operations: @report.buffer_operations.map do |site|
          {location: coordinates(site.location, portable), operation: site.operation,
           bytes_bound: site.bytes_bound, allocates: site.allocates?,
           error_type: site.allocates? ? "AllocationError" : "BufferError"}
        end,
      })
    end
  end

  private class ExplainOutput < ExplainReport
    getter snapshot : ParsedSourceSnapshot

    def initialize(options : CompileCommandOptions, report : SchedulerExplanation, @snapshot : ParsedSourceSnapshot)
      sources = @snapshot.sources
      root = Path[sources.canonical_project_root || File.expand_path(options.project_root)]
      source = sources.units[sources.root].canonical_absolute_path
      variant = report.replay ? "replay" : (options.scheduler_profile ? "profile" : "native")
      super(report, source, options.target, options.mode, variant, root)
    end

    def same_capture?(other : ParsedSourceSnapshot) : Bool
      capture(@snapshot) == capture(other)
    end

    private def capture(snapshot : ParsedSourceSnapshot)
      sources = snapshot.sources
      units = sources.units.transform_values { |unit| {unit.canonical_absolute_path, unit.content_sha256} }
      imports = sources.local_requires.map { |edge| {edge.consumer, edge.literal, edge.target} }
      {sources.canonical_project_root, sources.root, units, imports}
    end
  end
end
