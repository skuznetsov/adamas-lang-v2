require "../support/hosted_cleanup"

private PAIR_FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler")

describe "scheduler byte conversion pairs" do
  {"debug", "release"}.each do |mode|
    it "writes UTF-8 and binary pairs into caller storage without allocating in #{mode}" do
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
        File.read(File.join(PAIR_FIXTURES, "pair_into.adm")),
        File.read(File.join(PAIR_FIXTURES, "pair_into.c")),
        interposer: File.join(PAIR_FIXTURES, "heap_peak_interpose.c"))
    end

    it "checks the late UTF-8 result against the destination in #{mode}" do
      client = <<-C
        #include "scalar_export.h"
        int main(void) {
          struct pair_late_result out;
          if (pair_late(0, &out) || out.value != 122 || out.detail || out.cleanup) return 1;
          if (pair_late(1, &out) || out.value != -9 || out.detail || out.cleanup) return 2;
          if (pair_late(2, &out) != PAIR_LATE_INVALID || out.detail != 1 || out.cleanup) return 3;
          return 0;
        }
        C
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
        File.read(File.join(PAIR_FIXTURES, "pair_late.adm")), client)
    end

    it "clears a valid prefix after an into target is too small in #{mode}" do
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
        File.read(File.join(PAIR_FIXTURES, "pair_small.adm")),
        File.read(File.join(PAIR_FIXTURES, "pair_small.c")),
        interposer: File.join(PAIR_FIXTURES, "heap_peak_interpose.c"))
    end

    it "checks owned copies, empty capacity, allocation lifetime, and typed OOM in #{mode}" do
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
        File.read(File.join(PAIR_FIXTURES, "pair_owned.adm")),
        File.read(File.join(PAIR_FIXTURES, "pair_owned.c")),
        interposer: File.join(PAIR_FIXTURES, "heap_peak_interpose.c"))
    end
  end
end
