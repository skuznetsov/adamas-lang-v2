require "../support/hosted_cleanup"

describe "typed scheduled worker results" do
  {"debug", "release"}.each do |mode|
    it "carries typed values through joins and collectors in native and replay #{mode}" do
      path = File.join(__DIR__, "fixtures/hosted_scheduler")
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
        File.read(File.join(path, "results.adm")),
        File.read(File.join(path, "results.c")),
        scheduler_selectors: [] of Int32, replay: true, compare_native: true,
        interposer: File.join(path, "heap_observe.c"))
    end
  end
end
