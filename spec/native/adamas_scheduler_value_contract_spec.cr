require "../support/hosted_cleanup"

private VALUE_OBSERVER_FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler")

describe "scheduled result contracts" do
  {"debug", "release"}.each do |mode|
    it "keeps coalesced frames intact across four regions and split headers in #{mode}" do
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
        File.read(File.join(VALUE_OBSERVER_FIXTURES, "framed_regions.adm")),
        File.read(File.join(VALUE_OBSERVER_FIXTURES, "framed_regions.c")),
        scheduler_selectors: [] of Int32, replay: true, compare_native: true,
        interposer: File.join(VALUE_OBSERVER_FIXTURES, "heap_observe.c"))
    end

    it "copies the typed result through competing observers, timeouts and listen in #{mode}" do
      client = <<-C
        #include "scalar_export.h"
        #include "replay_export.h"
        extern uint64_t heap_observed_allocations(void);
        extern uint64_t heap_observed_releases(void);

        int main(void) {
          struct value_observers_result out = {0};
          struct value_observers_replay_plan plan = {0};
          struct value_observers_replay_result replay = {0};
          uint64_t allocations = heap_observed_allocations(), releases = heap_observed_releases();
          if (value_observers(&out) || out.value != 61 || out.detail || out.cleanup) return 1;
          if (value_observers_replay(&plan, &replay) || replay.value != out.value ||
              replay.detail || replay.cleanup || plan.elapsed_ms != 2) return 2;
          return heap_observed_allocations() != allocations || heap_observed_releases() != releases;
        }
        C
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
        File.read(File.join(VALUE_OBSERVER_FIXTURES, "value_observers.adm")), client,
        scheduler_selectors: [] of Int32, replay: true, compare_native: true,
        interposer: File.join(VALUE_OBSERVER_FIXTURES, "heap_observe.c"))
    end
  end

  it "rejects a hidden handle, oversized outcome, or mismatched worker return before publication" do
    {
      {"Tuple(Int32, Task)", "{0, 1}", "cannot contain task or channel handles"},
      {"StaticArray(Channel(Int32), 2)", "0", "cannot contain task or channel handles"},
      {"StaticArray(Int32, 64) fails Bool", "0", "exceeds its frame"},
      {"Bool", "1", "expected Bool"},
      {"Tuple(Int32, Bool)", "return {true, 1}", "expected Tuple(Int32,Bool)"},
    }.each do |type, body, reason|
      source = <<-ADM
        def produce() : #{type} no alloc
          #{body}
        end
        fun check_value() : Int32 no alloc
          scope do
            job = spawn produce()
            0
          end
        end
        ADM
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, reason)
    end
  end

  it "keeps equal-width successes nominally distinct at each consumer" do
    {
      {"Task.first_success(a, b)", "tasks of the same type"},
      {"Task.all_settled(a, b)", "tasks of the same type"},
      {"Task.as_completed(a, b)", "tasks of the same type"},
      {"a.join_for(1, {false, 0})", "expected Tuple(Int32,Bool)"},
      {"a.then { |pair| {pair[1], pair[0]} }", "expected Tuple(Int32,Bool)"},
    }.each do |call, reason|
      source = <<-ADM
        def left() : Tuple(Int32, Bool) no alloc
          {1, true}
        end
        def right() : Tuple(Bool, Int32) no alloc
          {false, 2}
        end
        fun check_value() : Int32 no alloc
          scope do
            a = spawn left()
            b = spawn right()
            result = #{call}
            0
          end
        end
        ADM
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, reason)
    end
  end
end
