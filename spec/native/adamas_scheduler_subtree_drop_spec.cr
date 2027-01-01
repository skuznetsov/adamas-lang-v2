require "../support/hosted_cleanup"

private TRIO_TYPE = <<-ADM
  struct Trio(T)
    getter left : T
    getter middle : T
    getter right : T
    def initialize(@left : T, @middle : T, @right : T)
    end
  end

  ADM

private SUBTREE_DROP_SOURCE = TRIO_TYPE + <<-ADM
  struct Wrapper(T, B)
    getter inner : T
    getter spare : B
    getter tag : Int32
    def initialize(@inner : T, @spare : B, @tag : Int32)
    end
  end

  async def replace(kind : Int32) : Int32 fails AllocationError
    initial = Trio(ByteBuffer).new((try ByteBuffer.new(11)), (try ByteBuffer.new(17)), (try ByteBuffer.new(23)))
    spare = try ByteBuffer.new(29)
    outer = Wrapper(Trio(ByteBuffer), ByteBuffer).new(initial.move, spare.move, 43)
    if kind == 2
      # The same commit site now has the opposite survivor order.
      tmp = outer.inner.middle.move
      outer.inner.middle = tmp.move
    end
    old = outer.inner.left.move

    if kind == 0
      scope do
        fresh = Trio(ByteBuffer).new((try ByteBuffer.new(31)), (try ByteBuffer.new(37)), (try ByteBuffer.new(41)))
        outer.inner = fresh.move
      end
    else
      outer.inner = Trio(ByteBuffer).new((try ByteBuffer.new(31)), (try ByteBuffer.new(37)), (try ByteBuffer.new(41)))
    end

    prefix = old.capacity * 1000000 + outer.inner.left.capacity * 10000
    prefix + outer.inner.middle.capacity * 100 + outer.inner.right.capacity + outer.spare.capacity + outer.tag
  end

  fun exercise(kind : Int32) : Int32
    scope do
      match await replace(kind)
      when ok(n) then n
      when AllocationError::OutOfMemory(size) then 0 - size
      else -1
      end
    end
  end
  ADM

private TRIO_CHECK = <<-C
  #include "scalar_export.h"
  #include <stdint.h>
  #include <stddef.h>
  #include <unistd.h>

  extern void multi_owner_trace_reset(void);
  extern size_t multi_owner_trace_count(void);
  extern int multi_owner_trace_get(size_t, int *, uintptr_t *, size_t *);
  extern void multi_owner_fail_request(size_t);

  /* Positive IDs allocate, negative IDs free the same pointer. */
  static int check(int kind, int result, const int *events) {
    struct exercise_result out = {0};
    static const size_t sizes[] = {0, 11, 17, 23, 29, 31, 37, 41};
    uintptr_t address[sizeof sizes / sizeof *sizes] = {0};
    multi_owner_trace_reset();
    if (result < 0) multi_owner_fail_request((size_t)-result);
    if (exercise(kind, &out) || out.cleanup) return 1;
    if (out.value != result) return 2;
    size_t length = 0;
    while (events[length]) ++length;
    if (multi_owner_trace_count() != length) return 3;
    for (size_t i = 0; i < length; ++i) {
      int event, step = events[i], id = step < 0 ? -step : step;
      uintptr_t pointer;
      size_t size;
      if (!multi_owner_trace_get(i, &event, &pointer, &size)) return 4;
      if (size != sizes[id] || (!pointer) != (step > 0 && (int)size == -result)) return 5;
      if (step > 0) {
        if (event != 1) return 6;
        address[id] = pointer;
      } else if (event != 2 || !address[id] || address[id] != pointer) return 7;
    }
    return 0;
  }

  C

