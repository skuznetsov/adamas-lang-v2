require "./hosted_cleanup"

module AdamasV2::SpecSupport::ScheduledModules
  def self.with_project(main, dependencies, &)
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("scheduler-module") do |dir|
      File.write(File.join(dir, "main.adm"), main)
      dependencies.each { |name, text| File.write(File.join(dir, "#{name}.adm"), text) }
      session = AdamasV2::SpecSupport::HostedCleanup.session(dir, project: true)
      capture = -> {
        snapshot = session.run(root_path: File.join(dir, "main.adm"))
        snapshot.readiness.ready_for_semantic_phase?.should be_true, snapshot.diagnostics.first?.try(&.message)
        snapshot
      }
      yield dir, capture
    end
  end

  def self.check(dir, snapshot, *, issue = nil, file = "main", code = "InvalidType")
    compiler = AdamasV2::NativeSliceCompiler.new(AdamasV2::SpecSupport.toolchain_manifest_path)
    {"debug", "release"}.each do |mode|
      output = File.join(dir, issue ? "refused-#{mode}" : "build-#{mode}")
      result = compiler.compile(snapshot, output, AdamasV2::PinnedCrystalProfileLock::TARGET, mode, harness: true)
      if issue
        result.success?.should be_false, issue
        File.exists?(output).should be_false
        diagnostic = result.diagnostic.not_nil!
        diagnostic.code.to_s.should eq(code), diagnostic.message
        diagnostic.message.should contain(issue)
        unit = snapshot.sources.units.values.find { |u| u.canonical_absolute_path == File.join(dir, "#{file}.adm") }.not_nil!
        diagnostic.range.as(AdamasV2::SourceSpan).validate_for!(unit.revision)
      else
        result.success?.should be_true, result.diagnostic.try(&.message)
        log = IO::Memory.new
        Process.run(result.executable_path.not_nil!, output: log, error: log).success?.should be_true, log.to_s
        log.to_s.should eq("VALUE 42\n")
      end
    end
  end
end
