require "../support/hosted_cleanup"

private PROFILE_FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler")

describe "native scheduler execution profile" do
  {"debug", "release"}.each do |mode|
    it "measures ready and blocked I/O without adding imports or allocating in #{mode}" do
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
        File.read(File.join(PROFILE_FIXTURES, "profile.adm")),
        File.read(File.join(PROFILE_FIXTURES, "profile.c")),
        scheduler_selectors: [362, 363, 396, 397, 399, 406, 417], profile: true,
        interposer: File.join(PROFILE_FIXTURES, "heap_observe.c"))
    end
  end

  it "publishes partial counts on checked overflow without running the rest of the loop" do
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        struct elision_profile_result out = {0};
        if (elision_profile(INT32_MAX, 2, &out) != ELISION_PROFILE_OVERFLOW) return 1;
        if (out.value || !out.metrics.dispatches || out.metrics.completed) return 2;
        for (int i = 0; i < ELISION_PROFILE_SITES; ++i) {
          if (elision_profile_lines[i] == 18 && out.metrics.site_hits[i]) return 3;
        }
        return 0;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c",
      File.read(File.join(PROFILE_FIXTURES, "elision.adm")), client,
      scheduler_selectors: [] of Int32, profile: true)
  end

  {
    {"elision", "1, 96", -875232, 0, 0, 16},
    {"parallel_await", "1", 40004, 8, 4, 30},
    {"typed_elision", "-73", -6373, 1, 0, 12},
  }.each do |name, arguments, value, spawned, cancelled, visited|
    it "reports executed statements after #{name} lowering and preserves native task counts" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("profile-json") do |dir|
        path = File.join(dir, "profile.json")
        source = File.read(File.join(PROFILE_FIXTURES, "#{name}.adm")).gsub("\n", "\r\n")
        client = <<-CPP
          #define ADAMAS_PROFILE_STDIO 1
          #include "scalar_export.h"
          int main() {
            struct #{name}_profile_result out = {};
            if (#{name}_profile(#{arguments}, &out) || out.value != #{value}) return 1;
            FILE *stream = fopen(#{path.inspect}, "w");
            if (!stream || #{name}_profile_write_json(stream, &out)) return 2;
            return fclose(stream) != 0;
          }
          CPP
        AdamasV2::SpecSupport::HostedCleanup.check("release", "cpp", source, client,
          scheduler_selectors: [] of Int32, profile: true)
        report = JSON.parse(File.read(path))
        report["schema"].as_i.should eq(1)
        report["export"].as_s.should eq("#{name}_profile")
        report["source_sha256"].as_s.should eq(Digest::SHA256.hexdigest(source))
        report["spawned"].as_i.should eq(spawned)
        report["cancelled"].as_i.should eq(cancelled)
        report["completed"].as_i.should eq(1 + spawned - cancelled)
        report["saturated"].as_i.should eq(0)
        report["poll_calls"].as_i.should eq(0)
        %w(signals dormant active progress errors useful interrupts slots validations
          commits committed_steps validation_useful).each do |key|
          report["nonblocking_#{key}"].as_i.should eq(0)
        end
        sites = report["sites"].as_a
        sites.sum { |site| site[1].as_i64 }.should eq(report["dispatches"].as_i64)
        sites.select { |site| site[0].as_i == visited }.sum { |site| site[1].as_i64 }.should be > 0
      end
    end
  end
end
