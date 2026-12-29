require "../support/hosted_cleanup"

describe "native scheduler I/O sampling turns" do
  it "checks controlled reactor samples and rollback at the real scheduler boundary" do
    manifest = JSON.parse(File.read(AdamasV2::SpecSupport.toolchain_manifest_path))
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("io-sampling-state") do |directory|
      executable = File.join(directory, "probe")
      args = manifest["link_arguments"].as_a.map(&.as_s.sub(/\A-fuse-ld=/, "--ld-path="))
      args += %w(-std=c11 -O2 -Wall -Wextra -Werror -Wno-unused-function)
      args += ["-I", File.expand_path("../../src/adamas_v2/native/scheduler", __DIR__),
               File.join(__DIR__, "fixtures/hosted_scheduler/io_sampling_state.c"), "-o", executable]
      log = IO::Memory.new
      Process.run(manifest["tools"]["clang"]["path"].as_s, args,
        output: log, error: log).success?.should be_true, log.to_s
      Process.run(executable, output: log, error: log).success?.should be_true, log.to_s
    end
  end
end
