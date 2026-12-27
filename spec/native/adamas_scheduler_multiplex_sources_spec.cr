require "../support/hosted_cleanup"

describe "multiplexed scheduled sources" do
  it "rotates across buffered enum, channel and completed cursor sources" do
    source = <<-ADM
      enum Packet
        Data(value : Int32)
        Skip
      end

      def number(value : Int32) : Int32
        value
      end

      fun rotate_sources() : Int32 no alloc
        left = Channel(Packet).new(3)
        right = Channel(Int32).new(2)
        left.send(Packet::Data(1))
        left.send(Packet::Skip)
        left.send(Packet::Data(2))
        left.close
        right.send(3)
        right.send(4)
        right.close
        scope do
          first = spawn number(5)
          second = spawn number(6)
          ready = first.join + second.join
          cursor = Task.as_completed(first, second)
          total = 0
          listen do
            on receive(left) do |packet|
              match packet
              when Packet::Data(n) then total = total * 10 + n
              when Packet::Skip then next
              end
            end
            on receive(right) do |n|
              total = total * 10 + n
            end
            on completed(cursor) do |index, result|
              match result
              when ok(n) then total = total * 10 + n + index
              when cancelled then return -1
              end
            end
          end
          total + ready - 11
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        struct rotate_sources_result out;
        return rotate_sources(&out) || out.value != 135472 || out.cleanup;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client, scheduler_selectors: [] of Int32)
  end

  it "breaks after one completed item without consuming another source and reuses the cursor" do
    source = <<-ADM
      def number(value : Int32) : Int32
        value
      end

      fun break_and_resume() : Int32 no alloc
        events = Channel(Int32).new(2)
        events.send(20)
        events.send(21)
        events.close
        scope do
          first = spawn number(7)
          second = spawn number(8)
          ready = first.join + second.join
          cursor = Task.as_completed(first, second)
          seen = 0
          listen do
            on completed(cursor) do |index, result|
              match result
              when ok(n) then
                seen = index * 100 + n
                break
              when cancelled then return -1
              end
            end
            on receive(events) do |_|
              return -2
            end
          end
          if ready != 15 || seen != 7
            return -3
          end
          next_item = cursor.next
          next_total = 0
          match next_item.result
          when ok(n)
            if next_item.index != 1 || n != 8 || cursor.remaining != 0
              return -4
            end
            next_total = next_item.index * 100 + n
          when cancelled then return -5
          end
          first_event = events.receive
          second_event = events.receive
          if first_event != 20 || second_event != 21
            return -6
          end
          seen + next_total + first_event + second_event
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        struct break_and_resume_result out;
        return break_and_resume(&out) || out.value != 156 || out.cleanup;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client, scheduler_selectors: [] of Int32)
  end

  it "settles single-shot task arms with typed errors and cancellation" do
    source = <<-ADM
      def outcome(value : Int32, gate : Channel(Int32)) : Int32 fails Int32
        if value == 0
          gate.receive
        end
        if value < 0
          fail => value
        end
        value
      end

      fun settle_sources() : Int32 no alloc
        scope do
          gate = Channel(Int32).new
          success = spawn outcome(7, gate)
          failure = spawn outcome(-13, gate)
          victim = spawn outcome(0, gate)
          canceller = spawn do
            yield_now()
            victim.cancel
            0
          end
          total = 0
          listen do
            on completed(success) do |result|
              match result
              when ok(n) then total += n
              when error(e) then return e
              when cancelled then return -1
              end
            end
            on completed(failure) do |result|
              match result
              when ok(unexpected) then return -2
              when error(e) then total += e
              when cancelled then return -3
              end
            end
            on completed(victim) do |result|
              match result
              when ok(unexpected) then return -4
              when error(unexpected) then return -5
              when cancelled then total += 100
              end
            end
          end
          total + canceller.join
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        struct settle_sources_result out;
        return settle_sources(&out) || out.value != 94 || out.cleanup;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client, scheduler_selectors: [] of Int32)
  end

  it "preserves FIFO direct sends and retires the source after close" do
    source = <<-ADM
      fun direct_stream() : Int32 no alloc
        events = Channel(Int32).new
        sender = spawn do
          events.send(4)
          events.send(2)
          events.send(1)
          events.close
          0
        end
        total = 0
        listen do
          on receive(events) do |value|
            total = total * 10 + value
          end
        end
        total + sender.join
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        struct direct_stream_result out;
        return direct_stream(&out) || out.value != 421 || out.cleanup;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client, scheduler_selectors: [] of Int32)
  end
