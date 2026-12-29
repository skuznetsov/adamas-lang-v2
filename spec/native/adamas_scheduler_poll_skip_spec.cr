require "../support/hosted_cleanup"

describe "scheduler I/O wait tracking" do
  {"debug", "release"}.each do |mode|
    it "keeps timer blocking with zero watch scans and rotates ready listener sources in #{mode}" do
      source = <<-ADM
        fun poll_skip(mode : Int32, delay : Int32, a : BorrowedInt32, b : BorrowedInt32) : Int32 no alloc
          if mode == 0
            sleep_ms(delay)
            return 42
          end

          events = Channel(Int32).new(1)
          events.send(1)
          order = 0
          listen do
            on receive(events) do |value|
              order = order * 10 + value
            end
            on readable(a) do
              if a.await_bytes(1) != 65
                return -1
              end
              order = order * 10 + 2
            end
            on readable(b) do
              if b.await_bytes(1) != 66
                return -2
              end
              order = order * 10 + 3
              break
            end
          end
          order
        end
        ADM

      client = <<-C
        #include "scalar_export.h"
        #include <fcntl.h>
        #include <unistd.h>

        static int make_pipe(int pair[2]) {
            if (pipe(pair) != 0) return 0;
            return fcntl(pair[0], F_SETFL, O_NONBLOCK) == 0 &&
                   fcntl(pair[1], F_SETFL, O_NONBLOCK) == 0;
        }

        static int run_case(int mode, int delay,
                            struct poll_skip_profile_result *out) {
            int a_pipe[2], b_pipe[2];
            if (!make_pipe(a_pipe) || !make_pipe(b_pipe)) return 1;
            if (mode && (write(a_pipe[1], "A", 1) != 1 ||
                          write(b_pipe[1], "B", 1) != 1)) return 2;

            int32_t a = a_pipe[0], b = b_pipe[0];
            int status = poll_skip_profile(mode, delay, &a, &b, out);
            int failed = status != POLL_SKIP_PROFILE_OK || a != -1 || b != -1;
            close(a_pipe[1]);
            close(b_pipe[1]);
            return failed ? 3 : 0;
        }

        int main(void) {
            alarm(10);
            struct poll_skip_profile_result out = {0};

            /* The export has readable listener arms, but this run waits only
               for its timer and must make a blocking poll with no slot scan. */
            if (run_case(0, 10, &out) || out.value != 42 ||
                !out.metrics.poll_calls || !out.metrics.blocking_polls || out.metrics.poll_slots)
                return 1;

            /* A queued channel event wins first. Both ready descriptors
               participate in the following listener turns. */
            if (run_case(1, 0, &out) || out.value != 123 ||
                !out.metrics.poll_calls || !out.metrics.poll_slots)
                return 2;
            return 0;
        }
        C

      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", source, client,
        scheduler_selectors: [362, 363, 396, 399, 406, 417, -4, -89], profile: true)
    end

    it "stops scanning after cancellation and reuses the reader slot in #{mode}" do
      source = <<-ADM
        fun retire(count : Int32, before : Int32, input : BorrowedInt32) : Int32 no alloc
          i = 0
          scope do
            started = Channel(Int32).new(1)
            parked = spawn do
              started.send(1)
              input.await_bytes(1)
            end
            started.receive
            j = 0
            while j < before
              j += 1
            end
            parked.cancel
            while i < count
              i += 1
              yield_now()
            end
          end

          value = 0
          scope do
            replacement = spawn do
              9
            end
            value = replacement.join
          end
          value + i
        end
        ADM

      client = <<-C
        #include "scalar_export.h"
        #include <fcntl.h>
        #include <unistd.h>

        static int run_case(int count, int before, struct retire_profile_result *out) {
            int pipe_fds[2];
            if (pipe(pipe_fds) != 0 ||
                fcntl(pipe_fds[0], F_SETFL, O_NONBLOCK) != 0 ||
                fcntl(pipe_fds[1], F_SETFL, O_NONBLOCK) != 0) return 1;
            int32_t input = pipe_fds[0];
            int status = retire_profile(count, before, &input, out);
            int failed = status != RETIRE_PROFILE_OK || input != -1;
            close(pipe_fds[1]);
            return failed ? 2 : 0;
        }

        int main(void) {
            alarm(10);
            struct retire_profile_result short_run = {0}, long_run = {0};
            if (run_case(2, 0, &short_run) || short_run.value != 11 ||
                short_run.metrics.cancelled != 1 || short_run.metrics.read_retries != 1 ||
                !short_run.metrics.poll_calls || short_run.metrics.poll_slots != 2 * short_run.metrics.poll_calls)
                return 1;
            if (run_case(40, 0, &long_run) || long_run.value != 49 ||
                long_run.metrics.poll_calls != short_run.metrics.poll_calls ||
                long_run.metrics.poll_slots != short_run.metrics.poll_slots ||
                long_run.metrics.fused_steps <= short_run.metrics.fused_steps)
                return 2;
            /* The reader stays parked throughout 160 private turns. The
               logical visits survive even when one sample covers a group. */
            if (run_case(2, 40, &long_run) || long_run.value != 11 ||
                long_run.metrics.cancelled != 1 || long_run.metrics.read_retries != 1 ||
                long_run.metrics.dispatches != short_run.metrics.dispatches + 160 ||
                long_run.metrics.enqueues != short_run.metrics.enqueues + 160 ||
                long_run.metrics.root_dispatches != short_run.metrics.root_dispatches + 160 ||
                long_run.metrics.blocking_polls || long_run.metrics.reactor_events ||
                long_run.metrics.reactor_waits != long_run.metrics.poll_calls ||
                long_run.metrics.poll_slots != 2 * long_run.metrics.poll_calls)
                return 3;
            uint64_t samples = long_run.metrics.poll_calls - short_run.metrics.poll_calls;
            if (samples != 10 || long_run.metrics.fused_steps != short_run.metrics.fused_steps + 160 - samples)
                return 4;
            uint64_t visits = 0;
            for (int i = 0; i < RETIRE_PROFILE_SITES; ++i)
                visits += long_run.metrics.site_hits[i];
            if (visits != long_run.metrics.dispatches) return 5;
            return 0;
        }
        C

      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", source, client,
        scheduler_selectors: [362, 363, 396, 399, 406, 417], profile: true)
    end

    it "keeps a second reader registered when its sibling is canceled in #{mode}" do
      source = <<-ADM
        fun sibling(a : BorrowedInt32, b : BorrowedInt32, sink : BorrowedInt32) : Int32 no alloc
          scope do
            started = Channel(Int32).new(2)
            cancelled = spawn do
              started.send(1)
              a.await_bytes(1)
            end
            retained = spawn do
              started.send(2)
              b.await_bytes(1)
            end
            started.receive
            started.receive
            cancelled.cancel
            sent = sink.await_write(7, 1)
            retained.join + sent
          end
        end
        ADM

      client = <<-C
        #include "scalar_export.h"
        #include <fcntl.h>
        #include <unistd.h>

        static int make_pipe(int pair[2]) {
            if (pipe(pair) != 0) return 0;
            return fcntl(pair[0], F_SETFL, O_NONBLOCK) == 0 &&
                   fcntl(pair[1], F_SETFL, O_NONBLOCK) == 0;
        }

        int main(void) {
            alarm(10);
            int a_pipe[2], b_pipe[2];
            if (!make_pipe(a_pipe) || !make_pipe(b_pipe)) return 1;
            int32_t a = a_pipe[0], b = b_pipe[0], sink = b_pipe[1];
            struct sibling_profile_result out = {0};
            int status = sibling_profile(&a, &b, &sink, &out);
            close(a_pipe[1]);
            if (status != SIBLING_PROFILE_OK || a != -1 || b != -1 || sink != -1 ||
                out.value != 8 || out.metrics.cancelled != 1 ||
                out.metrics.read_retries != 2 || out.metrics.read_bytes != 1 || out.metrics.write_bytes != 1 ||
                !out.metrics.poll_calls || !out.metrics.poll_slots)
                return 2;
            return 0;
        }
        C

      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", source, client,
        scheduler_selectors: [362, 363, 396, 397, 399, 406, 417], profile: true)
    end
  end

  it "keeps the last task slot armed across a partial read" do
    launches = "noop(1)\n" * 62
    source = <<-ADM
      async def noop(n : Int32) : Int32 no alloc
        n
      end

      fun high_bit(input : BorrowedInt32) : Int32 no alloc
        scope do
          #{launches}
          reader = spawn do
            input.await_bytes(2)
          end
          reader.join
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct high_bit_replay_plan p = {.count = 2, .events = {
              {2, 0, HIGH_BIT_REPLAY_READ, 10}, {5, 0, HIGH_BIT_REPLAY_READ, 11}
          }};
          struct high_bit_replay_result out;
          if (high_bit_replay(&p, &out) || out.value != 0x0a0b || out.detail || out.cleanup ||
              p.consumed != 3 || p.closed != 1 || p.elapsed_ms != 5) return 1;
          int started = 0, resumed = 0;
          for (int i = 0; i < p.steps; ++i) {
              if (p.trace[i].task != 63) continue;
              started |= p.trace[i].at_ms == 0;
              resumed |= p.trace[i].at_ms == 5;
          }
          return !started || !resumed;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end
end
