require "../support/hosted_cleanup"

describe "scheduler profile admission" do
  {"fun ordinary() : Int32 no alloc\n 42\nend\n",
   "fun scheduled() : Int32\n sleep_ms(2)\n 42\nend\n",
   "def helper() : Int32 no alloc\n 42\nend\nfun unmarked() : Int32\n task = spawn helper()\n task.join\nend\n"}.each do |source|
    it "refuses a program outside a named scheduled no alloc export for #{source.lines.first}" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("scheduler-profile-admission") do |directory|
        root = File.join(directory, "main.adm")
        File.write(root, source)
        snapshot = AdamasV2::SpecSupport::HostedCleanup.session(directory).run(root_path: root)
        snapshot.readiness.ready_for_semantic_phase?.should be_true

        compiler = AdamasV2::NativeSliceCompiler.new(
          AdamasV2::SpecSupport.toolchain_manifest_path,
          scheduler_profile: true,
        )
        result = compiler.compile(snapshot, File.join(directory, "out"), AdamasV2::PinnedCrystalProfileLock::TARGET, "debug")

        result.success?.should be_false
        result.diagnostic.not_nil!.message.should contain("scheduler profile")
        Dir.children(directory).should eq(["main.adm"])
      end
    end
  end

  it "rejects profile plus replay through the direct compiler API before publishing" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("scheduler-profile-replay") do |directory|
      root = File.join(directory, "main.adm")
      File.write(root, "fun scheduled() : Int32 no alloc\n sleep_ms(2)\n 42\nend\n")
      snapshot = AdamasV2::SpecSupport::HostedCleanup.session(directory).run(root_path: root)
      snapshot.readiness.ready_for_semantic_phase?.should be_true

      compiler = AdamasV2::NativeSliceCompiler.new(
        AdamasV2::SpecSupport.toolchain_manifest_path,
        scheduler_replay: true,
        scheduler_profile: true,
      )
      result = compiler.compile(snapshot, File.join(directory, "out"), AdamasV2::PinnedCrystalProfileLock::TARGET, "debug")

      result.success?.should be_false
      result.diagnostic.not_nil!.message.should eq("scheduler profile cannot be combined with scheduler replay")
      Dir.children(directory).should eq(["main.adm"])
    end
  end

  it "refuses revision-only compilation before creating an output" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("scheduler-profile-revision") do |directory|
      revision = AdamasV2::SourceRevision.capture(
        AdamasV2::SourceUnitKey.new("scheduler-profile-revision", "mem://scheduler-profile/main.cr", "scheduler-profile-root"),
        "fun scheduled() : Int32 no alloc\n sleep_ms(2)\n 42\nend\n".to_slice,
      )
      compiler = AdamasV2::NativeSliceCompiler.new(
        AdamasV2::SpecSupport.toolchain_manifest_path,
        scheduler_profile: true,
      )
      result = compiler.compile(revision, File.join(directory, "out"), AdamasV2::PinnedCrystalProfileLock::TARGET, "debug")

      result.success?.should be_false
      result.diagnostic.not_nil!.message.should eq("scheduler profile requires a sealed Adamas scheduler export")
      Dir.children(directory).should be_empty
    end
  end
end
