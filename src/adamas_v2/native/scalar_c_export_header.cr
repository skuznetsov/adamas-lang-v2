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
    @replay = false

    SCHEDULER_STATUSES = %w(OK DEADLOCK CLOSED CANCELLED LIMIT INVALID IO SHORT OVERFLOW CLOCK CLOSE LOST)

    def initialize(@name : String, *, scheduled_slots : Array(Int32), @replay : Bool = false)
      @scheduled = true
      @kind = ScalarExportKind::Scalar
      @descriptor = false
      @pending = nil
      @result_type = "int32_t"
      prefix = @name.underscore.upcase
      @statuses = SCHEDULER_STATUSES.map_with_index { |status, index| {"#{prefix}_#{status}", index} }
      if @replay
        {"READ" => 1, "EOF" => 2, "WRITE" => 3, "MAX_EVENTS" => 64, "MAX_STEPS" => 1024}.each do |label, value|
          @statuses << {"#{prefix}_#{label}", value}
        end
        @parameters = (scheduled_slots.select(&.zero?).map { "int32_t" } +
                       ["struct #{@name}_plan *plan", "struct #{@name}_result *out"]).join(", ")
        return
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
          io << "/* A run joins all tasks. Inspect value only on OK. detail reports the first\n"
          io << " * failure and cleanup the first close errno. Exclusive nonblocking descriptor\n"
          io << " * slots must be disjoint from out and each other. Transfer writes -1. */\n"
          if @scheduled_write
            io << "/* The host owns SIGPIPE policy. A cancelled or failed write can have sent a prefix. */\n"
          end
          io << "struct #{@name}_result { int32_t value, detail, cleanup; };\n"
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
