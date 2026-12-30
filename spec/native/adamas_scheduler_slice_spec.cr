require "../support/hosted_cleanup"

private SCHEDULER_SLICE_FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler")

describe "scheduled borrowed byte slices" do
  {"debug", "release"}.each do |mode|
    it "runs slice helpers across native and replay reads in #{mode}" do
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
        File.read(File.join(SCHEDULER_SLICE_FIXTURES, "slice_reader.adm")),
        File.read(File.join(SCHEDULER_SLICE_FIXTURES, "slice_reader.c")),
        scheduler_selectors: [] of Int32, replay: true, compare_native: true,
        interposer: File.join(SCHEDULER_SLICE_FIXTURES, "heap_observe.c"))
    end
  end
end
