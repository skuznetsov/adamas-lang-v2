require "../support/hosted_cleanup"

describe "async task composition in listen handlers" do
  it "cascades listener cancellation through an awaited child without consuming a later byte" do
    source = <<-ADM
      async def read_byte(fd : BorrowedInt32, started : Channel(Int32)) : Int32 no alloc
        started.send(1)
        fd.await_bytes(1)
      end

      async def composed_read(fd : BorrowedInt32, started : Channel(Int32)) : Int32 no alloc
        scope do
          child = read_byte(fd, started)
          await child
        end
      end

      fun cancel_composed(fd : BorrowedInt32) : Int32 no alloc
        scope do
          events = Channel(Int32).new(2)
          started = Channel(Int32).new(1)
          listener = spawn do
            scope do
              child = composed_read(fd, started)
              listen events do
                on message do |_|
                  await child
                end
                on idle_ms(50) do
                  return -2
                end
              end
            end
            0
          end
          producer = spawn do
            events.send(1)
            events.send(2)
            started.receive
            sleep_ms(2)
            listener.cancel
            0
          end
          producer.join
          if events.receive != 2
            return -3
          end
        end
        42
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct cancel_composed_replay_plan p = {0};
          struct cancel_composed_replay_result out;
          p.count = 1;
          p.events[0] = (struct cancel_composed_replay_event){3, 0, CANCEL_COMPOSED_REPLAY_READ, 8};
          return cancel_composed_replay(&p, &out) || out.value != 42 || out.cleanup ||
                 p.elapsed_ms != 2 || p.consumed || p.closed != 1;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true)
  end

  it "reuses child slots across 80 suspending launches in nested message scopes" do
    source = <<-ADM
      async def delayed_value(value : Int32) : Int32 no alloc
        sleep_ms(1)
        value
      end

      fun reuse_handler_slots(count : Int32) : Int32 no alloc
        events = Channel(Int32).new(1)
        total = 0
        producer = spawn do
          value = 0
          while value < count
            events.send(value)
            value += 1
          end
          events.close
          0
        end
        listen events do
          on message do |value|
            scope do
              child = delayed_value(value)
              total += await child
            end
          end
          on idle_ms(100) do
            return -1
          end
        end
        total + producer.join
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      #include "replay_export.h"
      int main(void) {
          struct reuse_handler_slots_result native;
          if (reuse_handler_slots(80, &native) || native.value != 3160 || native.cleanup) return 1;
          struct reuse_handler_slots_replay_plan p = {0};
          struct reuse_handler_slots_replay_result out;
          if (reuse_handler_slots_replay(80, &p, &out) != REUSE_HANDLER_SLOTS_REPLAY_LIMIT ||
              p.steps != REUSE_HANDLER_SLOTS_REPLAY_MAX_STEPS || out.cleanup) return 2;
          return reuse_handler_slots_replay(40, &p, &out) || out.value != 780 || out.cleanup || p.elapsed_ms != 40;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true, compare_native: true)
  end
end
