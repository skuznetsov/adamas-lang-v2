require "../support/hosted_cleanup"

private SCHEDULER_SCOPE_IO_FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler")

describe "structured no alloc scheduler scope cancellation" do
  {"debug", "release"}.each do |mode|
    it "cascades cancellation to blocked descendant I/O and reuses later scopes in #{mode}" do
      path = File.join(SCHEDULER_SCOPE_IO_FIXTURES, "scoped_io")
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
        File.read("#{path}.adm"), File.read("#{path}.c"),
        scheduler_selectors: [362, 363, 396, 399, 406, 417, -4, -89])
    end
  end
end
