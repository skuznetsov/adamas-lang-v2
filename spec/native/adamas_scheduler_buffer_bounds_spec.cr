require "../support/hosted_cleanup"

describe "task-local read buffers" do
  source = <<-ADM
    fun read_probe(feed : BorrowedInt32, i : Int32) : Int32 no alloc
      buffer = StaticArray(UInt8, 4096).uninitialized
      count = await feed.read_into(buffer)
      count + buffer[i]
    end
    ADM

  {
    {"4096", "0", "1..4096 bytes"},
    {"4096", "4097", "1..4096 bytes"},
    {"count =", "other = StaticArray(UInt8, 1).uninitialized\n count =", "one read buffer"},
    {"count =", "copy = buffer\n count =", "cannot be copied"},
    {"count =", "same = buffer == buffer\n count =", "cannot be copied"},
    {"count =", "pair = {buffer, 1}\n count =", "cannot be copied"},
    {"count =", "buffer\n count =", "cannot be copied"},
    {"count =", "buffer = 7\n count =", "stable, copyable"},
    {"count =", "ch = Channel(Int32).new\n ch.send(buffer)\n count =", "cannot be copied"},
    {"count =", "job = spawn do\n buffer[0]\n end\n count =", "cannot be captured"},
    {"count =", "job = spawn do\n await feed.read_into(buffer)\n end\n count =", "cannot be captured"},
    {"count =", "job = spawn do\n feed.await_bytes(1)\n end\n count =", "moved descriptor"},
    {"read_into(buffer)", "read_into(buffer, i)", "one task-local byte buffer"},
    {"read_into(buffer)", "read_into(i)", "one task-local byte buffer"},
    {"feed.read_into", "i.read_into", "requires a descriptor"},
    {"buffer[i]", "buffer[true]", "expected Int32"},
    {"count + buffer[i]", "buffer", "cannot be copied"},
  }.each do |from, to, diagnostic|
    it "rejects #{to.lines.first} at the buffer boundary" do
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source.sub(from, to), diagnostic)
    end
  end

  it "refuses a different element type or a block read without await" do
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source.sub("UInt8", "Int32"),
      "unverified expression", "NoAllocUnproven")
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source.sub("await feed.", "feed."),
      "cannot prove no alloc", "NoAllocUnproven")
  end

  it "leaves the final scalar slot for the read result and still rejects a 65th word" do
    locals = (0...62).map { |i| "v#{i} = #{i}" }.join("\n")
    program = <<-ADM
      fun tight(socket : BorrowedInt32) : Int32 no alloc
        #{locals}
        buffer = StaticArray(UInt8, 4096).uninitialized
        await socket.read_into(buffer)
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        struct tight_replay_plan p = {0};
        struct tight_replay_result out;
        p.count = 1;
        p.events[0] = (struct tight_replay_event){0, 0, TIGHT_REPLAY_READ, 255};
        return tight_replay(&p, &out) || out.value != 1 || out.detail || out.cleanup ||
               p.consumed != 1 || p.closed != 1;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", program, client,
      scheduler_selectors: [] of Int32, replay: true)
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(
      program.sub("buffer =", "extra = 0\n  buffer ="), "exceeds 64 scalar frame slots")
  end

  it "checks every byte across the 4096-byte boundary on a nonblocking stream" do
    program = <<-ADM
      fun blocks(socket : BorrowedInt32) : Int32 no alloc
        buffer = StaticArray(UInt8, 4096).uninitialized
        expected = 0
        consumed = 0
        while true
          n = await socket.read_into(buffer)
          if n == 0
            break
          end
          if n > 4096
            return -1
          end
          i = 0
          while i < n
            if buffer[i] != expected
              return -2
            end
            expected += 1
            if expected == 256
              expected = 0
            end
            i += 1
          end
          consumed += n
        end
        consumed
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      #include <fcntl.h>
      #include <sys/socket.h>
      #include <unistd.h>
      int main(void) {
        struct blocks_result out;
        int p[2];
        unsigned char bytes[4097];
        for (int i = 0; i < 4097; ++i) bytes[i] = (unsigned char)i;
        if (socketpair(AF_UNIX, SOCK_STREAM, 0, p) || fcntl(p[0], F_SETFL, O_NONBLOCK) ||
            write(p[1], bytes, sizeof(bytes)) != 4097 || close(p[1])) return 1;
        int32_t slot = p[0];
        return blocks(&slot, &out) || slot != -1 || out.value != 4097 || out.detail || out.cleanup;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", program, client,
      scheduler_selectors: [362, 363, 396, 399, 406, 417])
  end

  it "rejects reads before initialization, stale tails, and negative or EOF indices" do
    program = <<-ADM
      fun prefixes(feed : BorrowedInt32, reads : Int32, index : Int32) : Int32 no alloc
        buffer = StaticArray(UInt8, 3).uninitialized
        i = 0
        count = 0
        while i < reads
          count = await feed.read_into(buffer)
          i += 1
        end
        count * 256 + buffer[index]
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        struct prefixes_replay_plan p = {0};
        struct prefixes_replay_result out;
        p.count = 5;
        for (int i = 0; i < 4; ++i)
          p.events[i] = (struct prefixes_replay_event){0, 0, PREFIXES_REPLAY_READ, 252 + i};
        p.events[4] = (struct prefixes_replay_event){0, 0, PREFIXES_REPLAY_EOF, 0};
        for (int reads = 0; reads <= 4; ++reads) {
          int count = reads == 1 ? 3 : reads == 2 ? 1 : 0;
          for (int i = -1; i <= 3; ++i) {
            int rc = prefixes_replay(reads, i, &p, &out);
            if (p.consumed != (reads == 0 ? 0 : reads == 1 ? 7 : reads == 2 ? 15 : 31) ||
                p.closed != 1 || out.cleanup) return 1;
            if (i >= 0 && i < count) {
              if (rc || out.detail || out.value != count * 256 + (reads == 1 ? 252 + i : 255)) return 2;
            } else if (rc != PREFIXES_REPLAY_INVALID || out.detail != i || out.value) return 3;
          }
        }
        return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", program, client,
      scheduler_selectors: [] of Int32, replay: true)
  end

  it "sums high bytes and reports the signed prefix fault with a live peer" do
    program = <<-ADM
      fun scan_prefix(feed : BorrowedInt32, start : Int32, limit : Int32) : Int32 no alloc
        buffer = StaticArray(UInt8, 256).uninitialized
        count = await feed.read_into(buffer)
        scope do
          peer = spawn do
            j = 0
            while j < 600
              j += 1
            end
            j
          end
          i = start
          sum = 0
          while i < limit
            byte = buffer[i]
            sum += byte
            i += 1
          end
          sum + count + peer.join
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      #include <fcntl.h>
      #include <unistd.h>
      int main(void) {
        unsigned char bytes[128];
        for (int i = 0; i < 128; ++i) bytes[i] = 128 + i;
        for (int n = 0; n <= 128; ++n) for (int mode = 0; mode < 5; ++mode) {
          int p[2];
          if (pipe(p) || fcntl(p[0], F_SETFL, O_NONBLOCK) ||
              write(p[1], bytes, n) != n || close(p[1])) return 1;
          int32_t fd = p[0], start = mode == 2 || mode == 4 ? -1 : mode == 3 ? 1 : 0;
          int32_t limit = mode == 4 ? -1 : mode == 3 ? n / 2 : n + (mode == 1);
          struct scan_prefix_profile_result out;
          int rc = scan_prefix_profile(&fd, start, limit, &out);
          if (fd != -1 || out.cleanup) return 2;
          if (!mode) {
            if (rc || out.detail || out.value != 600 + n + n * (255 + n) / 2) return 3;
            if (n >= 96 && out.metrics.max_quantum != 256) return 4;
          } else if (mode >= 3) {
            int32_t expected = 600 + n;
            for (int i = start; i < limit; ++i) expected += bytes[i];
            if (rc || out.detail || out.value != expected) return 6;
          } else if (rc != SCAN_PREFIX_PROFILE_INVALID || out.value ||
                     out.detail != (mode == 1 ? n : -1)) return 5;
        }
        return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", program, client,
      scheduler_selectors: [362, 363, 396, 399, 406, 417], profile: true)
  end

  it "shares the last word with FIFO admission in either reservation order" do
    program = <<-ADM
      fun pool_edge(feed : BorrowedInt32, before : Int32, after : Int32) : Int32 no alloc
        i = 0
        while i < before
          q = Channel(StaticArray(Int32, 16)).new(64)
          i += 1
        end
        buffer = StaticArray(UInt8, 4096).uninitialized
        count = await feed.read_into(buffer)
        extra = Channel(Int32).new(after)
        count + buffer[0]
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        struct pool_edge_replay_plan p = {0};
        struct pool_edge_replay_result out;
        p.count = 1;
        p.events[0] = (struct pool_edge_replay_event){0, 0, POOL_EDGE_REPLAY_READ, 41};
        if (pool_edge_replay(3, 0, &p, &out) || out.value != 42 || p.closed != 1) return 1;
        if (pool_edge_replay(3, 1, &p, &out) != POOL_EDGE_REPLAY_LIMIT ||
            out.detail != 1 || p.consumed != 1 || p.closed != 1) return 2;
        if (pool_edge_replay(4, 0, &p, &out) != POOL_EDGE_REPLAY_LIMIT ||
            out.detail != 1024 || p.consumed || p.closed != 1) return 3;
        return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", program, client,
      scheduler_selectors: [] of Int32, replay: true)
  end

  it "compacts live data and a parked reader when its older sibling is cancelled" do
    program = <<-ADM
      fun relocating(a : BorrowedInt32, b : BorrowedInt32, c : BorrowedInt32) : Int32 no alloc
        scope do
          started = Channel(Int32).new
          gate = Channel(Int32).new
          old = spawn do
            buffer = StaticArray(UInt8, 5).uninitialized
            started.send(1)
            await a.read_into(buffer)
          end
          started.receive
          live = spawn do
            cache = StaticArray(UInt8, 257).uninitialized
            n = await b.read_into(cache)
            started.send(n)
            gate.receive
            cache[0] * 256 + cache[1]
          end
          started.receive
          pending = spawn do
            bytes = StaticArray(UInt8, 4096).uninitialized
            started.send(1)
            n = await c.read_into(bytes)
            bytes[n - 1]
          end
          started.receive
          yield_now()
          yield_now()
          old.cancel
          gate.send(1)
          (await live) + await pending
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        struct relocating_replay_plan p = {0};
        struct relocating_replay_result out;
        p.count = 4;
        p.events[0] = (struct relocating_replay_event){0, 1, RELOCATING_REPLAY_READ, 4};
        p.events[1] = (struct relocating_replay_event){0, 1, RELOCATING_REPLAY_READ, 250};
        p.events[2] = (struct relocating_replay_event){5, 0, RELOCATING_REPLAY_READ, 9};
        p.events[3] = (struct relocating_replay_event){8, 2, RELOCATING_REPLAY_READ, 99};
        return relocating_replay(&p, &out) || out.value != 1373 || out.cleanup ||
               p.consumed != 11 || p.closed != 7 || p.elapsed_ms != 8;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", program, client,
      scheduler_selectors: [] of Int32, replay: true)
  end

  it "recycles a full buffer and a task slot across 96 scopes while retaining a sibling prefix" do
    program = <<-ADM
      fun recycling(feed : BorrowedInt32) : Int32 no alloc
        head = feed.await_bytes(1)
        cache = StaticArray(UInt8, 4096).uninitialized
        n = await feed.read_into(cache)
        rounds = 0
        while rounds < 96
          scope do
            gate = Channel(Int32).new
            park = Channel(Int32).new
            worker = spawn do
              scratch = StaticArray(UInt8, 4096).uninitialized
              gate.send(1)
              park.receive
            end
            rounds += gate.receive
            worker.cancel
          end
        end
        head + cache[n - 1] + rounds
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      #include <fcntl.h>
      #include <unistd.h>
      int main(void) {
        struct recycling_result out;
        int p[2];
        unsigned char bytes[] = {42, 32, 255};
        if (pipe(p) || fcntl(p[0], F_SETFL, O_NONBLOCK) ||
            write(p[1], bytes, sizeof(bytes)) != 3 || close(p[1])) return 1;
        int32_t slot = p[0];
        return recycling(&slot, &out) || slot != -1 || out.value != 393 || out.detail || out.cleanup;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", program, client,
      scheduler_selectors: [362, 363, 396, 399, 406, 417])
  end

  it "resets the visible prefix when a loop re-enters the declaration" do
    program = <<-ADM
      fun reenter(feed : BorrowedInt32) : Int32 no alloc
        n = 0
        while true
          cache = StaticArray(UInt8, 4096).uninitialized
          if n > 0
            return cache[0]
          end
          n = await feed.read_into(cache)
        end
        0
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        struct reenter_replay_plan p = {0};
        struct reenter_replay_result out;
        p.count = 1;
        p.events[0] = (struct reenter_replay_event){0, 0, REENTER_REPLAY_READ, 99};
        return reenter_replay(&p, &out) != REENTER_REPLAY_INVALID || out.value ||
               out.detail || out.cleanup || p.consumed != 1 || p.closed != 1;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", program, client,
      scheduler_selectors: [] of Int32, replay: true)
  end
end
