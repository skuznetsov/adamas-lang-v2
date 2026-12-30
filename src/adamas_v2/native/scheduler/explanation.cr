module AdamasV2
  record SchedulerLocation, path : String, line : Int32, column : Int32, start_byte : Int64, end_byte : Int64

  record SchedulerAwaitExplanation, location : SchedulerLocation, callee : String?, declaration : SchedulerLocation?,
    decision : String, reason : String, success_type : String, success_words : Int32,
    error_type : String?, error_words : Int32, instances : Int32, handle : String? do
    delegate path, line, column, to: location
  end

  record SchedulerExplanation, entry : String?, awaits : Array(SchedulerAwaitExplanation),
    memory : SchedulerMemoryLayout, frame_words : Int32, frame_peak : SchedulerLocation?,
    units : Int32, no_alloc : Bool, replay : Bool, ir_kernel_helpers : Array(String) do
    def no_alloc? : Bool
      no_alloc
    end
  end

  private class SchedulerProgram
    # One set of facts per dispatcher attempt. Keep the operand identity
    # used by the optimizer, but show the whole await in the source file.
    private class LoweringFacts
      getter origins : ProjectSourceOrigins
      getter frame_words = 0
      getter frame_peak : SchedulerLocation?
      getter sites = {} of Tuple(NodeRef, String) => SchedulerAwaitExplanation
      @lines = {} of SourceUnitKey => Array(Int64)
      getter rejections = {} of NodeRef => String

      # A failed trial explains only sites in this surviving dispatcher.
      # A later private trial can supersede a serial failure for a subset.
      def rejected(reason : String, attempted : Set(NodeRef)? = nil) : Nil
        sites.each_key do |(ref, _)|
          rejections[ref] = reason unless attempted && !attempted.includes?(ref)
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
        site.reason.empty? ? site.copy_with(reason: retained_reason(facts.rejections[ref]?)) : site
      end
      sites.sort_by! { |site| {site.path, site.location.start_byte, site.decision} }
      SchedulerExplanation.new(name, sites, layout, facts.frame_words, facts.frame_peak, facts.origins.origin_count, no_alloc?, replay?,
        @verified_ir.try(&.to_a.sort!) || [] of String)
    end

    private def explain_await(node : SyntaxNode, operand : SyntaxNode, task : Kind, decision : String) : Nil
      return unless facts = @facts
      key = {operand.ref, decision}
      if site = facts.sites[key]?
        facts.sites[key] = site.copy_with(instances: site.instances + 1)
        return
      end
      worker = worker_scope[operand.name]? if operand.kind.call? && operand.call_form == CallForm::ParenthesizedDirect
      worker = nil unless worker.try(&.async?)
      declaration = worker.try { |w| facts.location(w.node) }
      callee = decision == "io" ? "read_into" : worker.try(&.node.name)
      reason = case decision
               when "io"      then "descriptor read can suspend without launching a child"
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
      success = task.result_type
      error = task.failure
      facts.sites[key] = SchedulerAwaitExplanation.new(facts.location(node), callee, declaration, decision, reason,
        display_type(success), success.width, error.try { |e| display_type(e) }, error.try(&.width) || 0, 1, operand.kind.var? ? operand.name : nil)
    end

    private def display_type(kind : Kind) : String
      return kind.alternatives.join(" | ") { |item| display_type(item) } unless kind.alternatives.empty?
      kind.name.gsub(/@\d+/, "")
    end

    # Only the original pass knows every global blocker, including ones
    # encountered after this site. Do not assign a failed trial to a handle.
    private def retained_reason(rejection : String?) : String
      return "replay preserves the full task graph" if replay?
      return "elision requires a whole-invocation no alloc contract" unless no_alloc?
      return "synchronous helpers keep the original dispatcher" unless @sync_helpers.empty?
      return "a declaration shadows await in this project" if @shadowed_await
      return "descriptor I/O requires scheduler arbitration" if @has_io
      return "a timer requires scheduler arbitration" if @has_timer
      return "an event listener requires scheduler arbitration" if @has_mux
      rejection || "the compiler could not prove a serial invocation or a private chain without independent work or suspension"
    end
  end
end