private SUBTREE_DROP_CLIENT = TRIO_CHECK + <<-C
  int main(void) {
    alarm(10);
    static const int replaced[] = {1, 2, 3, 4, 5, 6, 7, -3, -2, -7, -6, -5, -1, -4, 0};
    static const int reordered[] = {1, 2, 3, 4, 5, 6, 7, -2, -3, -7, -6, -5, -1, -4, 0};
    static const int first_oom[] = {1, 2, 3, 4, 5, -1, -4, -3, -2, 0};
    static const int second_oom[] = {1, 2, 3, 4, 5, 6, -5, -1, -4, -3, -2, 0};
    static const int later_oom[] = {1, 2, 3, 4, 5, 6, 7, -6, -5, -1, -4, -3, -2, 0};
    int status;
    if ((status = check(0, 11313813, replaced))) return 10 + status;
    if ((status = check(1, -41, later_oom))) return 20 + status;
    if ((status = check(1, 11313813, replaced))) return 30 + status;
    if ((status = check(2, 11313813, reordered))) return 40 + status;
    if ((status = check(1, -31, first_oom))) return 50 + status;
    if ((status = check(1, -37, second_oom))) return 60 + status;
    return 0;
  }
  C

describe "G6i nested owning subtree replacement" do
  {"debug", "release"}.each do |mode|
    it "stages nested leaves, drops old survivors once and preserves scope siblings (#{mode})" do
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", SUBTREE_DROP_SOURCE, SUBTREE_DROP_CLIENT,
        interposer: File.join(__DIR__, "fixtures/hosted_scheduler/multi_owner_heap.c"))
    end
  end
end

private SUBTREE_ROOT_REPLACE_SOURCE = TRIO_TYPE + <<-ADM
  async def replace(kind : Int32) : Int32 fails AllocationError
    root = Trio(ByteBuffer).new((try ByteBuffer.new(11)), (try ByteBuffer.new(17)), (try ByteBuffer.new(23)))
    if kind == 0
      moved = root.left.move
      root = Trio(ByteBuffer).new((try ByteBuffer.new(31)), (try ByteBuffer.new(37)), (try ByteBuffer.new(41)))
      moved.capacity * 1000000 + root.left.capacity * 10000 + root.middle.capacity * 100 + root.right.capacity
    elsif kind == 1
      moved = root.right.move
      root = Trio(ByteBuffer).new((try ByteBuffer.new(31)), (try ByteBuffer.new(37)), (try ByteBuffer.new(41)))
      moved.capacity * 1000000 + root.left.capacity * 10000 + root.middle.capacity * 100 + root.right.capacity
    elsif kind == 2
      moved = root.move
      root = moved.move
      root.left.capacity * 10000 + root.middle.capacity * 100 + root.right.capacity
    else
      root.release
      fresh = Trio(ByteBuffer).new((try ByteBuffer.new(31)), (try ByteBuffer.new(37)), (try ByteBuffer.new(41)))
      root = fresh.move
      root.left.capacity * 10000 + root.middle.capacity * 100 + root.right.capacity
    end
  end

  fun exercise(kind : Int32) : Int32
    scope do
      match await replace(kind)
      when ok(n) then n
      when AllocationError::OutOfMemory(size) then 0 - size
      else -1
      end
    end
  end
  ADM

private SUBTREE_ROOT_REPLACE_CLIENT = TRIO_CHECK + <<-C
  int main(void) {
    alarm(10);
    static const int partial_left[] = {1, 2, 3, 5, 6, 7, -3, -2, -7, -6, -5, -1, 0};
    static const int partial_right[] = {1, 2, 3, 5, 6, 7, -2, -1, -7, -6, -5, -3, 0};
    static const int rollback[] = {1, 2, 3, 5, 6, -5, -1, -3, -2, 0};
    static const int whole_move[] = {1, 2, 3, -3, -2, -1, 0};
    static const int after_release[] = {1, 2, 3, -3, -2, -1, 5, 6, 7, -7, -6, -5, 0};
    int status;
    if ((status = check(0, 11313741, partial_left))) return 10 + status;
    if ((status = check(1, 23313741, partial_right))) return 20 + status;
    if ((status = check(0, -37, rollback))) return 30 + status;
    if ((status = check(2, 111723, whole_move))) return 40 + status;
    if ((status = check(3, 313741, after_release))) return 50 + status;
    return 0;
  }
  C

describe "G6j local owning root replacement" do
  {"debug", "release"}.each do |mode|
    it "reinitializes partial, whole-moved and released roots with exact heap traces (#{mode})" do
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", SUBTREE_ROOT_REPLACE_SOURCE, SUBTREE_ROOT_REPLACE_CLIENT,
        interposer: File.join(__DIR__, "fixtures/hosted_scheduler/multi_owner_heap.c"))
    end
  end
