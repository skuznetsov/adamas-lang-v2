require "../support/hosted_cleanup"

private SCHEDULER_SLICE_MOVE_FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler")

describe "task-local byte slices across pool compaction" do
  {"debug", "release"}.each do |mode|
    it "handles normal release and cancellation of either buffer owner in #{mode}" do
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
        File.read(File.join(SCHEDULER_SLICE_MOVE_FIXTURES, "slice_move.adm")),
        File.read(File.join(SCHEDULER_SLICE_MOVE_FIXTURES, "slice_move.c")),
        scheduler_selectors: [] of Int32, replay: true, compare_native: true,
        interposer: File.join(SCHEDULER_SLICE_MOVE_FIXTURES, "heap_observe.c"))
    end
  end
end
