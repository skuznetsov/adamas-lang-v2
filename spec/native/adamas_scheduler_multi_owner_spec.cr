require "../support/hosted_cleanup"

private alias MultiHost = AdamasV2::SpecSupport::HostedCleanup
private MULTI_PAIR = <<-ADM
  struct Pair(T)
    getter left : T
    getter right : T
    def initialize(@left : T, @right : T)
    end
  end

  ADM

private def multi_source(body, init = "p = Pair(ByteBuffer).new(b.move, a.move)")
  MULTI_PAIR + <<-ADM
    async def build() : Int32 fails AllocationError
      scope do
        a = try "AB".encode
        b = try "CD".encode
        #{init}
        #{body}
      end
    end
    fun exercise() : Int32
      scope do
        match await build()
        when ok(n) then n
        else -1
        end
      end
    end
    ADM
end

private def multi_check(source, expected)
  client = <<-C
    #include "scalar_export.h"
    int main(void) {
      struct exercise_result out = {0};
      return exercise(&out) || out.cleanup || out.value != #{expected};
    }
    C
  MultiHost.check("release", "c", source, client)
end

describe "G6d storage identity and individual ownership" do
  it "keeps distinct backing stores through two implicit reads, slices, helper arguments and a field move" do
    helper = <<-ADM
      def inspect_pair(x : Bytes, y : Bytes) : Int32
        x[0] * 10000 + y[1] * 100 + x[1]
      end

      ADM
    source = multi_source(<<-ADM)
      n = 0
      if p.left.size == p.right.size
        x = p.left.slice
        y = p.right.slice
        n = inspect_pair(x, y) + p.right[0]
      end
      part = p.left.move
      n + part[0] + p.right[1]
      ADM
    multi_check(helper + source, 67 * 10000 + 66 * 100 + 68 + 65 + 67 + 66)
  end

  it "never uses a longer sibling's loop bound to read beyond the shorter buffer" do
    body = <<-ADM
      i = 0
      sum = 0
      while i < p.left.size
        sum += p.left[i] + p.right[i]
        i += 1
      end
      sum
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        struct exercise_result out = {0};
        return exercise(&out) != EXERCISE_INVALID || out.detail != 2 || out.cleanup;
      }
      C
    source = multi_source(body).sub(%("CD".encode), %("CDEF".encode))
    MultiHost.check("release", "c", source, client)
    MultiHost.check("release", "c", source.sub("p.left[i] + p.right[i]", "p.right[i] + p.left[i]"), client)
    multi_check(source.sub("i < p.left.size", "i < p.right.size"), 67 + 65 + 68 + 66)
  end

  it "maps a reordered pair to the worker while preserving its metadata" do
    worker = <<-ADM
      async def take(pair : Pair(ByteBuffer)) : Int32
        part = pair.right.move
        pair.left[0] * 100 + part[0]
      end

      ADM
    multi_check(worker + multi_source("q = Pair(ByteBuffer).new(p.right.move, p.left.move)\nawait take(q.move)"), 6567)
    # Directly transfer source slots [1, 0] with different lengths and contents.
    direct = worker.sub("pair.left[0]", "(pair.left.size * 100 + pair.left[2])")
    multi_check(direct + multi_source("await take(p.move)").sub(%("CD".encode), %("CDE".encode)), 36965)
  end
end

