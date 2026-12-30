require "../support/hosted_cleanup"

private WRITE_MOVE_FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler/write_move")

describe "replayed write_all task-owned slices" do
  {"debug", "release"}.each do |mode|
    it "moves an offset slice, cancels a parked writer, and preserves typed failures in #{mode}" do
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
        File.read(File.join(WRITE_MOVE_FIXTURES, "main.adm")),
        File.read(File.join(WRITE_MOVE_FIXTURES, "../write_move.c")),
        modules: {
          "worker.adm" => File.read(File.join(WRITE_MOVE_FIXTURES, "worker.adm")),
        },
        scheduler_selectors: [] of Int32, replay: true,
        interposer: File.join(__DIR__, "fixtures/hosted_scheduler/heap_observe.c"))
    end
  end
end
