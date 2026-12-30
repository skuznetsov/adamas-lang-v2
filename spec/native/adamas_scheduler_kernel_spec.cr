require "spec"
require "json"
require "../../src/adamas_v2"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

describe "Darwin arm64 scheduler kernel boundary" do
  {"-O0", "-O2"}.each do |level|
    it "checks error returns, interrupted poll, page bounds and timebase conversion at #{level}" do
      manifest = JSON.parse(File.read(AdamasV2::SpecSupport.toolchain_manifest_path))
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("scheduler-kernel") do |directory|
        executable = File.join(directory, "probe")
        clang = manifest["tools"]["clang"]["path"].as_s
        args = manifest["link_arguments"].as_a.map(&.as_s.sub(/\A-fuse-ld=/, "--ld-path="))
        args += %w(-std=c11 -Wall -Wextra -Werror -fstack-protector-all -fno-builtin)
        args += [level, "-I", File.expand_path("../../src/adamas_v2/native/scheduler", __DIR__),
                 File.join(__DIR__, "fixtures/hosted_scheduler/kernel_probe.c"), "-o", executable]
        log = IO::Memory.new
        Process.run(clang, args, output: log, error: log).success?.should be_true, log.to_s
        Process.run(executable, output: log, error: log).success?.should be_true, log.to_s
      end
    end
  end
end