describe "G6d partial moves and loans" do
  it "borrows one field and independently moves the other without a named struct loan" do
    source = multi_source(<<-ADM)
      view = p.right.slice
      x = p.left.move
      x.release
      view[0] * 100 + p.right[1]
      ADM
    multi_check(source, 6566)
  end

  it "selects the correct leaf after nested moves, release and slot reuse" do
    source = multi_source(<<-ADM)
      c = try "XY".encode
      d = try "EF".encode
      q = Pair(ByteBuffer).new(c.move, d.move)
      both = Pair(Pair(ByteBuffer)).new(p.move, q.move)
      both.left.right.release
      part = both.right.move
      newer = try "Z".encode
      answer = part.left[1] + both.left.left[0] + newer[0]
      both.release
      part.release
      answer
      ADM
    multi_check(source, 89 + 67 + 90)
  end

  it "retains the parent while a single leaf moves to a worker" do
    take = "async def take(x : ByteBuffer) : Int32\n yield_now()\n x[0]\nend\n"
    source = multi_source("child = take(p.right.move)\nleft = p.left[1]\nleft * 100 + (await child)")
    multi_check(take + source, 6865)
  end

  it "checks the backing on each iteration after reading the other buffer" do
    source = multi_source(<<-ADM)
      n = 0
      p.right.slice.lines.each do |line|
        n = p.left[1] * 100 + line[0]
      end
      p.left.release
      p.right.release
      n
      ADM
    multi_check(source, 6865)
  end

  {
    {"x = p.left.move\np.left.size", "moved or released"},
    {"x = p.left.move\ny = p.left.move\ny.size", "moved or released"},
    {"p.right.release\nq = p.move\nq.left.size", "partially moved"},
    {"x = p.left.move\nl = p.borrow\nl.right.size", "partially moved"},
    {"p.left.release\np.left.release\n0", "moved or released"},
    {"p.left.release\np.right.release\np.release\n0", "moved or released"},
    {"x = p.left.slice\np.left.release\nx.size", "while a byte slice is borrowed"},
    {"l = p.borrow\nx = p.right.move\nl.left.size", "struct loan is live"},
    {"x = p.right.slice\nq = p.move\nx.size", "while a byte slice is borrowed"},
    {"if p.left.size > 0\nx = p.left.move\nend\np.left.size", "may have been moved or released"},
    {"q = Pair(ByteBuffer).new(p.left.move, p.left.move)\n0", "moved or released"},
    {"q = Pair(ByteBuffer).new(p.left, p.right.move)\n0", "explicit move"},
    {"q = p\nq.left.size", "cannot be copied"},
    {"p.left.release\nx = try ByteBuffer.new(4)\np.left.capacity", "moved or released"},
  }.each do |body, issue|
    it "refuses #{body.lines.first} (#{issue})" do
      MultiHost.refuse_descriptor(multi_source(body), issue)
    end
  end

  it "rejects a phantom owning parameter even when another parameter has the same type" do
    shape = "struct Phantom(A, B)\n def initialize(@left : A, @right : A)\n end\nend\n"
    init = "p = Phantom(ByteBuffer, ByteBuffer).new(a.move, b.move)"
    MultiHost.refuse_descriptor(shape + multi_source("0", init), "store each owning parameter")
  end

  it "rejects an owning worker signature under an invocation-wide no alloc promise" do
    source = MULTI_PAIR + <<-ADM
      async def take(p : Pair(ByteBuffer)) : Int32 no alloc
        p.left.size + p.right.size
      end
      fun exercise() : Int32
        yield_now()
        0
      end
      ADM
    MultiHost.refuse_descriptor(source, "requires an allocating invocation", "NoAllocUnproven")
  end
end

