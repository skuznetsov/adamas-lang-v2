require "../support/hosted_cleanup"

private BRANCH_DROP_SOURCE = <<-ADM
  struct Pair(T)
    getter left : T
    getter right : T
    def initialize(@left : T, @right : T)
    end
  end

  async def consume(bytes : ByteBuffer) : Int32
    yield_now()
    bytes.capacity
  end

  async def route(kind : Int32, mode : Int32) : Int32 fails AllocationError
    result = 0
    scope do
      pair = Pair(ByteBuffer).new((try ByteBuffer.new(11)), (try ByteBuffer.new(17)))
      n = 0
      if kind == 0
        if mode == 0
          x = pair.left.move
          n = x.capacity
        else
          y = pair.right.move
          n = y.capacity
        end
      else
        match mode
        when 0
          x = pair.left.move
          n = x.capacity
        when 1
          y = pair.right.move
          n = y.capacity
        when 2
          n = pair.right.capacity
        when 3
          z = pair.left.move
          return z.capacity
        when 4
          n = await consume(pair.left.move)
        else
          x = pair.left.move
          extra = try ByteBuffer.new(23)
          return extra.capacity + x.capacity
        end
      end
      fresh = try ByteBuffer.new(11)
      result = n + fresh.capacity
    end
    result
  end

  fun exercise(kind : Int32, mode : Int32) : Int32
    scope do
      match await route(kind, mode)
      when ok(n) then n
      when AllocationError::OutOfMemory(size) then 0 - size
      else -1
      end
    end
  end
  ADM

private BRANCH_DROP_CLIENT = <<-C
  #include "scalar_export.h"
  #include <stdint.h>
  #include <stddef.h>
  #include <unistd.h>

  extern void multi_owner_trace_reset(void);
  extern void multi_owner_fail_request(size_t);
  extern size_t multi_owner_trace_count(void);
  extern int multi_owner_trace_get(size_t, int *, uintptr_t *, size_t *);

  static int check(int kind, int mode) {
    struct exercise_result out = {0};
    static const int results[] = {22, 28, 28, 11, 22, -23, 34};
    multi_owner_trace_reset();
    if (mode == 5) multi_owner_fail_request(23);
    if (exercise(kind, mode, &out) || out.cleanup) return 1;
    if (out.value != results[mode]) return 2;
    /* The third allocation distinguishes an arm exit from task cleanup.
       Check each free against its allocation even if malloc reuses an address. */
    /* Positive IDs allocate, negative IDs release that same object. */
    static const int events[][6] = {
      {1, 2, -1, 3, -3, -2}, /* move left */
      {1, 2, -2, 3, -3, -1}, /* move right */
      {1, 2, 3, -3, -2, -1}, /* retain both */
      {1, 2, -1, -2},        /* return */
      {1, 2, -1, 3, -3, -2}, /* worker handoff */
      {1, 2, 4, -1, -2},     /* failed allocation after a move */
      {1, 2, 4, -4, -1, -2}  /* successful allocation after a move */
    };
    static const size_t sizes[] = {0, 11, 17, 11, 23};
    size_t length = 0;
    while (length < 6 && events[mode][length]) ++length;
    if (multi_owner_trace_count() != length) return 3;
    uintptr_t address[5] = {0};
    for (size_t i = 0; i < length; ++i) {
      int event, step = events[mode][i], id = step < 0 ? -step : step;
      uintptr_t pointer;
      size_t size;
      if (!multi_owner_trace_get(i, &event, &pointer, &size)) return 4;
      if (size != sizes[id] || (!pointer) != (mode == 5 && step == 4)) return 5;
      if (step > 0) {
        if (event != 1) return 6;
        address[id] = pointer;
      } else if (event != 2 || address[id] != pointer) return 7;
    }
    return 0;
  }

  int main(void) {
    alarm(10);
    for (int kind = 0; kind < 2; ++kind)
      for (int mode = 0; mode < (kind ? 7 : 2); ++mode) {
        int status = check(kind, mode);
        if (status) return 100 * kind + 10 * mode + status;
      }
    return 0;
  }
  C

describe "G6f conditional owner cleanup across branches" do
  {"debug", "release"}.each do |mode|
    it "checks free order across if, match, early return and worker transfer (#{mode})" do
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", BRANCH_DROP_SOURCE, BRANCH_DROP_CLIENT,
        interposer: File.join(__DIR__, "fixtures/hosted_scheduler/multi_owner_heap.c"))
    end
  end
end
