require "../support/hosted_cleanup"

describe "G6c generic noncopyable owner lifetime" do
  root = File.join(__DIR__, "fixtures/hosted_scheduler")

  {"debug", "release"}.each do |mode|
    it "drops a wrapped ByteBuffer once on success, typed errors, cancellation and fatal exits (#{mode})" do
      original_client = File.read(File.join(root, "owned_lifetime.c"))
      client = original_client.sub("run(0, 3, 0xfe9d);", "run(0, 3, 0xfea2);")
      client.should contain("run(0, 3, 0xfea2);")
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", File.read(File.join(root, "generic_owner_lifetime.adm")),
        client, interposer: File.join(root, "heap_observe.c"))
    end

    it "moves a wrapped owner through task admission, cancellation, slot reuse and allocation failure (#{mode})" do
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", File.read(File.join(root, "generic_owner_transfer.adm")),
        File.read(File.join(root, "owned_transfer.c")), interposer: File.join(root, "owned_heap.c"))
    end
  end
end
