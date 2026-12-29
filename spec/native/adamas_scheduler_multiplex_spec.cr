require "../support/hosted_cleanup"

describe "listen across scheduled sources" do
  {"debug", "release"}.each do |mode|
    it "dispatches channels, tasks, timers and I/O without heap traffic in #{mode}" do
      path = File.join(__DIR__, "fixtures/hosted_scheduler")
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", File.read(File.join(path, "multiplex.adm")),
        File.read(File.join(path, "multiplex.c")), scheduler_selectors: [] of Int32,
        replay: true, compare_native: true, interposer: File.join(path, "heap_observe.c"))
    end
  end

  it "matches a discrete timeline for all 1,000 arrival triples across eight sources" do
    source = <<-ADM
      fun arbitration(a : BorrowedInt32, b : BorrowedInt32, c : BorrowedInt32) : Int32 no alloc
        scope do
          events = Channel(Int32).new(2)
          events.send(1)
          events.send(2)
          events.close
          job = spawn do
            3
          end
          joined = job.join
          order = 0
          listen do
            on receive(events) do |n|
              order = order * 8 + n
              if n == 1
                sleep_ms(3)
              end
            end
            on completed(job) do |result|
              match result
              when ok(n) then order = order * 8 + n
              when cancelled then return -1
              end
            end
            on readable(a) do
              order = order * 8 + a.await_bytes(1)
            end
            on after_ms(7) do
              break
            end
            on readable(b) do
              order = order * 8 + b.await_bytes(1)
            end
            on readable(c) do
              order = order * 8 + c.await_bytes(1)
            end
            on every_ms(2) do
              order = order * 8 + 7
            end
            on idle_ms(1) do
              order = order * 8
            end
          end
          order + joined - 3
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      #include <stdio.h>

      /* Encode each handler as an octal digit. The first channel delivery
         sleeps until 3 ms, so the second message, the joined job and the
         delayed 2 ms tick all compete with any input already present.
         Lay out the remaining events by time, independently of poll. */
      static int check(int a, int b, int c) {
          struct arbitration_replay_plan p = {0};
          struct arbitration_replay_result out;
          const int arrival[] = {a, b, c};
          const int arm[] = {2, 4, 5};
          int index[3];
          for (int t = 0; t <= 9; ++t)
              for (int i = 0; i < 3; ++i)
                  if (arrival[i] == t) {
                      index[i] = p.count;
                      p.events[p.count++] = (struct arbitration_replay_event){t, i, ARBITRATION_REPLAY_READ, i + 4};
                  }
          const int digit[] = {2, 3, 4, -1, 5, 6, 7, 0};
          int turn = 1, order = 1;
          uint64_t consumed = 0;
          for (int t = 3; t <= 7; ++t) {
              int due[8] = {t == 3, t == 3, 0, t == 7, 0, 0, t == 3 || t == 4 || t == 6, 0};
              for (int i = 0; i < 3; ++i)
                  due[arm[i]] = (arrival[i] < 3 ? 3 : arrival[i]) == t;
              /* Idle can only win at 5 ms, between the 4 and 6 ms ticks. */
              if (t == 5 && a != 5 && b != 5 && c != 5) order *= 8;
              int first = turn;
              for (int offset = 0; offset < 8; ++offset) {
                  int k = (first + offset) % 8;
                  if (!due[k]) continue;
                  if (k == 3) break;
                  if (digit[k] >= 4 && digit[k] <= 6)
                      consumed |= UINT64_C(1) << index[digit[k] - 4];
                  order = 8 * order + digit[k];
                  turn = (k + 1) % 8;
              }
          }
          if (arbitration_replay(&p, &out) || out.cleanup || out.value != order ||
              p.elapsed_ms != 7 || p.consumed != consumed || p.closed != 7) {
              fprintf(stderr, "arrivals %d %d %d: expected %o, got %o\\n", a, b, c, (unsigned)order, (unsigned)out.value);
              return 1;
          }
          return 0;
      }

      int main(void) {
          for (int i = 0; i < 1000; ++i)
              if (check(i / 100, i / 10 % 10, i % 10)) return 1;
          return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end

  it "coalesces skipped periods, preserves phase and restarts only the idle clock" do
    source = <<-ADM
      fun periodic(ms : Int32) : Int32 no alloc
        result = 0
        listen do
          on idle_ms(2) do
            result = result * 10 + 1
          end
          on every_ms(ms) do
            result = result * 10 + 2
            if result == 12
              ms = 77
              sleep_ms(7)
            end
          end
          on after_ms(10) do
            result = result * 10 + 3
          end
          on after_ms(13) do
            break
          end
        end
        result
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct periodic_replay_plan p = {0};
          struct periodic_replay_result out;
          /* Idle at 2, every at 3, after at 10, one late tick at 10,
             then the tick at 12 wins the tie against idle. */
          if (periodic_replay(3, &p, &out) || p.elapsed_ms != 13 || out.value != 12322) return 1;
          for (int ms = -1; ms <= 0; ++ms)
              if (periodic_replay(ms, &p, &out) != PERIODIC_REPLAY_INVALID || p.elapsed_ms) return 2;
          return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end

  it "rotates over simultaneous readiness on two descriptors and a timer without consuming bytes" do
    source = <<-ADM
      fun readiness(a : BorrowedInt32, b : BorrowedInt32) : Int32 no alloc
        seen = 0
        listen do
          on idle_ms(5) do
            return -1
          end
          on after_ms(5) do
            seen = seen * 10 + 1
          end
          on readable(a) do
            seen = seen * 10 + 2
            if seen > 1000
              break
            end
          end
          on readable(b) do
            seen = seen * 10 + 3
          end
        end
        seen * 100 + a.await_bytes(1) * 10 + b.await_bytes(1)
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct readiness_replay_plan p = {0};
          struct readiness_replay_result out;
          p.count = 2;
          p.events[0] = (struct readiness_replay_event){5, 1, READINESS_REPLAY_READ, 8};
          p.events[1] = (struct readiness_replay_event){5, 0, READINESS_REPLAY_READ, 7};
          return readiness_replay(&p, &out) || out.value != 123278 || p.elapsed_ms != 5 ||
                 p.consumed != 3 || p.closed != 3 || out.cleanup;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end
end

describe "listen readiness and retirement" do
  it "watches a pipe without a transfer syscall or a hidden read" do
    source = <<-ADM
      fun watch_only(fd : BorrowedInt32) : Int32 no alloc
        listen do
          on readable(fd) do
            break
          end
        end
        42
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      #include <fcntl.h>
      #include <unistd.h>
      int main(void) {
          int p[2];
          if (pipe(p) || fcntl(p[0], F_SETFL, O_NONBLOCK) || fcntl(p[1], F_SETFL, O_NONBLOCK)) return 1;
          int32_t slot = p[1];
          struct watch_only_result out;
          if (watch_only(&slot, &out) != WATCH_ONLY_INVALID || slot != p[1]) return 2;
          int reader = dup(p[0]);
          if (reader < 0 || write(p[1], "A", 1) != 1) return 3;
          slot = p[0];
          if (watch_only(&slot, &out) || slot != -1 || out.value != 42 || out.cleanup) return 4;
          char byte;
          if (read(reader, &byte, 1) != 1 || byte != 'A') return 5;
          return close(reader) || close(p[1]);
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client, scheduler_selectors: [362, 369, 399, 406, 417])
  end

  it "parks 126 directions in 16 listeners with a full root frame" do
    names = Array.new(63) { |i| "fd#{i}" }
    signature = ->(slots : Array(String)) { slots.map { |s| "#{s} : BorrowedInt32" }.join(", ") }
    watches = ->(slots : Array(String)) {
      slots.map do |s|
        "on readable(#{s}) do\n break\n end\n on writable(#{s}) do\n break\n end"
      end.join("\n")
    }
    launches = names.first(60).each_slice(4).map { |group| "spawn watch_four(#{group.join(", ")})" }.join("\n")
    source = <<-ADM
      def watch_four(#{signature.call(names.first(4))}) : Int32 no alloc
        listen do
          #{watches.call(names.first(4))}
        end
        1
      end
      fun watch_many(#{signature.call(names)}) : Int32 no alloc
        scope do
          #{launches}
          listen do
            #{watches.call(names.last(3))}
          end
          42
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct watch_many_replay_plan p = {0};
          struct watch_many_replay_result out;
          p.count = 16;
          for (int i = 0; i < 16; ++i)
              p.events[i] = (struct watch_many_replay_event){2, 4*i + (i == 15 ? 2 : 3),
                  i % 2 ? WATCH_MANY_REPLAY_READ : WATCH_MANY_REPLAY_WRITE, i};
          return watch_many_replay(&p, &out) || out.cleanup || out.value != 42 ||
                 p.elapsed_ms != 2 || p.consumed || p.closed != ((UINT64_C(1) << 63) - 1);
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
    # Keep both directions blocked on every socket until the peer writes.
    # This exercises the maximum registration and event-buffer shape on Darwin.
    native = <<-C
      #define _DARWIN_C_SOURCE
      #include "scalar_export.h"
      #include <errno.h>
      #include <fcntl.h>
      #include <pthread.h>
      #include <sys/socket.h>
      #include <unistd.h>
      static int pair[63][2];
      static void *wake(void *unused) {
          (void)unused;
          usleep(100000);
          /* Wake one arm per listener. Its other slots may close immediately. */
          for (int i = 0; i < 63; i += 4) {
              if (write(pair[i][1], "x", 1) != 1) _exit(6);
          }
          return NULL;
      }
      int main(void) {
          int32_t slots[63];
          int size = 4096;
          char fill[8192] = {0};
          pthread_t peer;
          alarm(10);
          for (int i = 0; i < 63; ++i) {
              if (socketpair(AF_UNIX, SOCK_STREAM, 0, pair[i])) return 1;
              slots[i] = pair[i][0];
              if (fcntl(slots[i], F_SETFL, O_NONBLOCK) ||
                  setsockopt(slots[i], SOL_SOCKET, SO_SNDBUF, &size, sizeof size)) return 2;
              while (write(slots[i], fill, sizeof fill) > 0) {}
              if (errno != EAGAIN) return 3;
          }
          if (pthread_create(&peer, NULL, wake, NULL)) return 4;
          struct watch_many_profile_result out;
          int rc = watch_many_profile(#{names.each_index.map { |i| "&slots[#{i}]" }.join(", ")}, &out);
          if (pthread_join(peer, NULL) || rc || out.cleanup || out.value != 42) return 5;
          if (out.metrics.reactor_creates != 1 || out.metrics.reactor_closes != 1 ||
              out.metrics.reactor_updates != 252 || out.metrics.reactor_fallbacks ||
              !out.metrics.reactor_waits || out.metrics.reactor_events < 16) return 7;
          for (int i = 0; i < 63; ++i)
              if (slots[i] != -1 || close(pair[i][1])) return 8;
          return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, native,
      scheduler_selectors: [362, 369, 399, 406, 417], profile: true)
    over = source.sub("fun watch_many(", "fun watch_many(extra : Int32, ")
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(over, "64 scalar frame slots")
  end

  it "keeps EOF readable and watches both directions of one slot" do
    source = <<-ADM
      fun duplex_events(fd : BorrowedInt32) : Int32 no alloc
        result = 0
        listen do
          on readable(fd) do
            if fd.await_bytes(1) != -1
              return -1
            end
            result = result * 10 + 1
            if result > 100
              break
            end
          end
          on writable(fd) do
            result = result * 10 + 2
          end
        end
        result
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct duplex_events_replay_plan p = {0};
          struct duplex_events_replay_result out;
          p.count = 2;
          p.events[0] = (struct duplex_events_replay_event){7, 0, DUPLEX_EVENTS_REPLAY_WRITE, 0};
          p.events[1] = (struct duplex_events_replay_event){7, 0, DUPLEX_EVENTS_REPLAY_EOF, 0};
          return duplex_events_replay(&p, &out) || out.value != 121 || p.elapsed_ms != 7 ||
                 p.consumed != 2 || p.closed != 1 || out.cleanup;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("debug", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end

  it "cancels a parked listener without consuming its future input or leaving a timer" do
    source = <<-ADM
      fun cancelled_listener(fd : BorrowedInt32) : Int32 no alloc
        scope do
          events = Channel(Int32).new
          child = spawn do
            listen do
              on readable(fd) do
                return fd.await_bytes(1)
              end
              on after_ms(50) do
                return -1
              end
              on receive(events) do |value|
                return value
              end
            end
            0
          end
          sleep_ms(2)
          child.cancel
          if events.send_for(1, 0)
            return -2
          end
          42
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct cancelled_listener_replay_plan p = {0};
          struct cancelled_listener_replay_result out;
          p.count = 1;
          p.events[0] = (struct cancelled_listener_replay_event){3, 0, CANCELLED_LISTENER_REPLAY_READ, 8};
          return cancelled_listener_replay(&p, &out) || out.value != 42 || p.elapsed_ms != 2 ||
                 p.consumed || p.closed != 1 || out.cleanup;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end

  it "does not observe a losing task failure when an earlier handler breaks" do
    source = <<-ADM
      def bad() : Int32 fails Int32
        fail => 11
      end
      fun unread_failure() : Int32 no alloc
        scope do
          job = spawn bad()
          events = Channel(Int32).new(1)
          events.send(1)
          sleep_ms(1)
          listen do
            on receive(events) do |_|
              break
            end
            on completed(job) do |_|
              return -1
            end
          end
          42
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct unread_failure_replay_plan p = {0};
          struct unread_failure_replay_result out;
          return unread_failure_replay(&p, &out) != UNREAD_FAILURE_REPLAY_INVALID ||
                 out.detail != 1 || out.value || p.elapsed_ms != 1;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end
end

describe "listen source validation" do
  program = <<-ADM
    fun listen_inputs(fd : BorrowedInt32) : Int32 no alloc
      scope do
        events = Channel(Int32).new(1)
        job = spawn do
          42
        end
        listen do
          on receive(events) do |n|
            break
          end
          on completed(job) do |result|
            break
          end
          on readable(fd) do
            break
          end
          on after_ms(5) do
            break
          end
        end
        0
      end
    end
    ADM

  {
    {"listen do", "listen do |param|", "no block parameters"},
    {"receive(events)", "receive(42)", "requires a channel"},
    {"receive(events)", "events.receive", "parenthesized argument"},
    {"receive(events)", "unknown(events)", "unknown listen source"},
    {"receive(events) do |n|", "receive(events) do", "parameter count"},
    {"completed(job)", "completed(events)", "task or completion cursor"},
    {"completed(job)", "completed(Task.as_completed(job))", "named completion cursor"},
    {"completed(job) do |result|", "completed(job) do |i, result|", "parameter count"},
    {"readable(fd)", "writable(events)", "requires a descriptor"},
    {"readable(fd) do", "readable(fd) do |n|", "parameter count"},
    {"after_ms(5)", "after_ms(-1)", "positive interval"},
    {"after_ms(5)", "every_ms(0)", "positive interval"},
    {"after_ms(5)", "every_ms(true)", "expected Int32"},
    {"after_ms(5)", "after_ms(2, 3)", "parenthesized argument"},
    {"after_ms(5)", "idle_ms(3) do\n break\n end\n on idle_ms(1)", "duplicate idle_ms"},
    {"listen do", "listen do\n" + "on after_ms(1) do\n break\n end\n" * 5, "1..8 sources"},
    {"listen do", "reader = spawn do\n fd.await_bytes(1)\n end\n listen do", "moved descriptor"},
  }.each do |original, replacement, reason|
    it "rejects #{replacement.inspect} in place of #{original.inspect}" do
      source = program.sub(original, replacement)
      source.should_not eq(program)
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, reason)
    end
  end

  it "requires a live source in addition to idle_ms" do
    source = "fun orphan() : Int32 no alloc\n listen do\n on idle_ms(1) do\n break\n end\n end\n 0\nend"
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "another listen source")
  end

  {"receive(events)", "completed(job)", "readable(fd)", "after_ms(5)"}.each do |arm|
    it "checks the effect of #{arm} and its unreachable handler tail" do
      operand = program.sub(arm, arm.sub(/\(.+\)/, "(opaque())"))
      handler = program.sub(/#{Regex.escape(arm)} do[^\n]*\n\s*break/) { |s| s + "\n opaque()" }
      {operand, handler}.each do |source|
        source.should_not eq(program)
        AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "opaque", "NoAllocUnproven")
      end
    end
  end
end