describe "G6d suspended input and output" do
  it "retains both siblings after an allocating match succeeds, fails or reads a short prefix" do
    source = MULTI_PAIR + <<-ADM
      async def read_extra(feed : BorrowedInt32) : Int32 fails AllocationError
        a = try "AB".encode
        b = try "CDE".encode
        p = Pair(ByteBuffer).new(b.move, a.move)
        view = p.right.slice
        result = 0
        match await feed.read_exactly(2)
        when ok(other) then result = other[1]
        when ExactReadError::End then result = -1
        when ExactReadError::Truncated(got) then result = -10 + got
        when ExactReadError::Failed(code, got) then result = -100 - code - got
        else result = -1000
        end
        result * 10000 + p.left[2] * 100 + view[1]
      end
      fun exercise(feed : BorrowedInt32) : Int32
        scope do
          match await read_extra(feed)
          when ok(n) then n
          else -2
          end
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      #include <errno.h>
      #include <sys/socket.h>
      #include <fcntl.h>
      #include <unistd.h>
      extern uint64_t owned_heap_allocations(void), owned_heap_releases(void);
      static int run(int n, int expected) {
        int32_t feed;
        if (n < 0) {
          /* Pass admission as readable, then fail the actual read. */
          feed = socket(AF_UNIX, SOCK_STREAM, 0);
          if (feed < 0 || fcntl(feed, F_SETFL, O_NONBLOCK)) return 1;
        } else {
          int fds[2];
          if (pipe(fds) || fcntl(fds[0], F_SETFL, O_NONBLOCK) ||
              (n && write(fds[1], "XY", n) != n) || close(fds[1])) return 2;
          feed = fds[0];
        }
        struct exercise_result out = {0};
        uint64_t a = owned_heap_allocations(), f = owned_heap_releases();
        if (exercise(&feed, &out) || feed != -1 || out.cleanup ||
            out.value != expected * 10000 + 69 * 100 + 66) return 3;
        return owned_heap_allocations() != a + 3 || owned_heap_releases() != f + 3;
      }
      int main(void) {
        alarm(10);
        if (run(2, 'Y')) return 10;
        if (run(0, -1)) return 11;
        if (run(1, -9)) return 12;
        if (run(-1, -100 - ENOTCONN)) return 13;
        return 0;
      }
      C
    MultiHost.check("release", "c", source, client, interposer: File.join(__DIR__, "fixtures/hosted_scheduler/owned_heap.c"))
  end

  it "preserves a sibling on success, truncation and a trap after a field move" do
    source = MULTI_PAIR + <<-ADM
      async def relay(feed : BorrowedInt32, sink : BorrowedInt32, mode : Int32) : Int32 fails (AllocationError | ExactReadError | WriteError)
        a = try "AB".encode
        b = try await feed.read_exactly(2)
        p = Pair(ByteBuffer).new(b.move, a.move)
        first = p.left.move
        if mode == 1
          return p.right[2]
        end
        view = p.right.slice
        if mode == 2
          got = try await feed.read_exactly_into(first, 2)
        end
        x = try await sink.write_all(view)
        y = try await sink.write_all(first.slice)
        x * 100 + y
      end
      fun exercise(feed : BorrowedInt32, sink : BorrowedInt32, mode : Int32) : Int32
        scope do
          match await relay(feed, sink, mode)
          when ok(n) then n
          when ExactReadError::Truncated(got) then -100 + got
          else -1
          end
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      #include <fcntl.h>
      #include <string.h>
      #include <unistd.h>
      extern uint64_t owned_heap_allocations(void), owned_heap_releases(void);
      static int run(int n, int mode) {
        int src[2], dst[2];
        if (pipe(src) || pipe(dst) || fcntl(src[0], F_SETFL, O_NONBLOCK) ||
            fcntl(dst[1], F_SETFL, O_NONBLOCK) || write(src[1], "CDEF", n) != n || close(src[1])) return 1;
        int32_t input = src[0], output = dst[1];
        struct exercise_result out = {0};
        uint64_t a = owned_heap_allocations(), f = owned_heap_releases();
        int status = exercise(&input, &output, mode, &out);
        if (input != -1 || output != -1 || out.cleanup ||
            owned_heap_allocations() != a + 2 || owned_heap_releases() != f + 2) return 2;
        if (mode == 1) {
          if (status != EXERCISE_INVALID || out.detail != 2) return 3;
        } else if (status || out.value != (n == 1 ? -99 : 202)) return 4;
        char bytes[5];
        int len = mode != 1 && n >= 2 ? 4 : 0;
        if (read(dst[0], bytes, sizeof(bytes)) != len || memcmp(bytes, mode == 2 ? "ABEF" : "ABCD", len)) return 5;
        return close(dst[0]);
      }
      int main(void) {
        alarm(10);
        return run(2, 0) || run(1, 0) || run(2, 1) || run(4, 2);
      }
      C
    MultiHost.check("release", "c", source, client, interposer: File.join(__DIR__, "fixtures/hosted_scheduler/owned_heap.c"))
    MultiHost.refuse_descriptor(source.sub("view = p.right.slice", "view = first.slice"), "while a byte slice is borrowed")
  end
end

