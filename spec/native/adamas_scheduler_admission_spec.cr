require "../support/hosted_cleanup"

describe "hosted scheduler descriptor admission" do
  {"debug", "release"}.each do |mode|
    it "checks descriptor capabilities and readiness before transfer in #{mode}" do
      path = File.join(__DIR__, "fixtures/hosted_scheduler/admission")
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", File.read("#{path}.adm"), File.read("#{path}.c"))
    end
  end
end
