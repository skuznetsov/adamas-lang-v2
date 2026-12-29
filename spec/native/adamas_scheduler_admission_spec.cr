require "../support/hosted_cleanup"

describe "hosted scheduler descriptor admission" do
  {"debug", "release"}.each do |mode|
    it "checks descriptor capabilities and readiness before transfer in #{mode}" do
      path = File.join(__DIR__, "fixtures/hosted_scheduler/admission")
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", File.read("#{path}.adm"), File.read("#{path}.c"))
    end
  end

  it "batches only descriptor parameters and preserves rejected prefixes and interrupted watches" do
    source = <<-'ADM'
      fun batch(a : BorrowedInt32, b : BorrowedInt32, seed : Int32, c : BorrowedInt32, d : BorrowedInt32) : Int32
        x = a.await_bytes(1)
        y = b.await_bytes(1)
        z = c.await_bytes(1)
        w = d.await_bytes(1)
        seed + x + y + z + w
      end
      ADM
    client = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/admission_batch.c"))
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client)
  end
end
