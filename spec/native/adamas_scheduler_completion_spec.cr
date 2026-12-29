require "../support/hosted_cleanup"

describe "completion-order task settlement" do
  {"debug", "release"}.each do |mode|
    it "delivers a typed error before the consumer releases a sibling in #{mode}" do
      path = File.join(__DIR__, "fixtures/hosted_scheduler")
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", File.read(File.join(path, "completions.adm")),
        File.read(File.join(path, "completions.c")), scheduler_selectors: [] of Int32,
        replay: true, compare_native: true, interposer: File.join(path, "heap_observe.c"))
    end
  end

  it "uses the first result to make the other real pipe readable in either order" do
    source = <<-ADM
      fun flow_pipe(left : BorrowedInt32, right : BorrowedInt32, release : BorrowedInt32) : Int32 no alloc
        scope do
          a = spawn do
            left.await_bytes(1)
          end
          b = spawn do
            right.await_bytes(1)
          end
          pending = Task.as_completed(a, b)
          first = pending.next
          match first.result
          when ok(n) then release.await_write(n + first.index, 1)
          when cancelled then return -1
          end
          second = pending.next
          match second.result
          when ok(n) then second.index * 100 + n
          when cancelled then -2
          end
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      #include <fcntl.h>
      #include <stdint.h>
      #include <unistd.h>
      static int nonblocking(int fd) {
          int flags = fcntl(fd, F_GETFL);
          return flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0;
      }
      int main(void) {
          alarm(10);
          for (int i = 0; i < 2; ++i) {
              int p[2][2];
              if (pipe(p[0]) || pipe(p[1])) return 1;
              /* Only the Adamas consumer can write the second byte. */
              int32_t left = p[0][0], right = p[1][0], release = p[1 - i][1];
              if (!nonblocking(left) || !nonblocking(right) || !nonblocking(release)) return 2;
              const unsigned char byte = 41;
              if (write(p[i][1], &byte, 1) != 1) return 3;
              struct flow_pipe_result out;
              if (flow_pipe(&left, &right, &release, &out) || out.value != (i ? 42 : 141) ||
                  out.detail || out.cleanup || left != -1 || right != -1 || release != -1) return 4;
              if (close(p[i][1])) return 5;
          }
          return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [362, 369, 396, 397, 399, 406, 417])
  end

  it "overlaps processing with the second read across all 64 small arrival schedules" do
    source = <<-ADM
      fun order(left : BorrowedInt32, right : BorrowedInt32) : Int32 no alloc
        scope do
          a = spawn do
            left.await_bytes(1)
          end
          b = spawn do
            right.await_bytes(1)
          end
          pending = Task.as_completed({b, a})
          first = pending.next
          sleep_ms(3)
          second = pending.next
          total = first.index * 1000 + second.index * 100
          match first.result
          when ok(n) then total += n * 10
          when cancelled then return -1
          end
          match second.result
          when ok(n) then total += n
          when cancelled then return -2
          end
          total
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct order_replay_plan p = {0};
          struct order_replay_result out;
          for (int code = 0; code < 64; ++code) {
              int at[] = {code & 7, code >> 3};
              p.count = 0;
              for (int t = 0; t < 8; ++t)
                  for (int i = 0; i < 2; ++i)
                      if (at[i] == t)
                          p.events[p.count++] = (struct order_replay_event){t, i, ORDER_REPLAY_READ, i + 1};
              /* Equal arrivals dispatch the left worker first. The input list is reversed. */
              int first = at[0] <= at[1] ? 0 : 1;
              int finish = at[first] + 3;
              if (at[1 - first] > finish) finish = at[1 - first];
              if (order_replay(&p, &out) || out.value != (first ? 121 : 1012) || out.cleanup ||
                  p.elapsed_ms != (uint64_t)finish || p.closed != 3 || p.consumed != 3) return 1;
          }
          return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client, scheduler_selectors: [] of Int32, replay: true)
  end

  it "wakes for cancellation beyond the first eight positions while all other tasks wait" do
    source = <<-ADM
      fun parked() : Int32 no alloc
        scope do
          gate = Channel(Int32).new
          stop = Channel(Int32).new
          slow = spawn do
            gate.receive
          end
          victim = spawn do
            stop.receive
          end
          control = spawn do
            sleep_ms(2)
            victim.cancel
            stop.receive
          end
          pending = Task.as_completed(slow, slow, slow, slow, slow, slow, slow, slow, slow, victim)
          entry = pending.next
          match entry.result
          when ok then return -1
          when cancelled then gate.send(entry.index)
          end
          stop.send(1)
          sum = 0
          while pending.remaining > 0
            entry = pending.next
            match entry.result
            when ok(n) then sum += entry.index + n
            when cancelled then return -2
            end
          end
          sum + control.join
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct parked_replay_plan p = {0};
          struct parked_replay_result out;
          return parked_replay(&p, &out) || out.value != 36 + 9 * 9 + 1 || out.cleanup || p.elapsed_ms != 2;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client, scheduler_selectors: [] of Int32, replay: true)
  end

  it "retains terminal order across registration, duplicate positions, copies and 80 rounds of reuse" do
    source = <<-ADM
      fun history() : Int32 no alloc
        i = 0
        total = 0
        while i < 80
          scope do
            gate = Channel(Int32).new
            a = spawn do
              gate.receive
            end
            b = spawn do
              2
            end
            c = spawn do
              gate.receive
            end
            b.join
            c.cancel
            gate.send(1)
            a.join
            tasks = {a, c, b, b}
            pending = Task.as_completed(tasks)
            copy = pending
            seq = 0
            while pending.remaining > 0
              entry = pending.next
              seq = seq * 10 + entry.index
            end
            if seq != 2310
              return -1
            end
            if copy.remaining != 4
              return -2
            end
            item = copy.next
            match item.result
            when ok(n) then total += item.index * 10 + n
            when cancelled then return -3
            end
          end
          i += 1
        end
        total
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct history_result out;
          return history(&out) || out.value != 80 * 22 || out.cleanup;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client, scheduler_selectors: [] of Int32)
  end

  it "observes only delivered failures and rejects a read past the last position" do
    source = <<-ADM
      def worker(value : Int32) : Int32 fails Int32 no alloc
        if value < 0
          fail => value
        end
        value
      end

      fun unread(mode : Int32) : Int32 no alloc
        scope do
          first = spawn worker(7)
          initial = Task.all_settled(first)
          failed = spawn worker(-22)
          yield_now()
          yield_now()
          pending = Task.as_completed(failed, first)
          item = pending.next
          if item.index != 1
            return -1
          end
          if mode > 0
            item = pending.next
            if mode == 2
              extra = pending.next
              return extra.index
            end
            match item.result
            when ok(n) then return n
            when error(e) then return e
            when cancelled then return -2
            end
          end
          0
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct unread_result out;
          if (unread(0, &out) != UNREAD_INVALID || out.detail != 2 || out.value) return 1;
          if (unread(1, &out) || out.value != -22) return 2;
          if (unread(2, &out) != UNREAD_INVALID || out.detail != 2 || out.value) return 3;
          return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client, scheduler_selectors: [] of Int32)
  end

  it "reports a race winner, the explicitly stopped loser and its skipped continuation in order" do
    source = <<-ADM
      fun composed() : Int32 no alloc
        scope do
          gate = Channel(Int32).new
          slow = spawn do
            gate.receive
          end
          chained = slow.then { |x| x + 1 }
          quick = spawn do
            42
          end
          pending = Task.as_completed(chained, slow, quick)
          winner = Task.first_success(slow, quick)
          total = 0
          while pending.remaining > 0
            item = pending.next
            match item.result
            when ok(n) then total = total * 10 + item.index + 5 + n - winner
            when cancelled then total = total * 10 + item.index
            end
          end
          total
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct composed_result out;
          return composed(&out) || out.value != 710 || out.cleanup;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client, scheduler_selectors: [] of Int32)
  end

  it "checks the current owner and group on registration, nested reads and captured copies" do
    source = <<-ADM
      fun foreign_cursor(mode : Int32) : Int32 no alloc
        scope do
          job = spawn do
            42
          end
          pending = Task.as_completed(job)
          if mode == 0
            scope do
              other = Task.as_completed(job)
              return other.remaining
            end
          end
          if mode == 1
            scope do
              entry = pending.next
              return entry.index
            end
          end
          child = spawn do
            scope do
              local = pending
              entry = local.next
              entry.index
            end
          end
          child.join
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct foreign_cursor_result out;
          for (int mode = 0; mode < 3; ++mode)
              if (foreign_cursor(mode, &out) != FOREIGN_CURSOR_INVALID || out.value || out.detail != 1) return 1;
          return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("debug", "c", source, client, scheduler_selectors: [] of Int32)
  end

  {
    {"Task.as_completed()", "nonempty list"},
    {"Task.as_completed({a, 1})", "tasks of the same type"},
    {"Task.as_completed(a, b)", "tasks of the same type"},
    {"Task.as_completed(a).next", "named completion cursor"},
    {"p = Task.as_completed(a)\np.next(1)", "without arguments"},
    {"p = Task.as_completed(a)\nmatch p.next.result\nwhen ok(n) then n\nend", "non-exhaustive"},
    {"p = Task.as_completed(a)\nscope do\np = Task.as_completed(a)\nend", "outside its task scope"},
    {"Task.as_completed(#{Array.new(64, "a").join(", ")})", "64 scalar frame slots"},
  }.each do |body, reason|
    it "rejects #{body.lines.first} before publication" do
      source = <<-ADM
        def failed() : Int32 fails Int32
          fail => 7
        end
        scope do
          a = spawn do
            1
          end
          b = spawn failed()
          #{body}
        end
        ADM
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, reason)
    end
  end

  it "requires a scope and checks an unreachable cancellation arm for allocations" do
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(
      "a = spawn do\n 1\nend\np = Task.as_completed(a)\n0", "requires an enclosing task scope")
    source = <<-ADM
      fun checked() : Int32 no alloc
        scope do
          a = spawn do
            42
          end
          p = Task.as_completed(a)
          match p.next.result
          when ok(n) then n
          when cancelled then opaque()
          end
        end
      end
      ADM
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "opaque", "NoAllocUnproven")
  end
end
