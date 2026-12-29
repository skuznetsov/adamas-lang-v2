require "../support/hosted_cleanup"

describe "native local scheduler turns" do
  {"debug", "release"}.each do |mode|
    it "adapts the quantum across two private loops without losing turns in #{mode}" do
      dir = File.join(__DIR__, "fixtures/hosted_scheduler")
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
        File.read(File.join(dir, "quantum.adm")), File.read(File.join(dir, "quantum.c")),
        scheduler_selectors: [] of Int32, profile: true,
        interposer: File.join(dir, "heap_observe.c"))
    end

    it "retains explicit yields and stops before the next assignment on overflow in #{mode}" do
      source = <<-ADM
        fun turns(value : Int32, limit : Int32) : Int32 no alloc
          yield_now()
          total = value
          i = 0
          while i < limit
            total += 1
            yield_now()
            i += 1
          end
          total
        end
        ADM
      client = <<-C
        #include "scalar_export.h"
        int main(void) {
          struct turns_profile_result out;
          if (turns_profile(INT32_MAX - 2, 2, &out) || out.value != INT32_MAX) return 1;
          /* One initial entry and one after each of the three yields. */
          if (out.metrics.dispatches != 20 || out.metrics.fused_steps != 16 ||
              out.metrics.enqueues != 20 || out.metrics.root_dispatches != 20) return 2;
          if (turns_profile(INT32_MAX - 2, 3, &out) != TURNS_PROFILE_OVERFLOW) return 3;
          if (out.value || out.metrics.completed || out.metrics.dispatches != 20) return 4;
          uint64_t visits = 0;
          for (int i = 0; i < TURNS_PROFILE_SITES; ++i)
            if (turns_profile_lines[i] == 7) visits += out.metrics.site_hits[i];
          return visits != 2;
        }
        C
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", source, client,
        scheduler_selectors: [] of Int32, profile: true)
    end

    it "preserves the FIFO boundary between cancellation and checked failure in #{mode}" do
      source = <<-ADM
        fun turns(value : Int32, limit : Int32) : Int32 no alloc
          scope do
            worker = spawn do
              j = 0
              while j < 3
                j += 1
              end
              value + j
            end
            i = 0
            while i < limit
              i += 1
            end
            worker.cancel
            42
          end
        end
        ADM
      client = <<-C
        #include "scalar_export.h"
        int main(void) {
          struct turns_profile_result out;
          /* One more parent iteration lets the child reach the overflow.
           * Running either task through its whole loop changes this pair. */
          if (turns_profile(INT32_MAX - 2, 2, &out) || out.value != 42) return 1;
          if (out.metrics.cancelled != 1 || out.metrics.completed != 1 ||
              out.metrics.dispatches != 29 || out.metrics.enqueues != 30 ||
              out.metrics.peak_ready != 2 || out.metrics.fused_steps != 24) return 2;
          if (turns_profile(INT32_MAX - 2, 3, &out) != TURNS_PROFILE_OVERFLOW) return 3;
          if (out.value || out.metrics.completed || out.metrics.cancelled ||
              out.metrics.dispatches != 32 || out.metrics.enqueues != 34) return 4;
          return 0;
        }
        C
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", source, client,
        scheduler_selectors: [] of Int32, profile: true)
    end
  end

  it "keeps short-circuit arms, loop budgets and an explicit yield on their original turns" do
    source = <<-ADM
      fun boundary(limit : Int32, seed : Int32) : Int32 no alloc
        scope do
          child = spawn do
            j = 0
            score = 0
            until j >= limit
              if j < limit || seed + 1 == 0
                score += 2
              end
              if j >= limit && seed + 1 == 0
                score += 50
              end
              j += 1
            end
            yield_now()
            score
          end
          i = 0
          while i < limit
            i += 1
          end
          child.join + i
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        /* Either skipped operand would overflow. The loop bodies cost
         * 11 worker and 4 parent turns per iteration, plus 15 fixed turns. */
        for (int n = 0; n <= 128; ++n) {
          struct boundary_profile_result out;
          if (boundary_profile(n, INT32_MAX, &out) || out.value != 3 * n || out.detail || out.cleanup) return 1;
          struct boundary_profile_counters *m = &out.metrics;
          if (m->dispatches != 15u * (n + 1) || m->root_dispatches != 10u + 4u * n) return 2;
          if (m->dispatches - m->fused_steps != 7 || m->completed != 2) return 3;
          if (n >= 121 && m->max_quantum != 256) return 4;
          uint64_t visits = 0;
          for (int i = 0; i < BOUNDARY_PROFILE_SITES; ++i) visits += m->site_hits[i];
          if (visits != m->dispatches) return 5;
        }
        return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, profile: true)
  end

  it "keeps overlapping tuple destinations and nested loop transfers coherent across lanes" do
    source = <<-ADM
      fun rotate(n : Int32) : Int32 no alloc
        scope do
          worker = spawn do
            pair = {3, 7}
            i = 0
            while i < n
              pair = {pair[1], pair[0]}
              i += 1
            end
            pair[0] * 10 + pair[1]
          end
          sum = 0
          outer = 0
          while outer < n
            inner = 0
            while inner < 3
              inner += 1
              if inner == 2
                next
              end
              sum += inner
            end
            outer += 1
          end
          sum + worker.join
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        for (int n = 0; n <= 128; ++n) {
          struct rotate_profile_result out;
          if (rotate_profile(n, &out) || out.value != 4*n + (n % 2 ? 73 : 37)) return 1;
          if (out.detail || out.cleanup || out.metrics.completed != 2) return 2;
          if (n >= 100 && out.metrics.max_quantum != 256) return 3;
        }
        return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, profile: true)
  end

  it "publishes the first FIFO error and discards failed trial counters" do
    source = <<-ADM
      fun precedence(feed : BorrowedInt32, seed : Int32, limit : Int32) : Int32 no alloc
        buffer = StaticArray(UInt8, 8).uninitialized
        count = await feed.read_into(buffer)
        scope do
          child = spawn do
            j = 0
            while j < 12
              j += 1
            end
            seed + j
          end
          i = 0
          while i < limit
            i += 1
          end
          bad = buffer[count]
          bad + child.join
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      #include <fcntl.h>
      #include <unistd.h>
      int main(void) {
        for (int n = 11; n <= 12; ++n) {
          int p[2];
          if (pipe(p) || fcntl(p[0], F_SETFL, O_NONBLOCK) ||
              write(p[1], "hi", 2) != 2 || close(p[1])) return 1;
          int32_t source = p[0];
          struct precedence_profile_result out;
          int status = precedence_profile(&source, INT32_MAX - 11, n, &out);
          if (source != -1 || out.value || out.cleanup || !out.metrics.quantum_batches) return 2;
          /* The first lane reaches overflow during a trial in both runs.
           * Only the second run reaches it before the parent's bad index. */
          if (n == 11) {
            if (status != PRECEDENCE_PROFILE_INVALID || out.detail != 2 ||
                out.metrics.dispatches != 102 || out.metrics.root_dispatches != 54) return 3;
          } else if (status != PRECEDENCE_PROFILE_OVERFLOW || out.detail ||
                     out.metrics.dispatches != 107 || out.metrics.root_dispatches != 56) return 4;
          uint64_t visits = 0;
          for (int i = 0; i < PRECEDENCE_PROFILE_SITES; ++i) visits += out.metrics.site_hits[i];
          if (visits != out.metrics.dispatches || out.metrics.enqueues != visits + 2) return 5;
        }
        return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [362, 369, 396, 399, 406, 417], profile: true)
  end

  it "keeps channel sends in FIFO turn order even when settlement uses input order" do
    source = <<-ADM
      fun ordering(limit : Int32) : Int32 no alloc
        scope do
          events = Channel(Int32).new(2)
          first = spawn do
            i = 0
            while i < limit
              i += 1
            end
            events.send(1)
            1
          end
          second = spawn do
            events.send(2)
            2
          end
          results = Task.all_settled({first, second})
          report = 0
          i = 0
          while i < results.size
            match results[i]
            when ok(value) then report = report * 10 + value
            when cancelled then return -1
            end
            i += 1
          end
          report = report * 10 + events.receive
          report * 10 + events.receive
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        struct ordering_result out;
        /* Results are [1, 2]. The shorter sender publishes first, [2, 1]. */
        return ordering(4, &out) || out.value != 1221;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client, scheduler_selectors: [] of Int32)
  end

  it "matches a wake and pop across ring wraps and defers to active watches and stale heads" do
    manifest = JSON.parse(File.read(AdamasV2::SpecSupport.toolchain_manifest_path))
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("local-steps") do |directory|
      executable = File.join(directory, "probe")
      args = manifest["link_arguments"].as_a.map(&.as_s.sub(/\A-fuse-ld=/, "--ld-path="))
      args += %w(-std=c11 -O2 -Wall -Wextra -Werror -Wno-unused-function)
      args += ["-I", File.expand_path("../../src/adamas_v2/native/scheduler", __DIR__),
               File.join(__DIR__, "fixtures/hosted_scheduler/local_steps.c"), "-o", executable]
      log = IO::Memory.new
      Process.run(manifest["tools"]["clang"]["path"].as_s, args, output: log, error: log).success?.should be_true, log.to_s
      Process.run(executable, output: log, error: log).success?.should be_true, log.to_s
    end
  end
end
