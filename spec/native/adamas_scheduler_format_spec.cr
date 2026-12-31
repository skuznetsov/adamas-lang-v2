require "../support/hosted_cleanup"

private FORMAT_FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler")

describe "scheduled formatting" do
  {"debug", "release"}.each do |mode|
    {
      "format_into"  => "formats runtime and typed integers plus UTF-8 into caller storage without allocating",
      "format_small" => "withdraws the prefix without touching old bytes on TooSmall and allows reuse",
      "format_owned" => "returns exact-capacity owners and recovers from typed OOM without leaking",
      "format_wait"  => "cancels suspended operands before allocating or modifying the destination",
    }.each do |fixture, behavior|
      it "#{behavior} in #{mode}" do
        AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
          File.read(File.join(FORMAT_FIXTURES, "#{fixture}.adm")),
          File.read(File.join(FORMAT_FIXTURES, "#{fixture}.c")),
          interposer: File.join(FORMAT_FIXTURES, "heap_peak_interpose.c"))
      end
    end
  end
end
