require "../support/hosted_cleanup"

private EDGE_DROP_SOURCE = <<-ADM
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

  async def route(kind : Int32, limit : Int32) : Int32 fails AllocationError
    if kind == 2
      i = 0
      total = 0
      size = 11
      while i < 2
        item = try ByteBuffer.new(size)
        size = 17
        i += 1
        scope do
          if limit == 0
            next
          end
          moved = item.move
          total += moved.capacity
          if i == 1
            next
          end
        end
      end
      fresh = try ByteBuffer.new(23)
      return total + fresh.capacity
    end

    pair = Pair(ByteBuffer).new((try ByteBuffer.new(11)), (try ByteBuffer.new(17)))
    n = 0
    match kind
    when 0
      while limit > 0
        scope do
          moved = pair.left.move
          n = moved.capacity
          break
        end
      end
    when 1
      scope do
        if limit == 0
          scope.cancel
        end
        moved = pair.left.move
        marker = try ByteBuffer.new(23)
        n = moved.capacity
        scope.cancel
      end
    when 4
      while true
        scope do
          marker = try ByteBuffer.new(23)
          job = hold(pair.left.move)
          break
        end
      end
    when 5
      while true
        scope do
          pair.left.release
          replacement = try ByteBuffer.new(23)
          n = replacement.capacity
          if limit == 0
            scope.cancel
          end
          break
        end
        break
      end
    else
      scope do
        job = hold(pair.left.move)
        scope.cancel
      end
    end
    fresh = try ByteBuffer.new(23)
    n + pair.right.capacity + fresh.capacity
  end

  fun exercise(kind : Int32, limit : Int32) : Int32
    scope do
      match await route(kind, limit)
      when ok(n) then n
      when AllocationError::OutOfMemory(size) then 0 - size
      else -1
      end
    end
  end
  ADM

private EDGE_DROP_CLIENT = <<-C
  #include "scalar_export.h"
  #include <stdint.h>
  #include <stddef.h>
  #include <unistd.h>

  extern void multi_owner_trace_reset(void);
  extern size_t multi_owner_trace_count(void);
  extern int multi_owner_trace_get(size_t, int *, uintptr_t *, size_t *);

  extern void multi_owner_fail_request(size_t);

  /* Positive IDs allocate, negative IDs must free the same address.
     In a failure row the last positive ID is the failed request. */
  static int check(int kind, int limit, int result, const int *events) {
    struct exercise_result out = {0};
    static const size_t sizes[] = {0, 11, 17, 23, 23};
    uintptr_t address[5] = {0};
    multi_owner_trace_reset();
    if (result < 0) multi_owner_fail_request((size_t)-result);
    if (exercise(kind, limit, &out) || out.cleanup) return 1;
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
    static const int breaking[] = {1, 2, -1, 3, -3, -2, 0};
    static const int retained[] = {1, 2, 3, -3, -2, -1, 0};
    static const int next[] = {1, -1, 2, -2, 3, -3, 0};
    static const int cancel[] = {1, 2, 3, -3, -1, 4, -4, -2, 0};
    static const int reused[] = {1, 2, -1, 3, -3, 4, -4, -2, 0};
    static const int fail_inner[] = {1, 2, 3, -1, -2, 0};
    static const int fail_next[] = {1, -1, 2, 0};
    int status;
    if ((status = check(0, 1, 51, breaking))) return 10 + status;
    if ((status = check(0, 0, 40, retained))) return 20 + status;
    if ((status = check(1, 0, 40, retained))) return 30 + status;
    if ((status = check(1, 1, 51, cancel))) return 40 + status;
    if ((status = check(1, 1, -23, fail_inner))) return 50 + status;
    if ((status = check(2, 1, 51, next))) return 60 + status;
    if ((status = check(2, 1, -17, fail_next))) return 70 + status;
    if ((status = check(2, 0, -17, fail_next))) return 80 + status;
    if ((status = check(3, 0, 40, breaking))) return 90 + status;
    /* A break through a scope drops the parent's marker before aborting the child. */
    if ((status = check(4, 0, 40, cancel))) return 100 + status;
    /* The replacement must drop before the post-loop allocation on either exit. */
    if ((status = check(5, 0, 63, reused))) return 110 + status;
    if ((status = check(5, 1, 63, reused))) return 120 + status;
    return 0;
  }
  C

describe "G6g exact-once owner drops across loop and scope edges" do
  {"debug", "release"}.each do |mode|
    it "checks allocation identity and free order for break, zero trips, next and cancellation (#{mode})" do
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", EDGE_DROP_SOURCE, EDGE_DROP_CLIENT,
        interposer: File.join(__DIR__, "fixtures/hosted_scheduler/multi_owner_heap.c"))
    end
  end
end
