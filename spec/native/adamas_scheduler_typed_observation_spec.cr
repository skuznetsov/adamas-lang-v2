require "../support/hosted_cleanup"
require "../support/module_awaits"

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
        fault = <<-ADM
          enum Fault
            Bad(code : Int32)
          end
          ADM
        inner = <<-ADM
          async def inner(value : Int32) : Int32 fails Fault no alloc
            fail => Fault::Bad(value)
          end
          ADM
        outer = <<-ADM
          async def outer(value : Int32) : Int32 fails Fault no alloc
            scope do
              #{body}
            end
          end
          ADM
        entry = <<-ADM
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
        source = [fault, inner, outer, entry].join("\n")
        AdamasV2::SpecSupport::HostedCleanup.check("debug", "c", source, client,
          scheduler_selectors: [] of Int32, replay: true, compare_native: true)

        # The same three cuts must hold when parent and child each have
        # their own source arena. Only the parent can name the child.
        types = %(import "./fault"\n)
        modules = {
          "fault.adm" => "export #{fault}",
          "inner.adm" => types + "export #{inner}",
          "outer.adm" => types + %(import "./inner"\nexport #{outer}),
        }
        root = types + %(import "./outer"\n#{entry})
        # The three-word success payload is wider than Fault. Changing
        # the destination must not change the failure or observation turn.
        records = modules.dup
        records["fault.adm"] += "\n" + AdamasV2::SpecSupport::ModuleAwaits::READING
        records["inner.adm"] = records["inner.adm"].sub(") : Int32 fails", ") : Reading fails")
        records["outer.adm"] = records["outer.adm"]
          .sub("try await inner(value)", "row = try await inner(value)\n    row.last")
          .sub("ok(n) then n", "ok(n) then n.last")
        {modules, records}.each do |units|
          {"debug", "release"}.each do |mode|
            AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", root, client,
              modules: units, scheduler_selectors: [] of Int32, replay: true, compare_native: true)
          end
        end
      end
    end
  end
end
