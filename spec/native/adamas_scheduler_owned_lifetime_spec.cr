require "../support/hosted_cleanup"

describe "ByteBuffer lifetime across scheduled exits" do
  root = File.join(__DIR__, "fixtures/hosted_scheduler")
  observe = File.join(root, "heap_observe.c")
  {"debug", "release"}.each do |mode|
    it "drops one owner on success, typed errors, cancellation and fatal exits (#{mode})" do
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", File.read(File.join(root, "owned_lifetime.adm")),
        File.read(File.join(root, "owned_lifetime.c")), interposer: observe)
    end

    it "hands off after admission and releases once on cancellation, slot reuse or a full scheduler (#{mode})" do
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", File.read(File.join(root, "owned_transfer.adm")),
        File.read(File.join(root, "owned_transfer.c")), interposer: File.join(root, "owned_heap.c"))
    end

    it "reclaims on each lexical exit without a descriptor or an I/O operation (#{mode})" do
      client = <<-C
        #include "scalar_export.h"
        extern uint64_t heap_observed_allocations(void);
        extern uint64_t heap_observed_releases(void);
        int main(void) {
          struct owned_blocks_result out = {0};
          uint64_t a = heap_observed_allocations(), f = heap_observed_releases();
          if (owned_blocks(-7, &out) || out.value != -6 || out.cleanup) return 1;
          if (heap_observed_allocations() != a || heap_observed_releases() != f) return 2;
          if (owned_blocks(8192, &out) || out.value != 3 * 8192 + 17 || out.cleanup) return 3;
          return heap_observed_allocations() != a + 7 || heap_observed_releases() != f + 7;
        }
        C
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", File.read(File.join(root, "owned_blocks.adm")),
        client, interposer: observe)
    end
  end
end