end

describe "G6i cancellation at a whole subtree move" do
  it "cannot observe only a prefix of the moved fields in registration order" do
    source = TRIO_TYPE + <<-ADM
      struct Box(T)
        getter inner : T
        def initialize(@inner : T)
        end
      end

      async def victim(started : Channel(Int32)) : Int32 fails AllocationError
        initial = Trio(ByteBuffer).new((try ByteBuffer.new(11)), (try ByteBuffer.new(17)), (try ByteBuffer.new(23)))
        outer = Box(Trio(ByteBuffer)).new(initial.move)
        started.send(1)
        old = outer.inner.move
        outer.inner = old.move
        yield_now()
        outer.inner.left.capacity
      end

      fun exercise(kind : Int32) : Int32
        scope do
          started = Channel(Int32).new
          job = victim(started)
          started.receive
          job.cancel
          rows = Task.all_settled(job)
          match rows[0]
          when ok(n) then 0
          when cancelled then 1
          else 0
          end
        end
      end
      ADM
    client = TRIO_CHECK + <<-C
      int main(void) {
        alarm(10);
        static const int cancelled[] = {1, 2, 3, -3, -2, -1, 0};
        return check(0, 1, cancelled);
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      interposer: File.join(__DIR__, "fixtures/hosted_scheduler/multi_owner_heap.c"))
  end
end

private CONDITIONAL_RESTORE_SOURCE = TRIO_TYPE + <<-ADM
  async def replace(kind : Int32) : Int32 fails AllocationError
    root = Trio(ByteBuffer).new((try ByteBuffer.new(11)), (try ByteBuffer.new(17)), (try ByteBuffer.new(23)))
    old = root.left.move
    root.left = try ByteBuffer.new(29)

    selected = 0
    if kind < 2
      if kind == 0
        moved = root.left.move
        selected = moved.capacity
      else
        moved = root.right.move
        selected = moved.capacity
      end
    else
      match kind
      when 2
        moved = root.left.move
        selected = moved.capacity
      when 3
        moved = root.right.move
        selected = moved.capacity
      else
        root.release
      end
    end

    root = Trio(ByteBuffer).new((try ByteBuffer.new(31)), (try ByteBuffer.new(37)), (try ByteBuffer.new(41)))
    old.capacity * 10000000 + selected * 1000000 + root.left.capacity * 10000 + root.middle.capacity * 100 + root.right.capacity
  end

  fun exercise(kind : Int32) : Int32
    scope do
      match await replace(kind)
      when ok(n) then n
      when AllocationError::OutOfMemory(size) then 0 - size
      else -1
      end
    end
  end
  ADM

private CONDITIONAL_RESTORE_CLIENT = TRIO_CHECK + <<-C
  int main(void) {
    alarm(10);
    /* The arm-local move drops before staging. Refilled left (4)
       was registered later than middle (2), despite its lower offset. */
    static const int left[] = {1, 2, 3, 4, -4, 5, 6, 7, -3, -2, -7, -6, -5, -1, 0};
    static const int right[] = {1, 2, 3, 4, -3, 5, 6, 7, -4, -2, -7, -6, -5, -1, 0};
    static const int left_first[] = {1, 2, 3, 4, -4, 5, -1, -3, -2, 0};
    static const int right_first[] = {1, 2, 3, 4, -3, 5, -4, -1, -2, 0};
    static const int left_second[] = {1, 2, 3, 4, -4, 5, 6, -5, -1, -3, -2, 0};
    static const int right_second[] = {1, 2, 3, 4, -3, 5, 6, -5, -4, -1, -2, 0};
    static const int left_last[] = {1, 2, 3, 4, -4, 5, 6, 7, -6, -5, -1, -3, -2, 0};
    static const int right_last[] = {1, 2, 3, 4, -3, 5, 6, 7, -6, -5, -4, -1, -2, 0};
    static const int empty[] = {1, 2, 3, 4, -4, -3, -2, 5, 6, 7, -7, -6, -5, -1, 0};
    static const int empty_last[] = {1, 2, 3, 4, -4, -3, -2, 5, 6, 7, -6, -5, -1, 0};
    for (int kind = 0; kind < 4; ++kind) {
      int status, base = 40 * kind;
      if ((status = check(kind, kind % 2 ? 133313741 : 139313741, kind % 2 ? right : left))) return base + status;
      if ((status = check(kind, -31, kind % 2 ? right_first : left_first))) return base + 10 + status;
      if ((status = check(kind, -37, kind % 2 ? right_second : left_second))) return base + 20 + status;
      if ((status = check(kind, -41, kind % 2 ? right_last : left_last))) return base + 30 + status;
    }
    int status;
    if ((status = check(4, 110313741, empty))) return 160 + status;
    if ((status = check(4, -41, empty_last))) return 170 + status;
    return 0;
  }
  C

