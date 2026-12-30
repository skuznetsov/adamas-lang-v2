require "../support/hosted_cleanup"

describe "repeatable scheduler execution" do
  {"debug", "release"}.each do |mode|
    it "matches native pipe and channel outcomes and repeats the trace in #{mode}" do
      path = File.join(__DIR__, "fixtures/hosted_scheduler")
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", File.read(File.join(path, "timeline.adm")),
        File.read(File.join(path, "timeline.c")), scheduler_selectors: [] of Int32,
        replay: true, compare_native: true, interposer: File.join(path, "heap_observe.c"))
    end
  end

  it "jumps across wide deadlines and fails closed if a runnable task exhausts the trace" do
    source = <<-ADM
      fun clocks(delay : Int32) : Int32 no alloc
        if delay == 0
          while delay == 0
            yield_now()
          end
        end
        sleep_ms(delay)
        sleep_ms(delay)
        42
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        struct clocks_replay_plan p = {0};
        struct clocks_replay_result out;
        if (clocks_replay(0, &p, &out) != CLOCKS_REPLAY_LIMIT || p.elapsed_ms ||
            p.steps != CLOCKS_REPLAY_MAX_STEPS || out.detail != p.steps || out.value) return 1;
        if (clocks_replay(INT32_MAX, &p, &out) || out.value != 42 ||
            p.elapsed_ms != UINT64_C(4294967294) || !p.steps ||
            p.trace[p.steps - 1].at_ms != p.elapsed_ms) return 2;
        p.count = 1;
        return clocks_replay(1, &p, &out) != CLOCKS_REPLAY_INVALID || p.steps || p.elapsed_ms;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end

  it "expires a receiver before a reader can send at the same instant" do
    source = <<-ADM
      fun boundary(fd : BorrowedInt32) : Int32 no alloc
        scope do
          ch = Channel(Int32).new
          task = spawn do
            ch.send(fd.await_bytes(1))
            0
          end
          answer = ch.receive_for(5, -1)
          task.cancel
          answer
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        struct boundary_replay_plan p = {0};
        struct boundary_replay_result out;
        p.count = 1;
        for (int t = 0; t <= 10; ++t) {
          p.events[0] = (struct boundary_replay_event){t, 0, BOUNDARY_REPLAY_READ, 42};
          if (boundary_replay(&p, &out) || out.value != (t < 5 ? 42 : -1) ||
              p.consumed != (t <= 5) || p.closed != 1 || p.elapsed_ms != (uint64_t)(t < 5 ? t : 5))
            return t + 1;
        }
        return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end

  it "rejects a malformed script before dispatch and observes partial transfers" do
    source = <<-ADM
      fun script(input : BorrowedInt32, width : Int32, output : BorrowedInt32) : Int32 no alloc
        value = input.await_bytes(width)
        if value == -1
          return input.await_bytes(1)
        end
        output.await_write(value, width)
        value
      end
      ADM
    client = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/replay_edges.c"))
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end

  it "leaves a read fault pending after a positive buffered prefix" do
    source = <<-ADM
      fun prefix(input : BorrowedInt32) : Int32 no alloc
        bytes = StaticArray(UInt8, 4).uninitialized
        await input.read_into(bytes)
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      #include <errno.h>
      int main(void) {
        struct prefix_replay_plan p = {0};
        struct prefix_replay_result out;
        p.count = 2;
        p.events[0] = (struct prefix_replay_event){0, 0, PREFIX_REPLAY_READ, 41};
        p.events[1] = (struct prefix_replay_event){0, 0, PREFIX_REPLAY_READ_ERROR, EIO};
        if (prefix_replay(&p, &out) || out.value != 1 || out.detail || out.cleanup ||
            p.consumed != 1 || p.closed != 1) return 1;
        return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end

  it "consumes read and write faults only in their matching direction" do
    source = <<-ADM
      fun duplex(order : Int32, io : BorrowedInt32) : Int32 no alloc
        if order == 0
          value = io.await_bytes(1)
          io.await_write(value, 1)
        else
          io.await_write(41, 1)
          value = io.await_bytes(1)
        end
        0
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      #include <errno.h>
      int main(void) {
        struct duplex_replay_plan p = {0};
        struct duplex_replay_result out;
        p.count = 2;
        p.events[0] = (struct duplex_replay_event){0, 0, DUPLEX_REPLAY_WRITE_ERROR, 512};
        p.events[1] = (struct duplex_replay_event){0, 0, DUPLEX_REPLAY_READ, 41};
        if (duplex_replay(0, &p, &out) != DUPLEX_REPLAY_IO || out.detail != 512 ||
            p.consumed != 3 || p.closed != 1) return 1;
        p.events[0] = (struct duplex_replay_event){0, 0, DUPLEX_REPLAY_READ_ERROR, EIO};
        p.events[1] = (struct duplex_replay_event){0, 0, DUPLEX_REPLAY_WRITE, 41};
        if (duplex_replay(1, &p, &out) != DUPLEX_REPLAY_IO || out.detail != EIO ||
            p.consumed != 3 || p.closed != 1) return 2;
        return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end

  {"fun ordinary() : Int32 no alloc\n 42\nend", "sleep_ms(1)\n42",
   "fun native_only() : Int32\n sleep_ms(1)\n 42\nend",
   "def helper() : Int32 fails Int32 no alloc\n 1\nend\nfun unmarked() : Int32\n sleep_ms(2)\n 42\nend"}.each do |source|
    it "refuses replay outside a named scheduled no alloc export for #{source.lines.first}" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("replay-admission") do |dir|
        root = File.join(dir, "main.adm")
        File.write(root, source + "\n")
        snapshot = AdamasV2::SpecSupport::HostedCleanup.session(dir).run(root_path: root)
        snapshot.readiness.ready_for_semantic_phase?.should be_true
        compiler = AdamasV2::NativeSliceCompiler.new(AdamasV2::SpecSupport.toolchain_manifest_path, scheduler_replay: true)
        result = compiler.compile(snapshot, File.join(dir, "out"), AdamasV2::PinnedCrystalProfileLock::TARGET, "debug")
        result.success?.should be_false
        result.diagnostic.not_nil!.message.should contain("scheduler replay")
        Dir.children(dir).should eq(["main.adm"])
      end
    end
  end
end
