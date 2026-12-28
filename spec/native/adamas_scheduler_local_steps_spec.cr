require "../support/hosted_cleanup"

describe "native local scheduler turns" do
  {"debug", "release"}.each do |mode|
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
