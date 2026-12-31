require "../support/hosted_cleanup"

private PARSE_FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler")

describe "allocation-free numeric parsing" do
  {"debug", "release"}.each do |mode|
    {"parse_numbers", "parse_roundtrip"}.each do |fixture|
      it "checks #{fixture} through the hosted C client in #{mode}" do
        AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
          File.read(File.join(PARSE_FIXTURES, "#{fixture}.adm")),
          File.read(File.join(PARSE_FIXTURES, "#{fixture}.c")),
          scheduler_selectors: [] of Int32)
      end
    end
  end
end
