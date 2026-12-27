require "../support/hosted_cleanup"

describe "ordered task settlement" do
  {"debug", "release"}.each do |mode|
    it "collects concurrent region results in input order in #{mode}" do
      path = File.join(__DIR__, "fixtures/hosted_scheduler")
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", File.read(File.join(path, "settled.adm")),
        File.read(File.join(path, "settled.c")), scheduler_selectors: [] of Int32,
        replay: true, compare_native: true, interposer: File.join(path, "heap_observe.c"))
    end
  end

  it "wakes a parked collector on cancellation and bounds dynamic indices" do
    source = <<-ADM
      fun collect(i : Int32) : Int32 no alloc
        scope do
          gate = Channel(Int32).new
          pending = spawn do
            gate.receive
          end
          other = spawn do
            yield_now()
            yield_now()
            pending.cancel
            42
          end
          results = Task.all_settled(pending, other, other)
          match results[i]
          when ok(value) then value
          when cancelled then -1
          end
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        struct collect_result out;
        for (int i = -1; i <= 3; ++i) {
          int status = collect(i, &out);
          if (i < 0 || i == 3) {
            if (status != COLLECT_INVALID || out.detail != i || out.value) return 1;
          } else if (status || out.value != (i == 0 ? -1 : 42)) return 2;
        }
        return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client, scheduler_selectors: [] of Int32)
  end

  it "observes every typed failure repeatedly across 80 rounds of slot reuse" do
    source = <<-ADM
      def failing(value : Int32) : Int32 fails Int32
        fail => value
      end
      fun failures() : Int32 no alloc
        total = 0
        i = 0
        while i < 80
          scope do
            a = spawn failing(10)
            b = spawn failing(32)
            rows = Task.all_settled({b, a})
            copied = Task.all_settled(a, b)
            match rows[0]
            when ok(n) then return -1
            when cancelled then return -2
            when error(code) then total += code
            end
            match copied[0]
            when ok(n) then return -3
            when cancelled then return -4
            when error(code) then total += code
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
        struct failures_result out;
        return failures(&out) || out.value != 80 * 42;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("debug", "c", source, client, scheduler_selectors: [] of Int32)
  end

  it "rejects a live handle from an outer scope before collection" do
    source = <<-ADM
      fun foreign() : Int32 no alloc
        scope do
          a = spawn do
            42
          end
          scope do
            list = Task.all_settled(a)
            list.size
          end
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        struct foreign_result out;
        return foreign(&out) != FOREIGN_INVALID || out.value || out.detail != 1;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client, scheduler_selectors: [] of Int32)
  end

  {
    {"Task.all_settled()", "nonempty list"},
    {"Task.all_settled({a, 1})", "tasks of the same type"},
    {"Task.all_settled(a, b)", "tasks of the same type"},
    {"Task.all_settled(a, plain)", "tasks of the same type"},
    {"rows = Task.all_settled(a)\ntry rows[0]", "requires a fallible join"},
    {"rows = Task.all_settled(a)\nrows[1]", "index outside"},
    {"rows = Task.all_settled(a)\nmatch rows[0]\nwhen ok(n) then n\nwhen error(e) then e\nend", "non-exhaustive"},
    {"Task.all_settled(#{Array.new(33, "a").join(", ")})", "1..64 words"},
  }.each do |body, reason|
    it "rejects #{body.lines.first} before publication" do
      source = <<-ADM
        def number() : Int32 fails Int32
          fail => 1
        end
        def flag() : Int32 fails Bool
          fail => false
        end
        scope do
          a = spawn number()
          b = spawn flag()
          plain = spawn do
            0
          end
          #{body}
        end
        ADM
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, reason)
    end
  end

  it "requires a lexical scope and checks an unreachable cancellation arm" do
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(
      "a = spawn do\n 1\nend\nrows = Task.all_settled(a)\n0", "requires an enclosing task scope")
    source = <<-ADM
      fun checked() : Int32 no alloc
        scope do
          a = spawn do
            42
          end
          rows = Task.all_settled(a)
          match rows[0]
          when ok(n) then n
          when cancelled then opaque()
          end
        end
      end
      ADM
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "opaque", "NoAllocUnproven")
  end
end