end

describe "independent listener state" do
  it "preserves a separate select cursor while retiring one of eight arms" do
    source = <<-ADM
      fun independent_turns() : Int32 no alloc
        a = Channel(Int32).new(2)
        b = Channel(Int32).new(1)
        a.send(1)
        a.send(2)
        b.send(3)
        first = Channel.select(a, b)
        events = Channel(Int32).new(1)
        events.send(10)
        events.close
        total = 0
        listen do
          on after_ms(8) do
            return -1
          end
          on receive(events) do |n|
            if Channel.selected != 1
              return -2
            end
            total += n
          end
          on after_ms(9) do
            return -3
          end
          on after_ms(10) do
            return -4
          end
          on after_ms(11) do
            return -5
          end
          on after_ms(12) do
            return -6
          end
          on idle_ms(4) do
            return -7
          end
          on after_ms(2) do
            if Channel.selected != -1
              return -8
            end
            break
          end
        end
        first * 100 + total + Channel.select(a, b)
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct independent_turns_replay_plan p = {0};
          struct independent_turns_replay_result out;
          return independent_turns_replay(&p, &out) || out.value != 113 || p.elapsed_ms != 2;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end

  it "keeps waiting for a live job after a parked channel is closed" do
    source = <<-ADM
      fun active_sources() : Int32 no alloc
        scope do
          events = Channel(Int32).new
          job = spawn do
            sleep_ms(1)
            events.close
            sleep_ms(5)
            40
          end
          total = 0
          listen do
            on receive(events) do |n|
              return -1
            end
            on completed(job) do |result|
              match result
              when ok(n) then total += n
              when cancelled then return -2
              end
            end
            on idle_ms(2) do
              total += 1
            end
          end
          total
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct active_sources_replay_plan p = {0};
          struct active_sources_replay_result out;
          /* At t=6 the worker wakes, then still has to publish its result. */
          return active_sources_replay(&p, &out) || out.value != 43 || p.elapsed_ms != 6;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end

  it "rejects aliased registrations before choosing an earlier ready source" do
    source = <<-ADM
      fun aliases(kind : Int32, fd : BorrowedInt32) : Int32 no alloc
        scope do
          events = Channel(Int32).new(1)
          events.send(42)
          other = events
          job = spawn do
            42
          end
          copy = job
          cursor = Task.as_completed(job)
          if kind == 0
            listen do
              on receive(events) do |n|
                return n
              end
              on receive(other) do |n|
                return n
              end
            end
          elsif kind == 1
            listen do
              on completed(job) do |_|
                return 1
              end
              on completed(copy) do |_|
                return 2
              end
            end
          elsif kind == 2
            listen do
              on completed(cursor) do |_, _|
                return 1
              end
              on completed(cursor) do |_, _|
                return 2
              end
            end
          else
            listen do
              on readable(fd) do
                return 1
              end
              on readable(fd) do
                return 2
              end
            end
          end
          0
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct aliases_replay_plan p = {0};
          struct aliases_replay_result out;
          p.count = 1;
          p.events[0] = (struct aliases_replay_event){0, 0, ALIASES_REPLAY_READ, 42};
          for (int kind = 0; kind < 4; ++kind)
              if (aliases_replay(kind, &p, &out) != ALIASES_REPLAY_INVALID ||
                  out.detail != 1 || out.value || p.consumed || p.closed != 1) return kind + 1;
          return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end
end

describe "idle listener fairness" do
  it "preserves the next channel's turn across an idle callback" do
    source = <<-ADM
      fun idle_turn() : Int32 no alloc
        a = Channel(Int32).new(1)
        b = Channel(Int32).new(1)
        a.send(1)
        order = 0
        listen do
          on receive(a) do |n|
            order = order * 10 + n
          end
          on receive(b) do |n|
            order = order * 10 + n
          end
          on idle_ms(2) do
            a.send(2)
            b.send(3)
            a.close
            b.close
          end
        end
        order
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct idle_turn_replay_plan p = {0};
          struct idle_turn_replay_result out;
          return idle_turn_replay(&p, &out) || out.value != 132 || p.elapsed_ms != 2;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end
end
