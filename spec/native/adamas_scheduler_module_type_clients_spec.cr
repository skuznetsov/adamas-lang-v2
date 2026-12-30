require "../support/hosted_cleanup"

private MODULE_TYPE_CLIENT_FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler")

describe "imported types in native scheduler clients" do
  {"debug", "release"}.each do |mode|
    it "carries exported struct and failure types through a borrowed-slice decoder in native and replay #{mode}" do
      fixture = File.join(MODULE_TYPE_CLIENT_FIXTURES, "module_reports")
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
        File.read(File.join(fixture, "main.adm")),
        File.read(File.join(MODULE_TYPE_CLIENT_FIXTURES, "slice_reports.c")),
        modules: {
          "decoder.adm" => File.read(File.join(fixture, "decoder.adm")),
          "types.adm"   => File.read(File.join(fixture, "types.adm")),
        },
        scheduler_selectors: [] of Int32, replay: true, compare_native: true,
        interposer: File.join(MODULE_TYPE_CLIENT_FIXTURES, "heap_observe.c"))
    end
  end

  {"debug", "release"}.each do |mode|
    it "preserves union and structured task outcomes after moving results types into an imported module in #{mode}" do
      source = File.read(File.join(MODULE_TYPE_CLIENT_FIXTURES, "results.adm"))
      declarations, body = source.split("def tuple_value", 2)
      exported_types = declarations
        .sub(/^enum /m, "export enum ")
        .sub(/^struct /m, "export struct ")
      root = "import \"./types\"\ndef tuple_value#{body}"

      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", root,
        File.read(File.join(MODULE_TYPE_CLIENT_FIXTURES, "results.c")),
        modules: {"types.adm" => exported_types},
        scheduler_selectors: [] of Int32, replay: true, compare_native: true,
        interposer: File.join(MODULE_TYPE_CLIENT_FIXTURES, "heap_observe.c"))
    end
  end
end
