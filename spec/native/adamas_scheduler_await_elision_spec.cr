require "../support/hosted_cleanup"

describe "native scheduler immediate await elision" do
  {"debug", "release"}.each do |mode|
    it "preserves nested arithmetic, overflow, fresh loop scopes and the full replay trace in #{mode}" do
      path = File.join(__DIR__, "fixtures/hosted_scheduler")
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", File.read(File.join(path, "elision.adm")),
        File.read(File.join(path, "elision.c")), scheduler_selectors: [] of Int32,
        replay: true, compare_native: true, interposer: File.join(path, "heap_observe.c"))
    end

    it "preserves event order and cancellation inside concurrent workers in #{mode}" do
      path = File.join(__DIR__, "fixtures/hosted_scheduler")
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", File.read(File.join(path, "parallel_await.adm")),
        File.read(File.join(path, "parallel_await.c")), scheduler_selectors: [] of Int32,
        replay: true, compare_native: true, interposer: File.join(path, "heap_observe.c"))
    end

    it "preserves typed success, widened failures and sibling delivery in #{mode}" do
      path = File.join(__DIR__, "fixtures/hosted_scheduler")
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", File.read(File.join(path, "typed_elision.adm")),
        File.read(File.join(path, "typed_elision.c")), scheduler_selectors: [] of Int32,
        replay: true, compare_native: true, interposer: File.join(path, "heap_observe.c"))
    end
  end

  it "agrees with explicit scheduling on both sides of completion and cancellation races" do
    source = <<-ADM
      async def leaf(n : Int32) : Int32 no alloc
        n + 1
      end

      async def compute(n : Int32) : Int32 no alloc
        scope do
          (await leaf(n)) * 2
        end
      end

      async def worker(n : Int32) : Int32 no alloc
        scope do
          await compute(n)
        end
      end

      fun compete(n : Int32, delay : Int32, mode : Int32) : Int32 no alloc
        scope do
          a = worker(n)
          b = spawn do
            i = 0
            while i < delay
              yield_now()
              i += 1
            end
            91
          end
          if mode == 0
            return Task.first_success(a, b)
          end
          cursor = Task.as_completed({a, b})
          first = cursor.next
          a.cancel
          second = cursor.next
          match second.result
          when ok(value) then return first.index * 100 + value
          when cancelled then return -77
          end
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      #include "replay_export.h"
      int main(void) {
          int early = 0, late = 0, cancelled = 0, overflow = 0;
          for (int mode = 0; mode < 2; ++mode) {
              for (int delay = 0; delay <= 5; ++delay) {
                  for (int big = 0; big < 2; ++big) {
                      int32_t n = big ? INT32_MAX : 5;
                      struct compete_result actual;
                      struct compete_replay_plan plan = {0};
                      struct compete_replay_result expected;
                      int status = compete(n, delay, mode, &actual);
                      int reference = compete_replay(n, delay, mode, &plan, &expected);
                      if (status != reference || actual.value != expected.value ||
                          actual.detail != expected.detail || actual.cleanup != expected.cleanup) return 1;
                      if (status == COMPETE_OVERFLOW) ++overflow;
                      else if (status) return 2;
                      else if (mode && actual.value == -77) ++cancelled;
                      else if (!mode && actual.value == 12) ++early;
                      else if (!mode && actual.value == 91) ++late;
                  }
              }
          }
          return !early || !late || !cancelled || !overflow;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client,
      scheduler_selectors: [] of Int32, replay: true, compare_native: true)
  end

  it "evaluates even unused arguments and restores parameters across repeated calls" do
    source = <<-ADM
      async def add(value : Int32, ignored : Int32) : Int32 no alloc
        value + value
      end
      fun twice(value : Int32, other : Int32) : Int32 no alloc
        scope do
          await add((await add(value, other + 1)), value)
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      #include <stdint.h>
      int main(void) {
          struct twice_result out;
          if (twice(7, 4, &out) || out.value != 28 || out.cleanup) return 1;
          return twice(7, INT32_MAX, &out) != TWICE_OVERFLOW || out.value || out.detail || out.cleanup;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client, scheduler_selectors: [] of Int32)
  end

  it "falls back when expansion would exceed 64 words and preserves original frame diagnostics" do
    locals = (0...62).map { |i| "v#{i} = 1" }.join("\n")
    source = <<-ADM
      async def calc(n : Int32) : Int32 no alloc
        n + 1 + 1 + 1
      end
      fun pressure() : Int32 no alloc
        scope do
          #{locals}
          await calc(v0)
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct pressure_result out;
          return pressure(&out) || out.value != 4 || out.cleanup;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client, scheduler_selectors: [] of Int32)
    smaller = source.sub("n + 1 + 1 + 1", "n").sub("v0 = 1", "extra = 1\nv0 = 1")
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(smaller, "exceeds 64 scalar frame slots")
  end

  it "counts expanded calls and preserves the task limit for serial awaits in one scope" do
    source = <<-ADM
      async def one() : Int32 no alloc
        1
      end
      fun retained() : Int32 no alloc
        scope do
          #{"await one()\n" * 64}
        end
      end
      ADM
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct retained_result out;
          return retained(&out) != RETAINED_LIMIT || out.value || out.detail || out.cleanup;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client, scheduler_selectors: [] of Int32)
  end

  it "requires the original proof even for a directly awaited worker and an unused operand" do
    source = <<-ADM
      async def answer(n : Int32) : Int32 no alloc
        42
      end
      fun entry() : Int32 no alloc
        scope do
          await answer(0)
        end
      end
      ADM
    {source.sub("42", "opaque()"), source.sub("answer(0)", "answer(opaque())")}.each do |program|
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(program, "opaque", "NoAllocUnproven")
    end
  end
end