describe "G6d lexical cleanup and capability boundaries" do
  it "drops only loop-local owners on next, break and an inner scope cancellation" do
    body = <<-ADM
      i = 0
      while i < 150
        i += 1
        c = try ByteBuffer.new(3)
        d = try ByteBuffer.new(5)
        pair = Pair(ByteBuffer).new(d.move, c.move)
        part = pair.left.move
        if i == 140
          break
        end
        next
      end
      scope do
        e = try ByteBuffer.new(7)
        f = try ByteBuffer.new(9)
        pair = Pair(ByteBuffer).new(e.move, f.move)
        scope.cancel
      end
      p.left[0] * 100 + p.right[0]
      ADM
    client = <<-C
      #include "scalar_export.h"
      extern uint64_t owned_heap_allocations(void), owned_heap_releases(void), owned_heap_live(void), owned_heap_peak(void);
      extern void owned_heap_reset_peak(void);
      int main(void) {
        struct exercise_result out = {0};
        uint64_t a = owned_heap_allocations(), f = owned_heap_releases(), live = owned_heap_live();
        owned_heap_reset_peak();
        if (exercise(&out) || out.cleanup || out.value != 6765) return 1;
        if (owned_heap_allocations() != a + 284 || owned_heap_releases() != f + 284) return 2;
        return owned_heap_live() != live || owned_heap_peak() != live + 4;
      }
      C
    MultiHost.check("release", "c", multi_source(body), client, interposer: File.join(__DIR__, "fixtures/hosted_scheduler/owned_heap.c"))
  end

  it "resolves two getters to the same stored leaf" do
    alias_getter = "getter left : T\n  def first : T\n    @left\n  end"
    source = multi_source("x = p.first.move\np.left.size").sub("getter left : T", alias_getter)
    MultiHost.refuse_descriptor(source, "moved or released")
  end

  it "retains the stack budget when repeated launches combine with many live owners" do
    more = Array.new(32) { |i| "x#{i} = try ByteBuffer.new(1)" }.join("\n")
    source = multi_source(<<-ADM)
      #{more}
      i = 0
      while i < 2
        child = spawn do
          yield_now()
          0
        end
        i += 1
      end
      0
      ADM
    MultiHost.refuse_descriptor(source, "scheduler run exceeds the stack storage budget", "BackendFailure")
  end

  it "refuses a 65th simultaneous allocation before native emission" do
    more = Array.new(63) { |i| "x#{i} = try ByteBuffer.new(1)" }.join("\n")
    MultiHost.refuse_descriptor(multi_source("#{more}\n0"), "at most 64 buffers")
  end
end

describe "G6d inferred loan boundaries" do
  it "keeps the outer loan after a nested loan of the same leaf" do
    source = multi_source(<<-ADM)
      outer = p.left.slice
      if outer.size > 0
        inner = p.left.slice
        n = inner[0]
      end
      part = p.left.move
      outer[0]
      ADM
    MultiHost.refuse_descriptor(source, "while a byte slice is borrowed")
  end

  it "allows allocating and writing independent storage while a sibling view is live" do
    body = <<-ADM
      part = p.left.move
      view = p.right.slice
      extra = try "xy".encode
      match "Q".encode_into(part)
      when ok(n) then part[0] * 10000 + view[0] * 100 + extra[1]
      else -1
      end
      ADM
    multi_check(multi_source(body), 81 * 10000 + 65 * 100 + 121)
    MultiHost.refuse_descriptor(multi_source(body.sub("p.right.slice", "part.slice")), "while a byte slice is borrowed")
  end

  it "ends an inner loan on scope cancellation without dropping the parent" do
    source = multi_source(<<-ADM)
      outer = p.left.slice
      scope do
        inner = p.right.slice
        scope.cancel
      end
      part = p.right.move
      part[1] * 100 + outer.slice(1)[0]
      ADM
    multi_check(source, 6668)
  end

  it "protects an earlier slice across a suspending sibling only for the same leaf" do
    prefix = <<-ADM
      def scan(view : Bytes, n : Int32) : Int32
        view[1] * 100 + n
      end
      async def take(x : ByteBuffer) : Int32
        yield_now()
        x[0]
      end

      ADM
    body = "scan(p.right.slice, await take(p.left.move))"
    multi_check(prefix + multi_source(body), 6667)
    MultiHost.refuse_descriptor(prefix + multi_source(body.sub("left.move", "right.move")), "while a byte slice is borrowed")
  end
end
