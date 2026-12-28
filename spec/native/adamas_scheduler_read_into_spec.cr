require "../support/hosted_cleanup"

private SCHEDULER_READ_INTO_FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler")

describe "no alloc scheduler read_into buffers" do
  {"debug", "release"}.each do |mode|
    it "reads high-bit bytes across partial reads, reuses the buffer and reports EOF in #{mode}" do
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
        File.read(File.join(SCHEDULER_READ_INTO_FIXTURES, "read_into.adm")),
        File.read(File.join(SCHEDULER_READ_INTO_FIXTURES, "read_into.c")),
        scheduler_selectors: [] of Int32, replay: true, compare_native: true,
        interposer: File.join(SCHEDULER_READ_INTO_FIXTURES, "heap_observe.c"))
    end
  end
end
