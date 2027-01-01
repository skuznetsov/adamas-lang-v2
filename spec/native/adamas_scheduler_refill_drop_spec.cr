require "../support/hosted_cleanup"

private REFILL_DROP_SOURCE = <<-ADM
  struct Pair(T)
    getter left : T
    getter right : T
    def initialize(@left : T, @right : T)
    end
  end

  async def hold(payload : ByteBuffer) : Int32
    yield_now()
    yield_now()
    payload.capacity
  end

  async def route(kind : Int32) : Int32 fails AllocationError
    pair = Pair(ByteBuffer).new((try ByteBuffer.new(11)), (try ByteBuffer.new(17)))
    i = 0
    if kind >= 7
      # Zero, one or two trips before normal exit, OOM or scope cancellation.
      trips = kind - 7
      if kind >= 13
        trips = kind - 13
      elsif kind >= 10
        trips = kind - 10
      end
      total = 0
      scope do
        scoped = pair.move
        while i < trips
          old = scoped.left.move
          scoped.left = try ByteBuffer.new(11)
          i += 1
        end
        total = scoped.left.capacity + scoped.right.capacity
        if kind >= 13
          scope.cancel
        elsif kind >= 10
          unexpected = try ByteBuffer.new(23)
          total = unexpected.capacity
        end
      end
      return total
    end
    if kind == 0
      while i < 2
        moved = pair.left.move
        pair.left = try ByteBuffer.new(23)
        i += 1
        next
      end
    elsif kind == 1
      while i < 2
        scope do
          moved = pair.left.move
          pair.left = try ByteBuffer.new(23)
          observed = moved.capacity + pair.left.capacity
        end
        i += 1
      end
    elsif kind == 2
      moved = pair.left.move
      pair.left = try ByteBuffer.new(23)
      return moved.capacity + pair.right.capacity
    elsif kind == 3
      transferred = 0
      scope do
        job = hold(pair.left.move)
        transferred = await job
      end
      pair.left = try ByteBuffer.new(23)
      return transferred + pair.left.capacity + pair.right.capacity
    else
      if kind == 4
        scope do
          old = pair.left.move
          pair.left = try ByteBuffer.new(23)
          scope.cancel
        end
      elsif kind == 5
        pair.left.release
        pair.left = try ByteBuffer.new(23)
      end
      sum = pair.left.capacity + pair.right.capacity
      pair.release
      return sum
    end
    pair.left.capacity + pair.right.capacity
  end

  fun exercise(kind : Int32) : Int32
    scope do
      match await route(kind)
      when ok(n) then n
      when AllocationError::OutOfMemory(size) then 0 - size
      else -1
      end
    end
  end
  ADM

private REFILL_DROP_CLIENT = <<-C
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
    static const size_t sizes[] = {0, 11, 17, 23, 23, 11, 11};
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
      } else if (event != 2 || address[id] != pointer) return 7;
    }
    return 0;
  }

  int main(void) {
    alarm(10);
    static const int next[] = {1, 2, 3, -1, 4, -3, -4, -2, 0};
    static const int implicit_backedge[] = {1, 2, 3, -1, 4, -3, -4, -2, 0};
    static const int refill_oom[] = {1, 2, 3, -1, -2, 0};
    static const int replaced[] = {1, 2, -1, 3, -3, -2, 0};
    static const int cancelled[] = {1, 2, 3, -1, -3, -2, 0};
    static const int unchanged[] = {1, 2, -2, -1, 0};
    static const int released_oom[] = {1, 2, -1, 3, -2, 0};
    static const int exits[][9] = {
      {1, 2, -2, -1, 0},
      {1, 2, 5, -1, -5, -2, 0},
      {1, 2, 5, -1, 6, -5, -6, -2, 0},
    };
    static const int failures[][10] = {
      {1, 2, 3, -2, -1, 0},
      {1, 2, 5, -1, 3, -5, -2, 0},
      {1, 2, 5, -1, 6, -5, 3, -6, -2, 0},
    };
    int status;
    if ((status = check(0, 40, next))) return 10 + status;
    if ((status = check(1, 40, implicit_backedge))) return 20 + status;
    if ((status = check(2, -23, refill_oom))) return 30 + status;
    if ((status = check(3, 51, replaced))) return 40 + status;
    if ((status = check(4, 40, cancelled))) return 50 + status;
    if ((status = check(5, 40, replaced))) return 60 + status;
    if ((status = check(6, 28, unchanged))) return 70 + status;
    if ((status = check(5, -23, released_oom))) return 80 + status;
    for (int i = 0; i < 3; ++i) {
      if ((status = check(7 + i, 28, exits[i]))) return 90 + 30*i + status;
      if ((status = check(10 + i, -23, failures[i]))) return 100 + 30*i + status;
      if ((status = check(13 + i, 28, exits[i]))) return 110 + 30*i + status;
    }
    return 0;
  }
  C

