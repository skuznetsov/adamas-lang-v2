require "../support/hosted_cleanup"

private REACTOR_FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler")

describe "persistent scheduler readiness" do
  {"debug", "release"}.each do |mode|
    it "reuses a single watch through repeated socket handoffs without heap effects in #{mode}" do
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
        File.read(File.join(REACTOR_FIXTURES, "reactor.adm")),
        File.read(File.join(REACTOR_FIXTURES, "reactor.c")),
        scheduler_selectors: [362, 363, 396, 397, 399, 406, 417], profile: true,
        interposer: File.join(REACTOR_FIXTURES, "heap_observe.c"))
    end
  end

  it "orders reversed kernel batches and rejects stale tags, partial changes and lost descriptors" do
    manifest = JSON.parse(File.read(AdamasV2::SpecSupport.toolchain_manifest_path))
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("reactor-state") do |directory|
      executable = File.join(directory, "probe")
      args = manifest["link_arguments"].as_a.map(&.as_s.sub(/\A-fuse-ld=/, "--ld-path="))
      args += %w(-std=c11 -O2 -Wall -Wextra -Werror -Wno-unused-function)
      args += ["-I", File.expand_path("../../src/adamas_v2/native/scheduler", __DIR__),
               File.join(__DIR__, "fixtures/hosted_scheduler/reactor_state.c"), "-o", executable]
      log = IO::Memory.new
      Process.run(manifest["tools"]["clang"]["path"].as_s, args, output: log, error: log).success?.should be_true, log.to_s
      Process.run(executable, output: log, error: log).success?.should be_true, log.to_s
    end
  end
end
