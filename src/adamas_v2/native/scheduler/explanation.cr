require "./heap_analysis"

module AdamasV2
  record SchedulerLocation, path : String, line : Int32, column : Int32, start_byte : Int64, end_byte : Int64

  # Live diagnostics only. Historical v1 reports preserve the original
  # primary reason but cannot establish which additional gates were tested.
  record SchedulerAwaitBlocker, code : Symbol, reason : String, location : SchedulerLocation? = nil

  record SchedulerAwaitExplanation, location : SchedulerLocation, callee : String?, declaration : SchedulerLocation?,
    decision : String, reason : String, success_type : String, success_words : Int32,
    error_type : String?, error_words : Int32, instances : Int32, handle : String?,
    blockers : Array(SchedulerAwaitBlocker)? = nil do
    delegate path, line, column, to: location

    def separate_observation? : Bool
      error_words > 0 && decision != "io"
    end
  end

  record SchedulerBufferOperation, location : SchedulerLocation, operation : String, bytes_bound : Int32 do
    OWNED   = {"encode", "copy", "format"}
    BOUNDED = {"encode_into", "copy_into", "format_into"}

    def allocates? : Bool
      OWNED.includes?(operation)
    end
  end

  record SchedulerExplanation, entry : String?, awaits : Array(SchedulerAwaitExplanation),
    memory : SchedulerMemoryLayout, frame_words : Int32, frame_peak : SchedulerLocation?,
    units : Int32, no_alloc : Bool, replay : Bool, ir_kernel_helpers : Array(String),
    heap : SchedulerHeapExplanation?, buffer_operations : Array(SchedulerBufferOperation) = [] of SchedulerBufferOperation do
    def no_alloc? : Bool
      no_alloc
    end
  end

  private class SchedulerProgram
    # One set of facts per dispatcher attempt. Keep the operand identity
    # used by the optimizer, but show the whole await in the source file.
    private class LoweringFacts
      getter origins : ProjectSourceOrigins
      getter buffer_sites = {} of SchedulerLocation => Tuple(String, BufferBound)
      getter frame_words = 0
      getter frame_peak : SchedulerLocation?
      getter sites = {} of Tuple(NodeRef, String) => SchedulerAwaitExplanation
      @lines = {} of SourceUnitKey => Array(Int64)
      getter rejections = {} of NodeRef => SchedulerAwaitBlocker
      getter details = {} of NodeRef => Array(SchedulerAwaitBlocker)

      def detail(ref : NodeRef, blocker : SchedulerAwaitBlocker) : Nil
        (details[ref] ||= [] of SchedulerAwaitBlocker) << blocker
      end

      # A failed trial explains only sites in this surviving dispatcher.
      # A later private trial can supersede a serial failure for a subset.
      def rejected(blocker : SchedulerAwaitBlocker, attempted : Set(NodeRef)? = nil) : Nil
        sites.each_key do |(ref, _)|
          rejections[ref] = blocker unless attempted && !attempted.includes?(ref)
        end
      end

      def initialize(@origins)
      end

      # Use only the captured revision. CRLF counts as one line break.
      def location(node : SyntaxNode) : SchedulerLocation
        span = node.span
        origin = @origins.origin_for_span(span).not_nil!
        revision = origin.revision
        starts = @lines[revision.unit] ||= begin
          offsets = [0_i64]
          offset = 0_i64
          while offset < revision.byte_size
            byte = revision.byte_at(offset)
            offset += 1
            if byte == 10 || (byte == 13 && (offset == revision.byte_size || revision.byte_at(offset) != 10))
              offsets << offset
            end
          end
          offsets
        end
        line = starts.bsearch_index { |start| start > span.start_byte } || starts.size
        column = (span.start_byte - starts[line - 1] + 1).to_i32
        SchedulerLocation.new(origin.captured.canonical_absolute_path, line, column, span.start_byte, span.end_byte)
      end

      def allocated(node : SyntaxNode, words : Int32) : Nil
        return if words <= @frame_words
        @frame_words = words
        @frame_peak = location(node)
      end
    end

    protected property facts : LoweringFacts?
    @verified_ir : Set(String)?
    @verified_object = false
    @shadowed_await = false

    def explain? : Bool
      !@facts.nil?
    end

    def verified_ir!(helpers : Set(String)) : Nil
      @verified_ir = helpers if explain?
    end

    def verified_object! : Nil
      @verified_object = true
    end

    def explanation : SchedulerExplanation
      facts = @facts.not_nil!
      layout = @memory_layout
      unless layout && facts.frame_words <= layout.frame_capacity_words
        raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "missing or inconsistent scheduler layout", span)
      end
      if no_alloc? && !(@verified_ir && @verified_object)
        raise NativeBackendAbort.new(NativeDiagnosticCode::NoAllocUnproven, "scheduler proof did not reach both IR and object verification", span)
      end
      sites = facts.sites.map do |(ref, _), site|
        next site unless site.decision == "retained"
        if site.reason.empty?
          blockers = retained_blockers(facts.rejections[ref]?)
          # Additional trial diagnostics must not change the v1 reason
          # used for comparison with already committed baselines.
          reason = blockers.first?.try(&.reason) || UNPROVED
          facts.details[ref]?.try { |extra| blockers.concat(extra).uniq! }
          blockers << SchedulerAwaitBlocker.new(:UnprovedChain, UNPROVED) if blockers.empty?
          site.copy_with(reason: reason, blockers: blockers)
        else
          code = site.handle ? :ExistingHandle : :IndirectOperand
          site.copy_with(blockers: [SchedulerAwaitBlocker.new(code, site.reason)])
        end
      end
      sites.sort_by! { |site| {site.path, site.location.start_byte, site.decision} }
      # An indirect String or float can come from a later worker. Resolve
      # each closed domain separately once the dispatcher is final.
      bounds = {"String" => @strings.each_key.max_of?(&.bytesize) || 0}
      @float_spellings.each { |name, values| bounds[name] = values.each_value.max_of?(&.bytesize) || 0 }
      bounds["Float64"] = FLOAT64_BYTES if @parse_float
      heap = if @has_owned_buffer
               waits = @has_io || @has_timer || @has_mux || @has_failure || @has_race || @has_settlement || @has_completions || @has_continuation
               @heap_analysis.not_nil!.explanation(layout.task_capacity, @owner_slots, @cases, waits, bounds)
             else
               SchedulerHeapExplanation.empty(@owner_slots)
             end
      # A declared but uncalled worker has lowered code and no request.
      # Keep owned operations aligned with the heap traversal, including
      # its explicit incomplete result when the expansion limit is hit.
      requests = heap.sites.map(&.location).to_set
      operations = [] of SchedulerBufferOperation
      facts.buffer_sites.each do |location, (operation, size)|
        site = SchedulerBufferOperation.new(location, operation, size.is_a?(Int32) ? size : bounds[size])
        operations << site if !site.allocates? || requests.includes?(location)
      end
      operations.sort_by! { |op| {op.location.path, op.location.start_byte} }
      SchedulerExplanation.new(name, sites, layout, facts.frame_words, facts.frame_peak, facts.origins.origin_count, no_alloc?, replay?,
        @verified_ir.try(&.to_a.sort!) || [] of String, heap, operations)
    end

    private def explain_await(node : SyntaxNode, operand : SyntaxNode, task : Kind, decision : String, error : Kind? = task.failure, success : Kind = task.result_type) : Nil
      return unless facts = @facts
      key = {operand.ref, decision}
      if site = facts.sites[key]?
        facts.sites[key] = site.copy_with(instances: site.instances + 1)
        return
      end
      worker = worker_scope[operand.name]? if operand.kind.call? && operand.call_form == CallForm::ParenthesizedDirect
      worker = nil unless worker.try(&.async?)
      declaration = worker.try { |w| facts.location(w.node) }
      callee = decision == "io" ? operand.name : worker.try(&.node.name)
      reason = case decision
               when "io"
                 if success == Kind::OwnedBytes
                   "allocates a task-owned byte buffer before descriptor input can suspend"
                 else
                   operation = operand.name == "write_all" ? "write" : "read"
                   "descriptor #{operation} can suspend without launching a child"
                 end
               when "serial"  then "the complete invocation is serial"
               when "private" then "the child takes its parent's FIFO position and retains its cancellation ID"
               else
                 if worker
                   ""
                 elsif operand.kind.var?
                   "the operand is an existing task handle"
                 else
                   "elision requires a direct async call as the await operand"
                 end
               end
      facts.sites[key] = SchedulerAwaitExplanation.new(facts.location(node), callee, declaration, decision, reason,
        display_type(success), success.width, error.try { |e| display_type(e) }, error.try(&.width) || 0, 1, operand.kind.var? ? operand.name : nil)
    end

    private def display_type(kind : Kind) : String
      return "ByteBuffer" if kind == Kind::OwnedBytes
      return kind.alternatives.join(" | ") { |item| display_type(item) } unless kind.alternatives.empty?
      kind.name.gsub(/@\d+/, "")
    end

    UNPROVED = "the compiler could not prove a serial invocation or a private chain without independent work or suspension"

    # Several independent gates can apply to a single direct call. Preserve
    # their established order and never attach trial failures to handles.
    private def retained_blockers(rejection : SchedulerAwaitBlocker?)
      result = [] of SchedulerAwaitBlocker
      result << SchedulerAwaitBlocker.new(:Replay, "replay preserves the full task graph") if replay?
      result << SchedulerAwaitBlocker.new(:NoAllocRequired, "elision requires a whole-invocation no alloc contract") unless no_alloc?
      result << SchedulerAwaitBlocker.new(:SynchronousHelpers, "synchronous helpers keep the original dispatcher") unless @sync_helpers.empty?
      result << SchedulerAwaitBlocker.new(:ShadowedAwait, "a declaration shadows await in this project") if @shadowed_await
      result << SchedulerAwaitBlocker.new(:DescriptorIO, "descriptor I/O requires scheduler arbitration") if @has_io
      result << SchedulerAwaitBlocker.new(:Timer, "a timer requires scheduler arbitration") if @has_timer
      result << SchedulerAwaitBlocker.new(:EventListener, "an event listener requires scheduler arbitration") if @has_mux
      result << rejection if rejection
      result
    end
  end
end
