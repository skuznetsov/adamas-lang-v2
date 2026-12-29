require "./hosted_cleanup"

module AdamasV2::SpecSupport
  # Keep the controlled host and LLVM mutation probes on the actual layout
  # emitted for the profiled reactor, including the variable site array.
  def self.scheduler_probe_profile(directory : String) : Array(String)
    root = File.join(directory, "main.adm")
    File.write(root, File.read(File.join(__DIR__, "../native/fixtures/hosted_scheduler/reactor.adm")))
    snapshot = HostedCleanup.session(directory).run(root_path: root)
    compiler = AdamasV2::NativeSliceCompiler.new(toolchain_manifest_path, scheduler_profile: true)
    result = compiler.compile(snapshot, File.join(directory, "out"), AdamasV2::PinnedCrystalProfileLock::TARGET, "debug")
    result.success?.should be_true, result.diagnostic.try(&.message)
    %w(-DAD_PROFILE=1 -DAD_METRICS=reactor_profile_counters -DAD_SITES=REACTOR_PROFILE_SITES) +
      ["-I", File.dirname(result.export_paths.not_nil![:header_path])]
  end
end
