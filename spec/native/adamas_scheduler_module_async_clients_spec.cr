require "../support/hosted_cleanup"

private MODULE_ASYNC_CLIENT_FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler")

describe "exported async workers in native scheduler clients" do
  {"debug", "release"}.each do |mode|
    it "preserves slice_reports with an exported async worker and imported types in native and replay #{mode}" do
      fixture = File.join(MODULE_ASYNC_CLIENT_FIXTURES, "module_async")
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
        File.read(File.join(fixture, "main.adm")),
        File.read(File.join(MODULE_ASYNC_CLIENT_FIXTURES, "slice_reports.c")),
        modules: {
          "worker.adm"  => File.read(File.join(fixture, "worker.adm")),
          "decoder.adm" => File.read(File.join(fixture, "decoder.adm")),
          "types.adm"   => File.read(File.join(fixture, "types.adm")),
        },
        scheduler_selectors: [] of Int32, replay: true, compare_native: true,
        interposer: File.join(MODULE_ASYNC_CLIENT_FIXTURES, "heap_observe.c"))
    end

    it "cancels after two imported async workers take ownership of three descriptors in #{mode}" do
      fixture = File.join(MODULE_ASYNC_CLIENT_FIXTURES, "module_async")
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
        File.read(File.join(fixture, "cancel_main.adm")),
        File.read(File.join(fixture, "cancel_forward.c")),
        modules: {
          "outer.adm" => File.read(File.join(fixture, "outer.adm")),
          "inner.adm" => File.read(File.join(fixture, "inner.adm")),
        },
        scheduler_selectors: [] of Int32, replay: true, compare_native: true,
        interposer: File.join(MODULE_ASYNC_CLIENT_FIXTURES, "heap_observe.c"))
    end
  end
end
