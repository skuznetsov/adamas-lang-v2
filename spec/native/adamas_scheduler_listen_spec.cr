require "../support/hosted_cleanup"

describe "listen on a scheduled channel" do
  {"debug", "release"}.each do |mode|
    it "dispatches typed events and idle handlers without heap traffic in #{mode}" do
      path = File.join(__DIR__, "fixtures/hosted_scheduler")
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", File.read(File.join(path, "listening.adm")),
        File.read(File.join(path, "listening.c")), scheduler_selectors: [] of Int32,
        replay: true, compare_native: true, interposer: File.join(path, "heap_observe.c"))
    end
  end

  it "drains buffered words without a sentinel, preserving the source and lexical bindings" do
    source = <<-ADM
      fun drain_events() : Int32 no alloc
        box = Channel(Channel(Int32)).new(1)
        events = Channel(Int32).new(3)
        events.send(0)
        events.send(-1)
        events.send(42)
        events.close
        box.send(events)
        item = 7
        total = 0
        count = 0
        listen box.receive do
          on message do |item|
            if Channel.selected != 0
              return -1
            end
            count += 1
            total += item
          end
        end
        listen events do
          on message do |_|
            return -2
          end
        end
        if Channel.selected != -1 || count != 3
          return -3
        end
        total + item
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct drain_events_result out;
          return drain_events(&out) || out.value != 48 || out.cleanup;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client, scheduler_selectors: [] of Int32)
  end

  it "separates idle, transfer and close when a producer wakes before, at or after expiry" do
    source = <<-ADM
      fun wait_events(delay : Int32, ms : Int32, send : Int32) : Int32 no alloc
        events = Channel(Int32).new
        worker = spawn do
          sleep_ms(delay)
          if send == 1
            events.send(0)
          end
          events.close
          0
        end
        ticks = 0
        seen = 0
        listen events do
          on idle_ms(ms) do
            if Channel.selected != -1
              return -1
            end
            ticks += 1
            ms = 1
          end
          on message do |value|
            seen += 10 + value
          end
        end
        seen + ticks + worker.join
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct wait_events_replay_plan p = {0};
          struct wait_events_replay_result out;
          for (int send = 0; send <= 1; ++send) {
              for (int t = 2; t <= 7; ++t) {
                  if (wait_events_replay(t, 3, send, &p, &out) || out.cleanup ||
                      out.value != 10 * send + t / 3 || p.elapsed_ms != (uint64_t)t) return t;
              }
          }
          for (int ms = -1; ms <= 0; ++ms)
              if (wait_events_replay(9, ms, 1, &p, &out) != WAIT_EVENTS_REPLAY_INVALID || p.elapsed_ms) return 8;
          return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end

  it "holds typed fields across await and starts a new idle interval only after the handler" do
    source = <<-ADM
      enum Packet
        Data(data : Tuple(Int32, Int32), job : Task)
        End
      end
      fun handle_events() : Int32 no alloc
        events = Channel(Packet).new
        producer = spawn do
          job = spawn do
            sleep_ms(11)
            30
          end
          events.send(Packet::Data({5, 7}, job))
          events.send(Packet::End)
          0
        end
        total = 0
        listen events do
          on Packet::End do
            break
          end
          on Packet::Data do |data, job|
            total = await job
            total += data[0] + data[1]
          end
          on idle_ms(3) do
            return -1
          end
        end
        total + producer.join
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct handle_events_replay_plan p = {0};
          struct handle_events_replay_result out;
          return handle_events_replay(&p, &out) || out.value != 42 || out.cleanup || p.elapsed_ms != 11;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end

  it "keeps break and next local and unwinds only scopes entered by the handler" do
    source = <<-ADM
      fun scoped_events() : Int32 no alloc
        gate = Channel(Int32).new
        blocked = Channel(Int32).new
        n = 0
        total = 0
        scope do
          other = spawn do
            gate.receive
          end
          while n < 40
            scope do
              events = Channel(Int32).new(2)
              events.send(0)
              events.send(1)
              listen events do
                on message do |value|
                  scope do
                    parked = spawn do
                      blocked.receive
                    end
                    if value == 0
                      next
                    end
                    total += value
                    break
                  end
                end
              end
            end
            n += 1
          end
          gate.send(2)
          total += other.join
        end
        total
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct scoped_events_result out;
          return scoped_events(&out) || out.value != 42 || out.cleanup;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client, scheduler_selectors: [] of Int32)
  end

  it "removes a cancelled listener before the next send and deadline" do
    source = <<-ADM
      fun cancel_events() : Int32 no alloc
        events = Channel(Int32).new(1)
        scope do
          reader = spawn do
            listen events do
              on message do |_|
                return -1
              end
              on idle_ms(9) do
                return -2
              end
            end
            0
          end
          sleep_ms(1)
          reader.cancel
        end
        events.send(42)
        events.receive
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct cancel_events_replay_plan p = {0};
          struct cancel_events_replay_result out;
          return cancel_events_replay(&p, &out) || out.value != 42 || out.cleanup || p.elapsed_ms != 1;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end

  it "keeps on, message and idle_ms contextual inside the listener" do
    source = <<-ADM
      def message() : Int32 no alloc
        1
      end
      def on() : Int32 no alloc
        2
      end
      def idle_ms(n : Int32) : Int32 no alloc
        n + 3
      end
      fun named_events() : Int32 no alloc
        job = spawn message()
        second = spawn on()
        third = spawn idle_ms(1)
        message = Channel(Int32).new(1)
        message.send(35)
        listen message do
          on message do |n|
            return n + job.join + second.join + third.join
          end
          on idle_ms(1) do
            return -1
          end
        end
        -2
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct named_events_replay_plan p = {0};
          struct named_events_replay_result out;
          return named_events_replay(&p, &out) || out.value != 42 || out.cleanup || p.elapsed_ms;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end

  it "uses the last frame word for a payload and refuses one extra word before publication" do
    source = <<-ADM
      fun wide_events() : Int32 no alloc
        events = Channel(StaticArray(Int32, 61)).new(1)
        events.send(StaticArray(Int32, 61).new(42))
        listen events do
          on message do |batch|
            return batch[60]
          end
          on idle_ms(1) do
            break
          end
        end
        0
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct wide_events_replay_plan p = {0};
          struct wide_events_replay_result out;
          return wide_events_replay(&p, &out) || out.value != 42 || out.cleanup || p.elapsed_ms;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source.gsub("61", "62"), "exceeds 64 scalar frame slots")
  end

  it "restores an outer payload after a nested idle break and leaves the next message queued" do
    source = <<-ADM
      fun nested_events() : Int32 no alloc
        outer = Channel(Int32).new(2)
        inner = Channel(Int32).new
        outer.send(40)
        outer.send(2)
        result = 0
        listen outer do
          on message do |value|
            listen inner do
              on message do |value|
                return value
              end
              on idle_ms(3) do
                break
              end
            end
            result = value
            break
          end
        end
        result + outer.receive
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct nested_events_replay_plan p = {0};
          struct nested_events_replay_result out;
          return nested_events_replay(&p, &out) || out.value != 42 || out.cleanup || p.elapsed_ms != 3;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end

  program = <<-ADM
    enum Note
      Value(n : Int32)
      Stop
    end
    fun note_events() : Int32 no alloc
      events = Channel(Note).new
      listen events do
        on Note::Value do |n|
          break
        end
        on Note::Stop do
          break
        end
        on idle_ms(3) do
          break
        end
      end
      42
    end
    ADM

  {
    {"listen events do", "listen 1 do", "listen requires a channel"},
    {"listen events do", "listen events, events do", "listen requires one channel"},
    {"listen events do", "listen events do |x|", "no block parameters"},
    {"listen events do", "listen events do\n    yield_now()", "only on blocks"},
    {"on Note::Stop do", "on Note::Value do |n|", "duplicate on variant"},
    {"on Note::Stop do", "on Note::Missing do", "unknown scheduled variant"},
    {"on Note::Stop do", "on message do |n|", "cannot be combined"},
    {"on Note::Stop do", "on Note::Stop do |x|", "parameter count"},
    {"on Note::Stop do\n      break\n    end", "", "must handle every channel variant"},
    {"on Note::Value do |n|", "on Note::Value do |(a, b)|", "flat block parameters"},
    {"on Note::Value do |n|", "on Note::Value(n) do", "expected Enum::Variant"},
    {"on Note::Value do |n|", "on Note::Value do |n|\n      n += 1", "is read-only"},
    {"on Note::Value do |n|\n      break\n    end", "on(Note::Value) { |n| break }", "require do ... end"},
    {"on idle_ms(3) do", "on idle_ms(3) do |x|", "no block parameters"},
    {"on idle_ms(3) do", "on idle_ms(1) do\n      break\n    end\n    on idle_ms(2) do", "duplicate idle_ms"},
    {"idle_ms(3)", "idle_ms(1, 2)", "one interval"},
    {"idle_ms(3)", "idle_ms(0)", "positive interval"},
    {"idle_ms(3)", "idle_ms(-1)", "positive interval"},
    {"idle_ms(3)", "idle_ms(false)", "expected Int32"},
  }.each do |original, replacement, reason|
    it "rejects #{replacement.inspect} in place of #{original.inspect}" do
      source = program.sub(original, replacement)
      source.should_not eq(program)
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, reason)
    end
  end

  it "distinguishes variants with identical layouts in different enums" do
    other = "enum Other\n  Value(n : Int32)\n  Stop\nend\n"
    source = other + program.sub("listen events do", "another = Channel(Other).new\n  listen events do")
      .sub("on Note::Stop", "on Other::Stop")
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "must belong to the channel element type")
  end

  it "does not reinterpret a named worker as a listener" do
    source = "def listen() : Int32 no alloc\n  1\nend\n" + program
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "unverified expression 'CallWithBlock'", "NoAllocUnproven")
  end

  {"idle_ms(3)", "on Note::Value do |n|", "on idle_ms(3) do"}.each do |site|
    it "checks effects in #{site}, including code following a break" do
      replacement = site == "idle_ms(3)" ? "idle_ms(opaque())" : "#{site}\n      break\n      opaque()"
      source = program.sub(site, replacement)
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "opaque", "NoAllocUnproven")
    end
  end
end
