require "../support/hosted_cleanup"

describe "typed observation after cancellation" do
  {"try", "match"}.each do |form|
    {2, 3, 4}.each do |turns|
      it "preserves the private failure ID for #{form} await with cancellation after #{turns} yields" do
        # The inner worker unconditionally fails on its first body step.
        # Extra conditionals in either task would move the observation gap.
        body = form == "try" ? "try await inner(value)" : <<-ADM
          match await inner(value)
          when ok(n) then n
          when Fault::Bad(code) then code
          end
          ADM
        source = <<-ADM
          enum Fault
            Bad(code : Int32)
          end

          async def inner(value : Int32) : Int32 fails Fault no alloc
            fail => Fault::Bad(value)
          end

          async def outer(value : Int32) : Int32 fails Fault no alloc
            scope do
              #{body}
            end
          end

          fun window(value : Int32) : Int32 no alloc
            scope do
              parent = outer(value)
              #{"yield_now()\n" * turns}
              parent.cancel
              rows = Task.all_settled(parent)
              match rows[0]
              when ok(n) then n
              when error(err) then 777
              when cancelled then -1
              end
            end
          end
          ADM
        # At turn 2 the child has yet to fail. At 3 the child has failed
        # but the parent has not read the error. At 4 it has just read it.
        gap = turns == 3
        client = <<-C
          #include "scalar_export.h"
          #include "replay_export.h"
          int main(void) {
              struct window_result actual;
              struct window_replay_plan plan = {0};
              struct window_replay_result reference;
              int status = window(-73, &actual);
              int replay = window_replay(-73, &plan, &reference);
              if (status != #{gap ? "WINDOW_INVALID" : "WINDOW_OK"} || status != replay) return 1;
              if (actual.detail != #{gap ? 2 : 0} || actual.value != #{gap ? 0 : -1} || actual.cleanup) return 2;
              return reference.detail != actual.detail || reference.value != actual.value || reference.cleanup;
          }
          C
        AdamasV2::SpecSupport::HostedCleanup.check("debug", "c", source, client,
          scheduler_selectors: [] of Int32, replay: true, compare_native: true)
      end
    end
  end
end
