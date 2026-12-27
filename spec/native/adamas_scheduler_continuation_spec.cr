require "../support/hosted_cleanup"

describe "scoped task continuations" do
  {"debug", "release"}.each do |mode|
    it "runs nested callbacks before the slow sibling settles in #{mode}" do
      path = File.join(__DIR__, "fixtures/hosted_scheduler")
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", File.read(File.join(path, "continuations.adm")),
        File.read(File.join(path, "continuations.c")), scheduler_selectors: [] of Int32,
        replay: true, compare_native: true, interposer: File.join(path, "heap_observe.c"))
    end
  end

  it "chains three callbacks directly and joins only the final handle" do
    source = <<-ADM
      fun fluent() : Int32 no alloc
        scope do
          job = spawn do
            10
          end
          job.then { |x| x + 4 }.then { |y| y * 3 }.then { |z| z + 1 }.join
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        struct fluent_result out;
        return fluent(&out) || out.value != 43;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client, scheduler_selectors: [] of Int32)
  end

  it "starts nested work at its own I/O event across all 512 small arrival schedules" do
    source = <<-ADM
      fun incoming(trigger : BorrowedInt32, data : BorrowedInt32, other : BorrowedInt32) : Int32 no alloc
        scope do
          region = spawn do
            trigger.await_bytes(1)
          end
          sibling = spawn do
            other.await_bytes(1)
          end
          work = region.then do |id|
            scope do
              request = spawn do
                sleep_ms(3)
                data.await_bytes(1)
              end
              decoded = request.then do |byte|
                sleep_ms(2)
                id * 100 + byte
              end
              decoded.join
            end
          end
          sibling.join * 10000 + work.join
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      static int later(int a, int b) { return a > b ? a : b; }
      int main(void) {
        struct incoming_replay_plan p = {0};
        struct incoming_replay_result out;
        for (int code = 0; code < 512; ++code) {
          int at[] = {code & 7, (code >> 3) & 7, (code >> 6) & 7};
          p.count = 0;
          for (int t = 0; t < 8; ++t)
            for (int i = 0; i < 3; ++i)
              if (at[i] == t)
                p.events[p.count++] = (struct incoming_replay_event){t, i, INCOMING_REPLAY_READ, i + 1};
          int finish = later(at[2], later(at[0] + 3, at[1]) + 2);
          if (incoming_replay(&p, &out) || out.value != 30102 || out.cleanup ||
              p.elapsed_ms != (uint64_t)finish || p.closed != 7 || p.consumed != 7) return 1;
        }
        return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end

  it "forwards typed errors and cancellation without touching skipped callbacks' I/O" do
    source = <<-ADM
      enum ChainError
        Bad(stage : Int32, code : Int32)
      end

      def start(mode : Int32, gate : Channel(Int32)) : Int32 fails ChainError no alloc
        if mode >= 3
          gate.receive
        end
        if mode == 1
          fail => ChainError::Bad(1, 7)
        end
        10
      end

      def decode(mode : Int32, value : Int32) : Int32 fails ChainError no alloc
        if mode == 2
          fail => ChainError::Bad(2, value)
        end
        value
      end

      fun chain(mode : Int32, left : BorrowedInt32, right : BorrowedInt32) : Int32 no alloc
        scope do
          gate = Channel(Int32).new
          first = spawn start(mode, gate)
          if mode == 4
            first.cancel
          end
          last = first.then do |n|
            value = left.await_bytes(1)
            scope do
              parsed = spawn decode(mode, value)
              checked = try parsed.join
              n + checked
            end
          end.then do |n|
            n + right.await_bytes(1)
          end
          if mode == 3
            yield_now()
            first.cancel
          end
          rows = Task.all_settled(last)
          match rows[0]
          when ok(n) then n
          when ChainError::Bad(stage, code) then stage * 100 + code
          when cancelled then -1
          end
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        struct chain_replay_plan p = {0};
        struct chain_replay_result out;
        p.count = 2;
        p.events[0] = (struct chain_replay_event){2, 0, CHAIN_REPLAY_READ, 23};
        p.events[1] = (struct chain_replay_event){4, 1, CHAIN_REPLAY_READ, 9};
        int expected[] = {42, 107, 223, -1, -1};
        int consumed[] = {3, 0, 1, 0, 0};
        for (int mode = 0; mode < 5; ++mode) {
          if (chain_replay(mode, &p, &out) || out.value != expected[mode] || out.cleanup ||
              p.closed != 3 || p.consumed != (uint64_t)consumed[mode] ||
              p.elapsed_ms != (uint64_t)(mode == 0 ? 4 : mode == 2 ? 2 : 0)) return 1 + mode;
        }
        return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end

  it "snapshots captures, fans out twice and reuses slots without a batch collector" do
    source = <<-ADM
      fun chains() : Int32 no alloc
        total = 0
        i = 0
        while i < 80
          scope do
            base = 1
            gate = Channel(Int32).new
            first = spawn do
              gate.receive
            end
            left = first.then do |n|
              n + base
            end
            base = 9
            right = first.then do |n|
              n + base
            end
            gate.send(20)
            total += left.join + right.join
          end
          i += 1
        end
        total
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        struct chains_result out;
        return chains(&out) || out.value != 80 * 50;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("debug", "c", source, client, scheduler_selectors: [] of Int32)
  end

  it "keeps unobserved errors visible on the original or the forwarding task" do
    source = <<-ADM
      def blocked(gate : Channel(Int32)) : Int32 fails Int32
        fail => gate.receive
      end

      fun ignored(mode : Int32) : Int32 no alloc
        scope do
          gate = Channel(Int32).new
          original = spawn blocked(gate)
          forwarded = original.then do |n|
            n + 1
          end
          if mode == 1
            forwarded.cancel
          end
          gate.send(9)
          42
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        struct ignored_result out;
        if (ignored(0, &out) != IGNORED_INVALID || out.detail != 2 || out.value) return 1;
        if (ignored(1, &out) != IGNORED_INVALID || out.detail != 1 || out.value) return 2;
        return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client, scheduler_selectors: [] of Int32)
  end

  it "refuses dependencies outside the registering scope" do
    source = <<-ADM
      fun outer() : Int32 no alloc
        scope do
          a = spawn do
            42
          end
          scope do
            b = a.then do |value|
              value
            end
            b.join
          end
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        struct outer_result out;
        return outer(&out) != OUTER_INVALID || out.detail != 1 || out.value;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("debug", "c", source, client, scheduler_selectors: [] of Int32)
  end

  {
    {"a.then do\n 42\nend", "one named block parameter"},
    {"a.then do |x, y|\n x + y\nend", "one named block parameter"},
    {"a.then do |x|\n false\nend", "must produce Int32"},
    {"num.then do |x|\n x\nend", "requires a task receiver"},
  }.each do |body, reason|
    it "rejects #{body.inspect} before publication" do
      source = "scope do\n num = 1\n a = spawn do\n 1\n end\n b = #{body}\n b.join\nend"
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, reason)
    end
  end

  it "refuses propagation outside a continuation's error domain" do
    source = <<-ADM
      def fail_flag() : Int32 fails Bool
        fail => false
      end
      scope do
        a = spawn do
          1
        end
        b = a.then do |x|
          checked = spawn fail_flag()
          try checked.join
        end
        b.join
      end
      ADM
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "requires an enclosing fallible worker")
  end

  it "requires a scope and verifies even an unreachable callback" do
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(
      "a = spawn do\n 1\nend\nb = a.then do |x|\n x\nend\nb.join", "requires an enclosing task scope")
    source = <<-ADM
      fun checked() : Int32 no alloc
        scope do
          a = spawn do
            1
          end
          a.cancel
          b = a.then do |x|
            opaque(x)
          end
          0
        end
      end
      ADM
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "opaque", "NoAllocUnproven")
  end
end
