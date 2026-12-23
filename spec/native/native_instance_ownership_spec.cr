require "../support/native_instance_program"
require "../support/toolchain_manifest"

private def with_ownership_profile(profile : String, & : AdamasV2::NativeInstanceRuntimeFacts ->) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("ownership-profile") do |scratch|
    manifest = JSON.parse(File.read(AdamasV2::SpecSupport.toolchain_manifest_path))
    manifest["native_instance_runtime"].as_h["profile_id"] = JSON::Any.new(profile)
    path = File.join(scratch, "toolchain-manifest.json")
    File.write(path, manifest.to_json)
    yield AdamasV2::NativeInstanceRuntimeFacts.load(path)
  end
end

private def ownership_fixture(name : String)
  File.realpath(File.join(__DIR__, "fixtures", name))
end

describe AdamasV2::NativeInstanceOwnership do
  it "requires the hybrid profile and schedules direct scalar owners through join" do
    _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(ownership_fixture("instance-bridge-thread-publication"), "ownership-join")
    with_ownership_profile("bdwgc-8.2.12-scanned-instance-v1") do |facts|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
      AdamasV2::NativeInstanceOwnership.build(plan).should be_nil
    end
    with_ownership_profile("bdwgc-8.2.12-hybrid-arc-v1") do |facts|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
      proof = AdamasV2::NativeInstanceOwnership.build(plan).not_nil!
      instructions = program.instructions
      joined = instructions.index!(&.is_a?(AdamasV2::ProjectNativeInstanceJoinedThreadInstruction))
      proof.atomic?(0).should be_false
      proof.atomic?(1).should be_true
      drops = [] of Tuple(Int32, Int32, Int32)
      instructions.size.times do |index|
        proof.each_drop(index) { |id, aliases| drops << {index, id, aliases} }
      end
      drops.should contain({joined, 1, 1})
      drops.count { |_, id, _| id == 0 }.should eq(1)
      drops.count { |_, id, _| id == 1 }.should eq(1)
      proof.each_drop(-1) { raise "unexpected negative drop" }
      proof.each_drop(instructions.size) { raise "unexpected out-of-range drop" }
    end
  end

  it "rejects reference-bearing objects and indirect thread captures" do
    {"instance-bridge-mixed-locals", "instance-bridge-thread-forward"}.each do |fixture|
      _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(ownership_fixture(fixture), "ownership-reject-#{fixture}")
      with_ownership_profile("bdwgc-8.2.12-hybrid-arc-v1") do |facts|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
        AdamasV2::NativeInstanceOwnership.build(plan).should be_nil
      end
    end
  end

  it "rejects scalar field mutation and counts aliases at the final use" do
    source = <<-CRYSTAL
      class Counter
        def initialize(@value : ::Int32)
        end

        def bump(delta : ::Int32) : ::Int32
          @value &+ delta
        end
      end

      first = Counter.new(7)
      second = first
      third = second
      puts(third.bump(1))
      puts(first.bump(2))
      CRYSTAL
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("ownership-source") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(scratch, "ownership-alias")
      with_ownership_profile("bdwgc-8.2.12-hybrid-arc-v1") do |facts|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
        proof = AdamasV2::NativeInstanceOwnership.build(plan).not_nil!
        drops = [] of Tuple(Int32, Int32)
        program.instructions.size.times do |index|
          proof.each_drop(index) { |id, aliases| drops << {id, aliases} }
        end
        drops.should eq([{0, 2}])
      end
    end
    _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(ownership_fixture("instance-bridge-field-sequence"), "ownership-mutation")
    with_ownership_profile("bdwgc-8.2.12-hybrid-arc-v1") do |facts|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
      AdamasV2::NativeInstanceOwnership.build(plan).should be_nil
    end
  end

  it "refuses a stale plan even when the profile would otherwise fall back" do
    _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(ownership_fixture("instance-bridge-basic"), "ownership-stale")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("ownership-stale") do |scratch|
      path = File.join(scratch, "toolchain-manifest.json")
      File.write(path, File.read(AdamasV2::SpecSupport.toolchain_manifest_path))
      facts = AdamasV2::NativeInstanceRuntimeFacts.load(path)
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
      File.write(path, "changed")
      expect_raises(AdamasV2::ProjectNativeInstanceEmissionPlanError) do
        AdamasV2::NativeInstanceOwnership.build(plan)
      end
    end
  end

  it "keeps a finalizable class on the GC path" do
    source = File.read(File.join(ownership_fixture("instance-bridge-thread-publication"), "main.cr"))
    source = source.sub("  def initialize", "  def finalize : ::Int32\n    0\n  end\n\n  def initialize")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("ownership-finalizer") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(scratch, "ownership-finalizer")
      with_ownership_profile("bdwgc-8.2.12-hybrid-arc-v1") do |facts|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
        AdamasV2::NativeInstanceOwnership.build(plan).should be_nil
      end
    end
  end
end
