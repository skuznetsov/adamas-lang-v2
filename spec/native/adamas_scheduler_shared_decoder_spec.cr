require "../support/shared_decoder"

private SHARED_DECODER_FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler/shared_decoder")

describe "shared decoder clients" do
  {"debug", "release"}.each do |mode|
    it "links host, stream, and replay objects with allocation-free parity in #{mode}" do
      AdamasV2::SpecSupport::SharedDecoder.check(mode, SHARED_DECODER_FIXTURES)
    end
  end
end
