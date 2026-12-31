require "../support/hosted_cleanup"

private SCHEDULER_SPLIT_FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler")

describe "synchronous borrowed split and lines" do
  {"debug", "release"}.each do |mode|
    it "iterates bounded byte views in #{mode}" do
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
        File.read(File.join(SCHEDULER_SPLIT_FIXTURES, "split_borrowed.adm")),
        File.read(File.join(SCHEDULER_SPLIT_FIXTURES, "split_borrowed.c")),
        scheduler_selectors: [] of Int32)
    end
  end
end
