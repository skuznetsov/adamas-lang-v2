require "./program"
require "./loan_liveness"
require "./run_storage"
require "./memory_layout"
require "./payloads"
require "./module_types"
require "./literals"
require "./unions"
require "./expressions"
require "./read_buffer"
require "./records"
require "./owned_buffer"
require "./owned_struct"
require "./owner_branches"
require "./owner_refill"
require "./owner_subtree"
require "./buffer_pairs"
require "./format"
require "./parse"
require "./byte_slices"
require "./synchronous_helpers"
require "./module_callables"
require "./prefix"
require "./checkpoints"
require "./await_elision"
require "./typed_await"
require "./patterns"
require "./listener"
require "./multiplex"
require "./failures"
require "./settlement"
require "./object_proof"
require "./host_effects"
require "./linux_backend"

module AdamasV2
  private class SchedulerProgram
    # Embed the version-matched runtime in the compiler. No runtime source
    # path or local checkout is needed when invoking the compiled CLI.
    KERNEL = {{ read_file("#{__DIR__}/kernel.h") }}.sub(%q(#include "linux_kernel.h")) do
      {{ read_file("#{__DIR__}/linux_kernel.h") }}
    end
    RUNTIME = {{ read_file("#{__DIR__}/types.h") }} + "\n" +
              "\n#if AD_REPLAY\n" + {{ read_file("#{__DIR__}/replay.h") }} +
              "\n#else\n" + KERNEL + "\n#endif\n" +
              {{ read_file("#{__DIR__}/runtime.c") }}
                .sub(%q(#include "reactor.c"), {{ read_file("#{__DIR__}/reactor.c") }})
                .sub(%q(#include "csv.c"), {{ read_file("#{__DIR__}/csv.c") }})
                .sub(%q(#include "fragments.c"), {{ read_file("#{__DIR__}/fragments.c") }}) + "\n" +
              {{ read_file("#{__DIR__}/channels.c") }} + "\n" +
              {{ read_file("#{__DIR__}/multiplex.c") }}

    # A zero-slot entry skips admission even if a worker mentions I/O.
    private def admission_fds : Int32
      Math.max(1, @params.count { |_, kind| kind.descriptor? })
    end

    def host_effects : SchedulerHostEffects
      literals = @strings if @parse_string
      return SchedulerHostEffects.new(false, false, false, false, literals: literals) if replay?
      SchedulerHostEffects.new(@has_io, @has_timer, @has_read, @has_write, @has_mux_io, admission_fds, literals)
    end

    # Share the exact admission directions with the generated C contract.
    def scheduled_slots : Array(Int32)
      @params.map_with_index do |(_, kind), slot|
        kind.descriptor? ? (@access[{nil, slot}]? || 1) : 0
      end
    end

    def export_header(name : String) : ScalarCExportHeader
      ScalarCExportHeader.new(name, scheduled_slots: scheduled_slots, replay: replay?,
        profile_map: profile_map, borrowed_input: @borrowed_input, write_all: @has_write_all)
    end

    def source(harness : Bool) : String
      String.build do |io|
        io << "#define AD_NO_ALLOC " << (no_alloc? ? 1 : 0) << "\n"
        io << "#define AD_PRIVATE_AWAIT 1\n" if @private_await
        io << "#define AD_HAS_SCOPE " << (@has_scope ? 1 : 0) << "\n"
        io << "#define AD_HAS_FAILURE " << (@has_failure ? 1 : 0) << "\n"
        io << "#define AD_HAS_RACE " << (@has_race ? 1 : 0) << "\n"
        io << "#define AD_HAS_COMPLETIONS " << (@has_completions ? 1 : 0) << "\n"
        io << "#define AD_HAS_SETTLEMENT " << (@has_settlement ? 1 : 0) << "\n"
        io << "#define AD_HAS_CONTINUATION " << (@has_continuation ? 1 : 0) << "\n"
        io << "#define AD_HAS_IO " << (@has_io ? 1 : 0) << "\n"
        io << "#define AD_ADMISSION_FDS #{admission_fds}\n" if @has_io && !replay?
        io << "#define AD_HAS_MUX " << (@has_mux ? 1 : 0) << "\n"
        io << "#define AD_HAS_MUX_IO " << (@has_mux_io ? 1 : 0) << "\n"
        io << "#define AD_HAS_TIMER " << (@has_timer ? 1 : 0) << "\n"
        io << "#define AD_HAS_READ " << (@has_read ? 1 : 0) << "\n"
        io << "#define AD_HAS_READ_BUFFER 1\n" if @has_read_buffer
        io << "#define AD_HAS_BUFFER_PAIRS 1\n" if @has_buffer_pairs
        io << "#define AD_HAS_OWNED_BUFFER 1\n#define AD_OWNER_SLOTS #{@owner_slots}\n" if @has_owned_buffer
        io << "#define AD_BORROWED_INPUT 1\n" if @borrowed_input
        io << "#define AD_HAS_EXACT_READ 1\n" if @has_exact_read
        io << "#define AD_HAS_RECORD_READ 1\n" if @has_record_read
        io << "#define AD_HAS_CSV 1\n" if @has_csv
        io << "#define AD_HAS_FRAGMENTS 1\n" if @has_fragments
        io << "#define AD_HAS_WRITE_ALL 1\n" if @has_write_all
        io << "#define AD_HAS_WRITE " << (@has_write ? 1 : 0) << "\n"
        io << "#define AD_REPLAY " << (replay? ? 1 : 0) << "\n"
        if replay?
          name = @name.not_nil!
          io << "#include \"scalar_export.h\"\n"
          io << "#define AD_PLAN #{name}_plan\n#define AD_EVENT #{name}_event\n"
          %w(READ WRITE EOF READ_ERROR WRITE_ERROR MAX_EVENTS MAX_STEPS).each do |label|
            io << "#define AD_REPLAY_#{label} #{name.underscore.upcase}_#{label}\n"
          end
        end
        if @profile_offsets
          io << "#define AD_PROFILE 1\n#define AD_METRICS #{@name}_counters\n"
          io << "#define AD_SITES #{@name.not_nil!.underscore.upcase}_SITES\n"
        end
        fuse = no_alloc? && !replay? && !@has_timer && !@has_mux && !@local_edges.empty?
        io << "#define AD_LOCAL_STEPS 1\n" if fuse
        # Avoid duplicating the local switch in straight-line or solo code.
        quantum = fuse && @has_spawn && @has_loop
        io << "#define AD_IO_SPAN 1\n" if quantum && (@has_read || @has_write)
        # Extra owner descriptors multiply by the task count. Reuse the
        # proven frame and launch bounds under the same 64 KiB stack cap.
        @storage.emit(io, admission_fds, @has_mux) if no_alloc? || @owner_slots > 1
        io << RUNTIME << "\n"
        unless @static_arrays.empty?
          SchedulerStaticArrayLayout.emit_carriers(io)
          @static_arrays.each_value { |kind| kind.static_array.not_nil!.emit_abi(io) }
        end
        emit_parsers(io)
        emit_encoder(io) if @has_encoder
        @float_formats.each { |name| emit_float_formatter(io, name) }
        if @has_io || replay?
          io << "static int ad_slot_access(int index) {\n"
          index = 0
          scheduled_slots.each do |access|
            next if access == 0
            io << "  if (index == #{index}) return #{access};\n"
            index += 1
          end
          io << "  return 0;\n}\n"
        end
        private_steps(io) if quantum
        dispatcher(io, fuse, quantum)
        if name = @name
          wrapper(io, name)
        elsif harness
          # Test printing lives outside the scheduler object and its proof.
          io << "int ad_schedule(int32_t *out) { ad_run r; ad_init(&r); ad_execute(&r, NULL, 0);\n"
          io << "*out = r.tasks[0].result; return r.error; }\n"
        else
          io << "int main(void) { ad_run r; ad_init(&r); ad_execute(&r, NULL, 0); return r.error; }\n"
        end
      end
    end

    # Only emit the same closed set of frame transitions as the ordinary
    # dispatcher. An unknown PC or a visible effect stops before execution.
    private def private_steps(io : IO) : Nil
      costs = loop_costs
      entries = Set(Int32).new
      @cases.each_index do |pc|
        next unless edge = @local_edges[pc]?
        {edge.target, edge.alternate}.each do |target|
          entries << target if target && target <= pc && costs[target] > 1
        end
      end
      direct = entries.dup
      # Only forward edges can extend this set. Discover the whole
      # region before choosing words, including indirect writes on exits.
      @cases.each_index do |pc|
        next unless direct.includes?(pc)
        edge = @local_edges[pc]
        {edge.target, edge.alternate}.each do |target|
          direct << target if target && target > pc && (costs[target]? || 0) > 0
        end
      end
      words = loop_words(entries, direct)
      prefixes = loop_prefixes(entries, direct)

      checkpoint_bounds(io, entries, words)
      io << {{ read_file("#{__DIR__}/quantum.c") }} << "\n"
      span_admission(io)
      io << "static int ad_span(ad_run *r, ad_lane *lane, int limit) {\n"
      io << "  ad_task *t = lane->task;\n  int32_t buffer[AD_LOCALS];\n"
      io << "  int pc = t->pc;\n  int n = 0;\n  if (r->error) return 0;\n"
      # Short reads repeatedly restart a scan at the read continuation.
      # Only peel a unique linear case. It keeps its original budget
      # check, and a loop header must still enter through ad_first.
      if !prefixes.empty? && @read_resumes.size == 1 && @local_edges[@read_resumes.first]?.try(&.linear)
        resume = @read_resumes.first
        io << "  if (pc == #{resume}) goto ad_pc#{resume};\n"
      end
      io << "  switch (pc) {\n"
      @local_edges.each_key do |pc|
        next if pc == resume
        label = prefixes[pc]?.is_a?(PrefixBound) ? "ad_first" : "ad_pc"
        io << "  case #{pc}: goto #{label}#{pc};\n"
      end
      io << "  default: return 0;\n  }\n"
      @cases.each_index do |pc|
        next unless edge = @local_edges[pc]?
        if (test = prefixes[pc]?).is_a?(PrefixBound)
          # Reserve the longest path only for the full loop copy.
          io << "ad_first#{pc}:\n  if (limit - n >= #{costs[pc]}) goto ad_enter#{pc};\n"
          short_read(io, pc, test, prefixes[edge.target].as(PrefixRead))
        end
        io << "ad_pc#{pc}:\n  if (n >= limit) goto ad_stop;\n"
        private_turn(io, pc, edge, costs, entries, prefixes)
      end
      words.each { |slot| io << "  int32_t ad_v#{slot};\n" }
      io << "  int32_t ad_offset;\n" unless prefixes.empty?
      entries.each do |pc|
        io << "ad_enter#{pc}:\n"
        if (test = prefixes[pc]?).is_a?(PrefixBound)
          io << "  if (t->v[#{test.index}] < 0 || t->v[#{test.bound}] > t->read_count) goto ad_pc#{pc};\n"
          # Only a nonempty prefix needs a buffer. A private loop cannot
          # suspend, refill or relocate it. Every re-entry takes a new base.
          io << "  ad_offset = t->v[#{test.index}] < t->v[#{test.bound}] ? 4 * t->read_base : 0;\n"
        end
        words.each { |slot| io << "  ad_v#{slot} = t->v[#{slot}];\n" }
        io << "  goto ad_loop#{pc};\n"
      end
      @cases.each_index do |pc|
        next unless direct.includes?(pc)
        io << "ad_loop#{pc}:\n"
        private_turn(io, pc, @local_edges[pc], costs, entries, prefixes, words)
      end
      unless words.empty?
        io << "ad_flush:\n"
        publish_words(io, words)
      end
      # No observer can see a private successor until this span ends.
      io << "ad_stop:\n  if (n) t->pc = pc;\n  return n;\n}\n"
    end

    # A trial needs two private turns in every lane. Reject a known
    # exit without executing the first action, including checked writes.
    # For a mixed branch, only its pure pre-turn test can rule it out.
    private def span_admission(io : IO) : Nil
      # Encode each block as two disjoint immediate masks. A C table
      # would require a new global reference in the pre-O2 effect proof.
      allow = Array.new((@cases.size + 63) // 64, 0_u64)
      test_mask = Array.new(allow.size, 0_u64)
      mixed = {} of Int32 => String
      @local_edges.each do |pc, edge|
        yes = @local_edges.has_key?(edge.target)
        no = (other = edge.alternate) ? @local_edges.has_key?(other) : yes
        next unless yes || no
        if yes != no && (test = edge.entry_test)
          test_mask[pc // 64] |= 1_u64 << (pc % 64)
          mixed[pc] = yes ? test : "!(#{test})"
        else
          allow[pc // 64] |= 1_u64 << (pc % 64)
        end
      end
      unless mixed.empty?
        io << "static int ad_mixed_span(const ad_task *t) {\n  switch (t->pc) {\n"
        mixed.each { |pc, test| io << "  case #{pc}: return #{test};\n" }
        io << "  default: return 0;\n  }\n}\n"
      end
      io << "static int ad_may_span(const ad_task *t) {\n"
      io << "  unsigned pc = (unsigned)t->pc;\n  if (pc >= #{@cases.size}) return 0;\n"
      io << (mixed.empty? ? "  uint64_t allow;\n" : "  uint64_t allow, mixed;\n")
      io << "  switch (pc >> 6) {\n"
      allow.each_with_index do |bits, block|
        next if bits == 0 && test_mask[block] == 0
        io << "  case #{block}: allow = UINT64_C(#{bits});"
        io << " mixed = UINT64_C(#{test_mask[block]});" unless mixed.empty?
        io << " break;\n"
      end
      io << "  default: return 0;\n  }\n"
      io << "  uint64_t bit = UINT64_C(1) << (pc & 63);\n"
      io << "  if (allow & bit) return 1;\n"
      if mixed.empty?
        io << "  return 0;\n"
      else
        io << "  if (!(mixed & bit)) return 0;\n  return ad_mixed_span(t);\n"
      end
      io << "}\n"
    end

    # A proven true header and the following read can retire as a pair.
    # No loop locals are live here. Publish the byte in the frame and
    # let the ordinary successor check the budget before its own turn.
    private def short_read(io : IO, head : Int32, test : PrefixBound, read : PrefixRead) : Nil
      load = head + 1
      target = @local_edges[load].target
      index = "t->v[#{test.index}]"
      bound = "t->v[#{test.bound}]"
      io << "  if (limit - n >= 2 && #{index} >= 0 && #{index} < #{bound} && #{bound} <= t->read_count) {\n"
      io << "#if AD_PROFILE\n    lane->trace[n] = #{head};\n    lane->trace[n + 1] = #{load};\n#endif\n"
      io << "    n += 2;\n    t->v[#{read.dst}] = ((unsigned char *)&r->pool)[4 * t->read_base + #{index}];\n"
      io << "    pc = #{target};\n"
      io << (@local_edges.has_key?(target) ? "    goto ad_pc#{target};\n" : "    goto ad_stop;\n")
      io << "  }\n"
    end

    # Cut every backedge. In the remaining DAG, charge one turn plus
    # the longest forward path to another backedge. A zero marks an exit
    # to individually guarded code, including a path to a visible effect.
    private def loop_costs : Array(Int32)
      costs = Array.new(@cases.size, 0)
      (@cases.size - 1).downto(0) do |pc|
        next unless edge = @local_edges[pc]?
        {edge.target, edge.alternate}.each do |target|
          next unless target && @local_edges.has_key?(target)
          if target <= pc
            costs[pc] = Math.max(costs[pc], 1)
          elsif costs[target] > 0
            costs[pc] = Math.max(costs[pc], 1 + costs[target])
          end
        end
      end
      costs
    end

    # Prefer words written on every forward path to another fast
    # backedge. Paths ending early need the entry value too. All fast
    # copies share one mapping, so nested loops never reload stale words.
    private def loop_words(entries : Set(Int32), direct : Set(Int32)) : Array(Int32)
      return [] of Int32 if entries.empty?
      common = Array(UInt64?).new(@cases.size, nil)
      pinned = 0_u64
      (@cases.size - 1).downto(0) do |pc|
        next unless direct.includes?(pc)
        edge = @local_edges[pc]
        pinned |= edge.pinned
        {edge.target, edge.alternate}.each do |target|
          next unless target
          if target <= pc
            next unless entries.includes?(target)
            mask = 0_u64
          else
            next unless mask = common[target]?
          end
          common[pc] = (common[pc] || UInt64::MAX) & (mask | edge.writes)
        end
      end
      candidates = entries.reduce(0_u64) { |bits, pc| bits | (common[pc] || 0_u64) } & ~pinned
      # Bound the added live state and the cost of a short final trip.
      return [] of Int32 if candidates.popcount > 8
      (0...64).select { |slot| candidates.bit(slot) == 1 }
    end

    private def publish_words(io : IO, words : Array(Int32)) : Nil
      words.each { |slot| io << "  t->v[#{slot}] = ad_v#{slot};\n" }
    end

    private def private_turn(io : IO, pc : Int32, edge : LocalEdge,
                             costs : Array(Int32), entries : Set(Int32), prefixes : Hash(Int32, PrefixFact),
                             words : Array(Int32)? = nil) : Nil
      # Only the guarded copy can consume a read or increment proof.
      proof = words ? prefixes[pc]? : nil
      # A span starts with no error and stops at every failing edge.
      # The two proven replacements cannot set a new error. All other
      # actions keep their original error checks.
      action, checked = case proof
                        when PrefixRead
                          {"pc = #{edge.target}; t->v[#{proof.dst}] = ((unsigned char *)&r->pool)[ad_offset + t->v[#{proof.index}]];", false}
                        when PrefixIncrement
                          {"pc = #{edge.target}; t->v[#{proof.dst}] = t->v[#{proof.index}] + 1;", false}
                        else
                          {edge.action, edge.checked}
                        end
      # Only literal scalar operands from the sealed lowering are
      # substituted. The closing bracket distinguishes e.g. 1 and 10.
      if words
        words.each { |slot| action = action.gsub("t->v[#{slot}]", "ad_v#{slot}") }
      end
      stop = words && !words.empty? ? "ad_flush" : "ad_stop"
      io << "#if AD_PROFILE\n  lane->trace[n] = pc;\n#endif\n"
      io << "  ++n;\n  { " << action << " }\n"
      io << "  if (r->error) goto #{stop};\n" if checked
      # Only the selected successor can run. In particular a short-circuit
      # assignment is never evaluated again to select a branch.
      {edge.target, edge.alternate}.each do |target|
        next unless target && @local_edges.has_key?(target)
        if !words && prefixes[target]?.is_a?(PrefixBound)
          io << "  if (pc == #{target}) goto ad_first#{target};\n"
          next
        elsif target <= pc && entries.includes?(target)
          label = words ? "ad_loop" : "ad_enter"
          io << "  if (pc == #{target} && limit - n >= #{costs[target]}) goto #{label}#{target};\n"
        elsif words && target > pc && costs[target] > 0
          io << "  if (pc == #{target}) goto ad_loop#{target};\n"
          next
        end
        if words && !words.empty?
          io << "  if (pc == #{target}) {\n"
          publish_words(io, words)
          io << "    goto ad_pc#{target};\n  }\n"
        else
          io << "  if (pc == #{target}) goto ad_pc#{target};\n"
        end
      end
      io << "  goto #{stop};\n"
    end

    private def dispatcher(io : IO, fuse : Bool, quantum : Bool) : Nil
      if fuse
        io << "static void ad_step(ad_run *r, ad_task **current) {\n"
        io << "  ad_task *t = *current;\n  int solo = !r->ready && ad_local_allowed(r);\n"
        io << "  if (r->ready) ad_quanta(r, t);\n" if quantum
      else
        io << "static void ad_step(ad_run *r, ad_task *t) {\n"
      end
      io << "  int32_t buffer[AD_LOCALS];\n"
      io << "ad_dispatch:\n" if fuse
      io << "  switch (t->pc) {\n"
      @cases.each_with_index do |action, i|
        io << "  case " << i << ": { " << action
        if fuse && (edge = @local_edges[i]?)
          if edge.linear && i + 1 < @cases.size
            io << " if (!solo || r->error) goto ad_turn; AD_FUSED(); } /* fall through */\n"
          else
            io << " goto ad_turn; }\n"
          end
        else
          io << " return; }\n"
        end
      end
      io << "  default: ad_fail(r, AD_INVALID, t->pc); return;\n  }\n"
      if fuse
        io << "ad_turn:\n  t = ad_local_next(r, t);\n  if (!t) return;\n"
        io << "  *current = t;\n  AD_FUSED();\n  goto ad_dispatch;\n"
      end
      io << "}\n"
    end

    private def wrapper(io : IO, name : String) : Nil
      io << "#include \"scalar_export.h\"\n"
      ScalarCExportHeader::SCHEDULER_STATUSES.each do |status|
        io << "_Static_assert(AD_#{status} == #{name.underscore.upcase}_#{status}, \"scheduler status ABI\");\n"
      end
      signature = [] of String
      @params.each_with_index do |(_, kind), i|
        next if replay? && kind.descriptor?
        if kind == Kind::ByteSlice
          signature << "const uint8_t *input" << "uint64_t length"
          next
        end
        signature << "int32_t #{kind.descriptor? ? "*" : ""}a#{i}"
      end
      signature << "struct #{name}_plan *plan" if replay?
      signature << "struct #{name}_result *out"
      io << "int32_t #{name}(#{signature.join(", ")}) {\n"
      admission_error = @borrowed_input ? "#{name.underscore.upcase}_INVALID_ARGUMENT" : "AD_INVALID"
      io << "  if (!out || (uintptr_t)out % _Alignof(struct #{name}_result)) return #{admission_error};\n"
      if replay?
        io << "  if (!plan || (uintptr_t)plan % _Alignof(struct #{name}_plan) ||\n"
        io << "      ad_overlap((uintptr_t)plan, sizeof(*plan), (uintptr_t)out, sizeof(*out))) return AD_INVALID;\n"
      end
      if @borrowed_input
        io << "  if (!ad_borrow_valid(input, length, (uintptr_t)out, sizeof(*out))) return #{admission_error};\n"
      end
      io << "  ad_run r; ad_init(&r);\n"
      io << "  r.plan = plan;\n" if replay?
      slots = [] of String
      @params.each_with_index do |(_, kind), i|
        if kind == Kind::ByteSlice
          io << "  r.input = input; r.tasks[0].read_count = (int)length;\n"
          io << "  r.tasks[0].v[0] = 0; r.tasks[0].v[1] = (int32_t)length;\n"
        elsif kind.descriptor?
          io << "  if (!a#{i} || ad_overlap((uintptr_t)a#{i}, sizeof(*a#{i}), (uintptr_t)out, sizeof(*out))) return AD_INVALID;\n" unless replay?
          io << "  r.tasks[0].v[#{i}] = #{slots.size};\n"
          slots << "a#{i}"
        else
          slot = @borrowed_input ? i + 1 : i
          io << "  r.tasks[0].v[#{slot}] = a#{i};\n"
        end
      end
      pointers = replay? || slots.empty? ? "NULL" : "(int32_t *[]){#{slots.join(", ")}}"
      if @profile_offsets
        # Never write the larger output before checking every slot for
        # aliasing with it. The remaining admission checks run in ad_execute.
        io << "  r.metrics = &out->metrics; ad_zero(r.metrics, sizeof(*r.metrics));\n"
        io << "  r.metrics->run_bytes = sizeof(r);\n"
      end
      io << "  ad_execute(&r, #{pointers}, #{slots.size});\n"
      io << "  out->value = r.error ? 0 : r.tasks[0].result;\n"
      io << "  out->detail = r.detail; out->cleanup = r.cleanup; return r.error;\n}\n"
    end
  end

  private class LLVMScalarBackend
    def compile_scheduler(program : SchedulerProgram, stage : String, destination : String, mode : String, harness : Bool) : NativeCompileResult
      if SchedulerKernel.linux?(@toolchain.target)
        return compile_linux_scheduler(program, stage, destination, mode, harness)
      end
      if name = program.name
        header = program.export_header(name)
        File.write(File.join(stage, "scalar_export.h"), header.declaration)
        ScalarCExportValidation.new(@toolchain, @manifest, tool_environment).validate!(header, stage, program.span)
      end
      path = File.join(stage, "scheduled.c")
      ir = File.join(stage, "scheduled.ll")
      File.write(path, program.source(harness))
      # Clang lowers only compiler-owned C. Reuse the manifested LLVM
      # verifier, optimization pipeline, target CPU and publication checks.
      flags = @toolchain.link_arguments.reject(&.starts_with?("-fuse-ld=")) +
              %w(-std=c11 -Werror -Wno-tautological-compare -fno-color-diagnostics -S -emit-llvm -Xclang -disable-O0-optnone)
      flags = %w(-fno-builtin -fstack-protector-all -fno-jump-tables) + flags if program.no_alloc?
      args = flags + [path, "-o", ir]
      env = tool_environment.merge({"CPATH" => nil, "C_INCLUDE_PATH" => nil, "CCC_OVERRIDE_OPTIONS" => nil})
      log = IO::Memory.new
      unless Process.run(@toolchain.tool_path("clang"), args, env: env, output: log, error: log).success?
        raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "scheduler compilation failed: #{log.to_s.strip}", program.span)
      end
      stem = File.join(stage, program.name ? "scalar_export" : "module")
      module_ir = File.read(ir)
      layout = nil.as(SchedulerMemoryLayout?)
      if program.no_alloc?
        traps = program.host_effects.verify!(module_ir, program.span, @toolchain.target)
        program.verified_ir!(traps)
      end
      layout = scheduler_memory_layout!(program, path, flags, env, module_ir) if program.explain?
      module_ir += SchedulerKernel::STACK_FAILURE if program.no_alloc?
      object = compile_object(stem, module_ir, mode, keep_intermediates: false, scheduler_no_alloc: program.no_alloc?)
      File.delete(path)
      File.delete(ir)
      validate_relocatable_mach_o!(object)
      if traps
        SchedulerObjectProof.verify!(object, program.name || (harness ? "ad_schedule" : "main"), program.span, traps)
        program.verified_object!
      end
      program.memory_layout = layout if layout
      if program.name
        NativeCompileResult.new(nil, nil, export_paths: {
          object_path: File.join(destination, "scalar_export.o"),
          header_path: File.join(destination, "scalar_export.h"),
        })
      else
        exe = File.join(stage, "program")
        inputs = [object]
        if harness
          client = File.join(stage, "test_driver.c")
          File.write(client, <<-C)
            #include <stdint.h>
            #include <stdio.h>
            extern int ad_schedule(int32_t *out);
            int main(void) {
              int32_t value;
              int status = ad_schedule(&value);
              if (status == #{ScalarCExportHeader::SCHEDULER_STATUSES.index("OVERFLOW").not_nil!}) {
                puts("OVERFLOW");
                return 0;
              }
              if (!status) printf("VALUE %d\\n", value);
              return status;
            }
            C
          inputs << client
        end
        run!("clang", inputs + ["-o", exe] + @toolchain.link_arguments)
        File.delete(client) if client
        validate_mach_o!(exe)
        File.delete(object)
        NativeCompileResult.new(File.join(destination, "program"), nil)
      end
    end

    private def scheduler_memory_layout!(program : SchedulerProgram, generated_c : String,
                                         flags : Array(String), env : Hash(String, String?),
                                         source_llvm : String) : SchedulerMemoryLayout
      work = File.dirname(generated_c)
      witness = File.join(work, "memory_layout.c")
      output = File.join(work, "memory_layout.ll")
      File.write(witness, SchedulerMemoryLayout::WITNESS_SOURCE)
      log = IO::Memory.new
      status = Process.run(@toolchain.tool_path("clang"), flags + [witness, "-o", output],
        env: env, output: log, error: log)
      unless status.success?
        raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure,
          "scheduler memory layout probe failed: #{log.to_s.strip}", program.span)
      end
      SchedulerMemoryLayout.from_llvm!(File.read(output), source_llvm, program.span)
    rescue abort : NativeBackendAbort
      raise abort
    rescue error : IO::Error
      raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure,
        "cannot inspect scheduler memory layout: #{error.message}", program.span)
    end
  end
end
