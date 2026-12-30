require "./scalar_c_export_abi"

module AdamasV2
  # The admitted ABI maps scalar values and borrowed views to fixed-width C parameters.
  private struct ScalarCExportHeader
    STANDARD_HEADERS = %w(
      assert complex ctype errno fenv float inttypes iso646 limits locale math
      setjmp signal stdalign stdarg stdatomic stdbool stddef stdint stdio
      stdlib stdnoreturn string tgmath time wchar wctype
    )
    OPTIONAL_HEADERS          = %w(threads uchar)
    C23_OPTIONAL_HEADERS      = %w(stdbit stdckdint)
    MACRO_CONFLICT            = "scalar export name expands to a macro"
    IDENTIFIER_MACRO_CONFLICT = "scalar C export identifier expands to a macro:"

    getter name : String
    getter kind : ScalarExportKind
    @result_type : String
    @parameters : String
    @statuses : Array(Tuple(String, Int32))
    getter? scheduled : Bool = false
    @scheduled_write = false
    @write_all = false
    @borrowed_input = false
    @replay = false
    @profile_map : NamedTuple(lines: Array(Int32), sha256: String)?
    PROFILE_COUNTERS = %w(dispatches root_dispatches enqueues spawned completed cancelled
      read_calls read_bytes read_retries read_eof write_calls write_bytes
      admission_polls poll_calls blocking_polls poll_slots closes)
    REACTOR_COUNTERS = %w(reactor_creates reactor_updates reactor_waits reactor_events reactor_fallbacks reactor_closes)

    SAMPLE_COUNTERS = %w(nonblocking_signals nonblocking_dormant nonblocking_active nonblocking_progress
      nonblocking_errors nonblocking_useful nonblocking_interrupts nonblocking_slots
      nonblocking_validations nonblocking_commits nonblocking_committed_steps nonblocking_validation_useful)

    SCHEDULER_STATUSES = %w(OK DEADLOCK CLOSED CANCELLED LIMIT INVALID IO SHORT OVERFLOW CLOCK CLOSE LOST)

    def initialize(@name : String, *, scheduled_slots : Array(Int32), @replay : Bool = false, @write_all : Bool = false, @borrowed_input : Bool = false, @profile_map : NamedTuple(lines: Array(Int32), sha256: String)? = nil)
      @scheduled = true
      @kind = ScalarExportKind::Scalar
      @descriptor = false
      @pending = nil
      @result_type = "int32_t"
      prefix = @name.underscore.upcase
      @statuses = SCHEDULER_STATUSES.map_with_index { |status, index| {"#{prefix}_#{status}", index} }
      @statuses << {"#{prefix}_INVALID_ARGUMENT", -1} if @borrowed_input
      if @replay
        {"READ" => 1, "EOF" => 2, "WRITE" => 3, "READ_ERROR" => 4, "WRITE_ERROR" => 5,
         "MAX_EVENTS" => 64, "MAX_STEPS" => 1024}.each do |label, value|
          @statuses << {"#{prefix}_#{label}", value}
        end
        @parameters = (scheduled_slots.select(&.zero?).map { "int32_t" } +
                       ["struct #{@name}_plan *plan", "struct #{@name}_result *out"]).join(", ")
        return
      end
      if profile = @profile_map
        @statuses << {"#{prefix}_SITES", profile[:lines].size}
      end
      @scheduled_write = scheduled_slots.any? { |access| access & 2 != 0 }
      parameters = scheduled_slots.map do |access|
        case access
        when 0 then "int32_t"
        when 1 then "int32_t * /* read */"
        when 2 then "int32_t * /* write */"
        when 3 then "int32_t * /* read/write */"
        else        raise ArgumentError.new("invalid scheduler slot access")
        end
      end
      parameters[0] = "const uint8_t *, uint64_t" if @borrowed_input
      parameters << "struct #{@name}_result *out"
      @parameters = parameters.join(", ")
    end

    def initialize(@name : String, abi : ScalarCExportABI, *, @descriptor : Bool = false, @pending : ScalarPendingPlan? = nil)
      @kind = abi.kind
      @result_type = c_type(abi.result_type)
      @statuses = [] of Tuple(String, Int32)
      if @pending
        prefix = @name.underscore.upcase
        {ScalarPendingPlan::Action, ScalarPendingPlan::Status}.each do |domain|
          domain.values.each do |code|
            @statuses << {"#{prefix}_#{code.to_s.underscore.upcase}", code.value}
          end
        end
        @statuses << {"#{prefix}_MAX_TASKS", ScalarPendingPlan::MAX_TASKS}
        @parameters = "struct #{@name}_state *state, int32_t action, int32_t *slot, int32_t *out"
        return
      end
      if map = abi.status_map
        prefix = @name.underscore.upcase
        @statuses << {"#{prefix}_OK", 0} << {"#{prefix}_INVALID_ARGUMENT", -1}
        map.c_names(@name).zip(map.codes).each { |entry| @statuses << entry }
      end
      parameters = [] of String
      abi.each_parameter do |type, access, _|
        case access
        when ScalarCExportABI::BorrowAccess::ReadOnly
          parameters << "const uint8_t *" << "uint64_t"
        when ScalarCExportABI::BorrowAccess::ExclusiveInt32
          parameters << "int32_t *"
        when ScalarCExportABI::BorrowAccess::StagedOutput
          parameters << "struct #{HostedFrameABI::RESULT_TAG} *"
        else
          parameters << c_type(type)
        end
      end
      parameters << "int32_t *out" unless @statuses.empty?
      @parameters = parameters.empty? ? "void" : parameters.join(", ")
    end

    def declaration : String
      <<-C
      #pragma once
      #include <stdint.h>
      #{@profile_map ? "#ifdef ADAMAS_PROFILE_STDIO\n#include <stdio.h>\n#endif\n" : ""}
      #if defined(__cplusplus)
      extern "C" {
      #endif

      #{declaration_body}

      #if defined(__cplusplus)
      }
      #endif

      C
    end

    def syntax_probe : String
      loop_probe = @pending ? "static int32_t (*const __adamas_loop_probe)(struct #{@name}_task *, int32_t, int32_t) = &#{@name}_run;\n" : ""
      <<-C
      #include "scalar_export.h"
      static #{@result_type} (*const __adamas_export_probe)(#{@parameters}) = &#{@name};
      #{loop_probe}
      C
    end

    def symbols : Array(String)
      @pending ? [@name, "#{@name}_run"] : [@name]
    end

    def name_probe : String
      String.build do |io|
        # Match the POSIX headers used before scalar_export.h by the scheduler.
        # Check generated status identifiers too, e.g. R_OK from access(2).
        if @scheduled
          io << "#ifndef _DARWIN_C_SOURCE\n#define _DARWIN_C_SOURCE\n#endif\n"
          io << "#include <fcntl.h>\n#include <poll.h>\n#include <unistd.h>\n"
        end
        STANDARD_HEADERS.each { |header| io << "#include <" << header << ".h>\n" }
        OPTIONAL_HEADERS.each { |header| write_optional_header(io, header) }
        io << "#if defined(__STDC_VERSION__) && __STDC_VERSION__ >= 202311L\n"
        C23_OPTIONAL_HEADERS.each { |header| write_optional_header(io, header) }
        io << "#endif\n"
        io << "#line 1 \"scalar_export_name\"\n"
        identifiers.each do |identifier|
          if identifier == @name
            io << "#if defined(" << identifier << ")\n#error " << MACRO_CONFLICT << "\n#endif\n"
          else
            io << "#if defined(" << identifier << ")\n#error " << IDENTIFIER_MACRO_CONFLICT << " " << identifier << "\n#endif\n"
          end
        end
        ordinary_identifiers.each do |identifier|
          io << "typedef struct { unsigned char byte; } " << identifier << ";\n"
        end
      end
    end

    private def declaration_body : String
      String.build do |io|
        io << hosted_frame_declarations << "\n" if @kind.hosted_frame?
        unless @statuses.empty?
          io << "enum {\n"
          io << @statuses.map { |name, value| "  #{name} = #{value}" }.join(",\n")
          io << "\n};\n\n"
        end
        if @replay
          prefix = @name.underscore.upcase
          io << <<-C
          /* Exclusive plan and out must be disjoint. Supply count and events in
           * nondecreasing virtual milliseconds. Slots number descriptor arguments
           * from zero. READ supplies a byte, WRITE expects a byte, EOF takes zero.
           * READ_ERROR and WRITE_ERROR carry a positive, non-retry errno in byte.
           * Fault events must match the slot direction. Only the read direction ends at EOF.
           * Each run resets elapsed_ms, both bitmaps and the valid trace length.
           * consumed indexes events, closed indexes slots. LIMIT stops at MAX_STEPS.
           * Inspect value only on OK. INVALID reports a bad event index in detail. */
          struct #{@name}_event { int32_t at_ms, slot, op, byte; };
          struct #{@name}_step { uint64_t at_ms; int32_t task, pc; };
          struct #{@name}_plan {
            int32_t count;
            struct #{@name}_event events[#{prefix}_MAX_EVENTS];
            uint64_t elapsed_ms, consumed, closed;
            int32_t steps;
            struct #{@name}_step trace[#{prefix}_MAX_STEPS];
          };
          struct #{@name}_result { int32_t value, detail, cleanup; };

          C
        elsif @scheduled
          if @borrowed_input
            io << "/* Lend initialized, immutable bytes for this call only. NULL requires length 0.\n"
            io << " * Length must fit Int32. Supply a separate writable result. INVALID_ARGUMENT\n"
            io << " * leaves out untouched. All other statuses write out. INVALID reports a bad\n"
            io << " * index or range in detail. Inspect value only on OK. */\n"
          else
            io << "/* A run joins all tasks. Inspect value only on OK. detail reports the first\n"
            io << " * failure and cleanup the first close errno. Exclusive nonblocking descriptor\n"
            io << " * slots must be disjoint from out and each other. Transfer writes -1. */\n"
          end
          if @scheduled_write
            io << "/* The host owns SIGPIPE policy. A cancelled or failed write can have sent a prefix. */\n"
            if @write_all
              io << "/* Default SIGPIPE can terminate the process before write_all reports WriteError.\n"
              io << " * Keep O_NONBLOCK set on every alias for the whole call. */\n"
            end
          end
          if profile = @profile_map
            sites = "#{@name.underscore.upcase}_SITES"
            io << "/* Counts since entry. Site lines are 1-based, with 0 for synthetic steps.\n"
            io << " * dispatches counts logical turns. Subtract fused_steps for scheduler entries.\n"
            io << " * quantum_steps counts fused turns in complete batches. max_quantum is per task.\n"
            io << " * Nonblocking samples = poll_calls - blocking_polls. Each sample counts once\n"
            io << " * per outcome. Useful includes progress or failure. Dormant signals can\n"
            io << " * validate a private prefix without advancing any I/O.\n"
            io << " * Counters saturate at UINT64_MAX and set saturated. Use this header with\n"
            io << " * its matching object. The caller owns the entire result. */\n"
            io << "static const int32_t #{@name}_lines[#{sites}] = {\n"
            profile[:lines].each_slice(16) { |slice| io << "  " << slice.join(", ") << ",\n" }
            io << "};\nstruct #{@name}_counters {\n"
            PROFILE_COUNTERS.each { |field| io << "  uint64_t #{field};\n" }
            io << "  uint64_t peak_ready, run_bytes, saturated, site_hits[#{sites}];\n  uint64_t fused_steps, quantum_steps, quantum_batches, max_quantum;\n"
            (REACTOR_COUNTERS + SAMPLE_COUNTERS).each { |field| io << "  uint64_t #{field};\n" }
            io << "};\n"
            io << "struct #{@name}_result { int32_t value, detail, cleanup; struct #{@name}_counters metrics; };\n"
            profile_writer(io, sites, profile[:sha256])
          else
            io << "struct #{@name}_result { int32_t value, detail, cleanup; };\n"
          end
        elsif pending = @pending
          io << "/* Zero once. Keep this opaque state exclusive at a stable address until terminal.\n"
          io << " * START takes an exclusive descriptor slot with O_NONBLOCK set, replacing fd with -1.\n"
          io << " * Negative input is unchanged and follows the typed acquisition failure path.\n"
          io << " * Keep only a readiness watch on the fd. Do not close it or change flags.\n"
          io << " * PENDING leaves out untouched. RESUME and CANCEL take a null slot.\n"
          io << " * DONE publishes the program result. CANCELLED publishes 0, CLOSE_FAILED errno.\n"
          io << " * All three are terminal. INVALID and NOT_NONBLOCKING leave inputs unchanged.\n"
          io << " * NOT_NONBLOCKING means F_GETFL failed or the fd lacks nonblocking read access.\n"
          io << " * State, slot and out must be disjoint. Always supply state and out. */\n"
          io << "struct #{@name}_state { uint64_t opaque[#{pending.words}]; };\n"
        elsif @descriptor
          io << "/* Pass an exclusive descriptor slot. On transfer, a nonnegative fd becomes -1.\n"
          io << " * Do not use or close the transferred fd. Negative input remains unchanged. */\n"
        end
        io << @result_type << " " << @name << "(" << @parameters << ");\n"
        if @pending
          io << <<-C

          /* Zero each task once, then set slot. Keep the array exclusive and stationary.
           * Run 1..#{ScalarPendingPlan::MAX_TASKS} tasks until all finish (-1), for one poll round (0), or until
           * a shared timeout expires (>0 ms). Each ready task gets one read per round.
           * Fresh fds must support poll. A failed admission probe leaves all slots unchanged.
           * DONE means all terminal. PENDING preserves ownership. POLL_FAILED and CLOCK_FAILED
           * set errno. A task reporting DESCRIPTOR_LOST is terminal with result EBADF.
           * Inspect status and result per task. To cancel a pending task between runs,
           * assign status from #{@name}(&task.state, #{@name.underscore.upcase}_CANCEL, NULL, &task.result). */
          struct #{@name}_task {
            struct #{@name}_state state;
            int32_t slot, status, result;
          };
          int32_t #{@name}_run(struct #{@name}_task *tasks, int32_t count, int32_t timeout_ms);

          C
        end
      end
    end

    # The optional formatter runs in the client, outside the certified
    # scheduler object. It never sees a descriptor or a source file path.
    private def profile_writer(io : IO, sites : String, sha256 : String) : Nil
      start = %({"schema":1,"export":"#{@name}","source_sha256":"#{sha256}")
      io << <<-C
      #ifdef ADAMAS_PROFILE_STDIO
      /* Call after the export. Each site is [source line, dispatch count] in PC order. */
      static inline int #{@name}_write_json(FILE *stream, const struct #{@name}_result *out) {
        if (!stream || !out || fputs(#{start.inspect}, stream) < 0) return -1;

      C
      (PROFILE_COUNTERS + %w(peak_ready run_bytes saturated fused_steps quantum_steps quantum_batches max_quantum) + REACTOR_COUNTERS + SAMPLE_COUNTERS).each do |field|
        format = %(,"#{field}":%llu)
        io << "  if (fprintf(stream, #{format.inspect}, (unsigned long long)out->metrics.#{field}) < 0) return -1;\n"
      end
      io << <<-C
        if (fputs(",\\"sites\\":[", stream) < 0) return -1;
        for (int i = 0; i < #{sites}; ++i) {
          if (fprintf(stream, "%s[%d,%llu]", i ? "," : "", (int)#{@name}_lines[i],
                      (unsigned long long)out->metrics.site_hits[i]) < 0) return -1;
        }
        return fputs("]}\\n", stream) < 0 ? -1 : 0;
      }
      #endif

      C
    end

    private def hosted_frame_declarations : String
      kind_field, payload_size_field = HostedFrameABI::FIELDS
      statuses = HostedFrameStatus.values.map do |status|
        "  #{status.c_name} = #{status.value}"
      end.join(",\n")
      <<-C
      struct #{HostedFrameABI::RESULT_TAG} {
        uint32_t #{kind_field};
        uint32_t #{payload_size_field};
      };

      enum {
      #{statuses}
      };
      C
    end

    private def identifiers : Array(String)
      names = symbols
      @statuses.each { |status| names << status[0] }
      names << "out" unless @statuses.empty?
      names.concat(["#{@name}_result", "value", "detail", "cleanup"]) if @scheduled
      if @profile_map
        names.concat(["#{@name}_write_json", "#{@name}_lines", "#{@name}_counters", "metrics", "peak_ready", "run_bytes", "saturated", "site_hits", "fused_steps", "quantum_steps", "quantum_batches", "max_quantum"])
        names.concat(PROFILE_COUNTERS)
        names.concat(REACTOR_COUNTERS)
        names.concat(SAMPLE_COUNTERS)
      end
      if @replay
        names.concat(["#{@name}_event", "#{@name}_step", "#{@name}_plan"])
        names.concat(%w(plan at_ms slot op byte task pc count events elapsed_ms consumed closed steps trace))
      end
      if @pending
        names.concat(["#{@name}_state", "#{@name}_task", "opaque", "state", "action", "slot",
                      "status", "result", "tasks", "count", "timeout_ms"])
      end
      if @kind.hosted_frame?
        names << HostedFrameABI::RESULT_TAG
        names.concat(HostedFrameABI::FIELDS.to_a)
        HostedFrameStatus.values.each { |status| names << status.c_name }
      end
      names.uniq
    end

    private def ordinary_identifiers : Array(String)
      names = symbols
      names.concat(["#{@name}_lines", "#{@name}_write_json"]) if @profile_map
      @statuses.each { |status| names << status[0] }
      if @kind.hosted_frame?
        HostedFrameStatus.values.each { |status| names << status.c_name }
      end
      names.uniq
    end

    private def write_optional_header(io : IO, header : String) : Nil
      io << "#if __has_include(<" << header << ".h>)\n"
      io << "#include <" << header << ".h>\n#endif\n"
    end

    private def c_type(type : ScalarValueType) : String
      case type
      when .int32?, .frame_status? then "int32_t"
      when .u_int64?               then "uint64_t"
      when .u_int32?               then "uint32_t"
      else
        raise ArgumentError.new("scalar C export headers do not support #{type}")
      end
    end
  end
end