describe "G6h moved ByteBuffer field refill across scheduler edges" do
  {"debug", "release"}.each do |mode|
    it "tracks pointer identity and drop order for refill, OOM and worker transfer (#{mode})" do
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", REFILL_DROP_SOURCE, REFILL_DROP_CLIENT,
        interposer: File.join(__DIR__, "fixtures/hosted_scheduler/multi_owner_heap.c"))
    end
  end
end

private def interrupted_refill(mode : String, replacement : String, expected : Int32, allocations : Int32, types : String = "")
  root = File.join(__DIR__, "fixtures/hosted_scheduler")
  original = File.read(File.join(root, "generic_owner_lifetime.adm"))
  before = "payload = try await feed.read_exactly(3)\n  packet = Packet(ByteBuffer).new(payload.move, 5)"
  original.should contain(before)
  source = types + original.sub(before, replacement)
  # Modes 4 and 5 return before the first packet. Other modes include a
  # cancelled exact read after one byte arrived, EOF and typed failures.
  count = "(mode == 4 || mode == 5 ? 1 : #{allocations})"
  client = File.read(File.join(root, "owned_lifetime.c"))
    .sub("run(0, 3, 0xfe9d);", "run(0, 3, #{expected});")
    .sub("before + 1 && heap_observed_releases() == freed + 1",
      "before + #{count} && heap_observed_releases() == freed + #{count}")
  client.should contain("freed + #{count}")
  AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", source, client, interposer: File.join(root, "heap_observe.c"))
end

describe "G6h interrupted field initialization" do
  {"debug", "release"}.each do |mode|
    it "drops both generations on exact read failure, parked cancellation and later exits (#{mode})" do
      interrupted_refill(mode, <<-ADM, 0xfea2, 2)
        packet = Packet(ByteBuffer).new((try ByteBuffer.new(11)), 5)
        previous = packet.payload.move
        packet.payload = try await feed.read_exactly(3)
        if previous.capacity != 11
          return -13
        end
        ADM
    end
  end
end

private REFILL_FRAME = <<-ADM
  struct Frame(T)
    getter extra : T
    getter payload : T
    getter bias : Int32
    def initialize(@extra : T, @payload : T, @bias : Int32)
    end
  end

  ADM

describe "G6i interrupted subtree initialization" do
  {"debug", "release"}.each do |mode|
    it "cleans up old, staged and partially read buffers on cancellation and failure (#{mode})" do
      interrupted_refill(mode, <<-ADM, 0xfea4, 4, REFILL_FRAME)
        initial = Frame(ByteBuffer).new((try ByteBuffer.new(11)), (try ByteBuffer.new(17)), 5)
        wrap = Packet(Frame(ByteBuffer)).new(initial.move, 9)
        previous = wrap.payload.payload.move
        wrap.payload = Frame(ByteBuffer).new((try ByteBuffer.new(23)), (try await feed.read_exactly(3)), 7)
        packet = wrap.payload.move
        if previous.capacity != 17 || packet.extra.capacity != 23
          return -13
        end
        ADM
    end
  end
end

describe "G6j interrupted local initialization" do
  {"debug", "release"}.each do |mode|
    it "cleans up both generations when exact read fails or the task is cancelled (#{mode})" do
      interrupted_refill(mode, <<-ADM, 0xfea6, 2)
        packet = Packet(ByteBuffer).new((try ByteBuffer.new(11)), 5)
        previous = packet.payload.move
        packet = Packet(ByteBuffer).new((try await feed.read_exactly(3)), 9)
        if previous.capacity != 11
          return -13
        end
        ADM
    end
  end
end

describe "G6k interrupted conditional initialization" do
  {"debug", "release"}.each do |mode|
    it "cleans up the survivor and staged buffers on parked cancellation or typed failure (#{mode})" do
      interrupted_refill(mode, <<-ADM, 0xfea4, 4, REFILL_FRAME)
        packet = Frame(ByteBuffer).new((try ByteBuffer.new(11)), (try ByteBuffer.new(17)), 5)
        if mode == 1
          previous = packet.extra.move
        else
          previous = packet.payload.move
        end
        packet = Frame(ByteBuffer).new((try ByteBuffer.new(23)), (try await feed.read_exactly(3)), 7)
        if packet.extra.capacity != 23
          return -13
        end
        ADM
    end
  end
end

describe "G6l interrupted nested conditional initialization" do
  {"debug", "release"}.each do |mode|
    it "drops survivors and staged owners on cancellation or typed failure inside a nested RHS (#{mode})" do
      interrupted_refill(mode, <<-ADM, 0xfea4, 4, REFILL_FRAME)
        initial = Frame(ByteBuffer).new((try ByteBuffer.new(11)), (try ByteBuffer.new(17)), 5)
        wrap = Packet(Frame(ByteBuffer)).new(initial.move, 9)
        if mode == 1
          previous = wrap.payload.extra.move
        else
          previous = wrap.payload.payload.move
        end
        wrap.payload = Frame(ByteBuffer).new((try ByteBuffer.new(23)), (try await feed.read_exactly(3)), 7)
        packet = wrap.payload.move
        if packet.extra.capacity != 23
          return -13
        end
        ADM
    end
  end
end
