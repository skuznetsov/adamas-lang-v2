require "../support/hosted_cleanup"

private SCHEDULER_FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler")

describe "hosted scheduler descriptor ownership" do
  {"debug", "release"}.each do |mode|
    {"duplex", "direct", "cancel", "deadlock", "events"}.each do |name|
      it "runs #{name} with real descriptors in #{mode}" do
        source = File.read(File.join(SCHEDULER_FIXTURES, "#{name}.adm"))
        client = File.read(File.join(SCHEDULER_FIXTURES, "#{name}.c"))
        AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", source, client)
      end
    end
    it "exposes the scheduler ABI to a C++17 client in #{mode}" do
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "cpp",
        File.read(File.join(SCHEDULER_FIXTURES, "duplex.adm")),
        File.read(File.join(SCHEDULER_FIXTURES, "duplex.c")))
    end
  end
end