describe "G6k whole local restoration after conditional field moves" do
  {"debug", "release"}.each do |mode|
    it "restores distinct survivor sets with exact pointer traces across if and match (#{mode})" do
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", CONDITIONAL_RESTORE_SOURCE, CONDITIONAL_RESTORE_CLIENT,
        interposer: File.join(__DIR__, "fixtures/hosted_scheduler/multi_owner_heap.c"))
    end
  end
end

module AdamasV2
  # Exercise actual ownership lowering for every case without running
  # the native linker hundreds of times. Native traces above check drop.
  def self.root_join_error(snapshot : ParsedSourceSnapshot) : String?
    budget = ProjectNominalIndexBudget.new(
      max_units: 1, max_nodes: 1024_i64, max_require_edges: 1_i64, max_events: 128_i64,
      max_unit_depth: 1, max_ast_depth: 64, max_total_source_bytes: 8192_i64,
    )
    origins = ProjectSourceOrigins.seal(snapshot, budget).as(ProjectSourceOriginsSealed).origins
    SchedulerProgram.lower?(origins).not_nil!
    nil
  rescue ex : NativeBackendAbort
    ex.message.not_nil!
  end
end

describe "G6k vacancy proof across nested joins" do
  it "agrees with concrete paths for three leaves, three exits and every legal common refill" do
    fields = ["left", "middle", "right"]
    subsets = (0...8).map { |bits| fields.each_with_index.compact_map { |field, i| field if bits.bit(i) == 1 }.to_a }
    fresh = "Trio(ByteBuffer).new((try ByteBuffer.new(11)), (try ByteBuffer.new(17)), (try ByteBuffer.new(23)))"
    checked = 0
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("root-join") do |dir|
      path = File.join(dir, "cases.adm")
      subsets.each_repeated_permutation(3) do |exits|
        arms = exits.map do |holes|
          holes.empty? ? "yield_now()" : holes.join("\n") { |field| "p.#{field}.release" }
        end
        subsets.each do |refills|
          next unless exits.all? { |holes| (refills - holes).empty? }
          expected = exits.all? { |holes| !(holes - refills).empty? }
          source = TRIO_TYPE + <<-ADM
            async def restore(key : Int32) : Int32 fails AllocationError
              p = #{fresh}
              if key == 0
                #{arms[0]}
              else
                match key == 1
                when true
                  #{arms[1]}
                when false
                  #{arms[2]}
                end
              end
              #{refills.join("\n") { |field| "p.#{field} = try ByteBuffer.new(5)" }}
              p = #{fresh}
              p.left.capacity + p.middle.capacity + p.right.capacity
            end
            fun exercise(key : Int32) : Int32
              scope do
                match await restore(key)
                when ok(n) then n
                else -1
                end
              end
            end
            ADM
          File.write(path, source)
          snapshot = AdamasV2::SpecSupport::HostedCleanup.session(dir).run(root_path: path)
          snapshot.readiness.ready_for_semantic_phase?.should be_true, source
          error = AdamasV2.root_join_error(snapshot)
          if expected
            error.should be_nil, "#{error}\n#{source}"
          else
            error.should_not be_nil, source
            error.not_nil!.should contain("root initialization requires"), source
          end
          checked += 1
        end
      end
    end
    checked.should eq(729)
  end
end
