require "../support/hosted_cleanup"

describe "G6d multiple generic owner lifetime" do
  root = File.join(__DIR__, "fixtures/hosted_scheduler")

  {"debug", "release"}.each do |mode|
    it "tracks each ByteBuffer through constructor failure, field move and inline OOM (#{mode})" do
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
        File.read(File.join(root, "multi_owner_lifetime.adm")),
        File.read(File.join(root, "multi_owner_lifetime.c")),
        interposer: File.join(root, "multi_owner_heap.c"))
    end
  end
end
