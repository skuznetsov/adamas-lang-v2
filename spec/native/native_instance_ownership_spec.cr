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

private def check_collector_fallback(plan : AdamasV2::ProjectNativeInstanceEmissionPlan)
  direct = AdamasV2::LLVMNativeInstanceEmitter.emit_with_runtime(plan)
  direct[:requires_collector].should be_true
  direct[:ir].should contain("@GC_malloc")
  request = AdamasV2::LLVMNativeInstanceEmitter.emit_with_runtime(plan, AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership)
  request.should eq(direct)
end

describe AdamasV2::NativeInstanceOwnership do
  it "requires the hybrid profile and schedules direct scalar owners through join" do
    _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(ownership_fixture("instance-bridge-thread-publication"), "ownership-join")
    with_ownership_profile("bdwgc-8.2.12-scanned-instance-v1") do |facts|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
      AdamasV2::NativeInstanceOwnership.build(plan).should be_nil
      check_collector_fallback(plan)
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

  it "rejects mutable method-local objects and indirect thread captures" do
    {"instance-bridge-mixed-locals", "instance-bridge-thread-forward"}.each do |fixture|
      _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(ownership_fixture(fixture), "ownership-reject-#{fixture}")
      with_ownership_profile("bdwgc-8.2.12-hybrid-arc-v1") do |facts|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
        AdamasV2::NativeInstanceOwnership.build(plan).should be_nil
        check_collector_fallback(plan)
      end
    end
  end

  it "tracks borrowed self and argument results through chains and named aliases" do
    source = <<-CRYSTAL
      class Node
        def initialize(@value : ::Int32)
        end

        def keep(other : ::Node) : ::Node
          self
        end

        def pick(other : ::Node) : ::Node
          other
        end

        def value(delta : ::Int32) : ::Int32
          @value &+ delta
        end
      end

      first = Node.new(11)
      second = Node.new(37)
      third = Node.new(71)
      selected = first.keep(second).pick(third)
      alias_node = selected
      puts(alias_node.value(1))
      puts(first.value(2))
      CRYSTAL
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("ownership-borrowed") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(scratch, "ownership-borrowed")
      with_ownership_profile("bdwgc-8.2.12-hybrid-arc-v1") do |facts|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
        proof = AdamasV2::NativeInstanceOwnership.build(plan).not_nil!
        keep, pick, selected_value, first_value = program.invocations
        proof.origin(AdamasV2::ProjectNativeInstanceResultRef.new(keep.result_id)).should eq(0)
        proof.origin(AdamasV2::ProjectNativeInstanceResultRef.new(pick.result_id)).should eq(2)
        proof.origin(AdamasV2::ProjectNativeInstanceRootRef.new(1)).should eq(1)
        expect_raises(AdamasV2::ProjectNativeInstanceEmissionPlanError) do
          proof.origin(AdamasV2::ProjectNativeInstanceResultRef.new(selected_value.result_id))
        end
        expect_raises(AdamasV2::ProjectNativeInstanceEmissionPlanError) do
          proof.origin(AdamasV2::ProjectNativeInstanceRootRef.new(99))
        end
        drops = {} of Int32 => Tuple(Int32, Int32)
        program.instructions.each_with_index do |_, index|
          proof.each_drop(index) { |id, aliases| drops[id] = {index, aliases} }
        end
        instructions = program.instructions
        drops[1][0].should eq(instructions.index!(keep))
        drops[2][0].should eq(instructions.index!(selected_value))
        drops[0][0].should eq(instructions.index!(first_value))
        drops[2][1].should eq(instructions.count { |item| item.is_a?(AdamasV2::ProjectNativeInstanceAliasInstruction) })
        drops[0][1].should eq(0)
        drops[1][1].should eq(0)
      end
    end
  end

  it "keeps a forwarded construction alive through a joined capture" do
    source = <<-CRYSTAL
      class Counter
        def initialize(@value : ::Int32)
        end

        def pick(other : ::Counter) : ::Counter
          other
        end

        def bump(delta : ::Int32) : ::Int32
          @value &+ delta
        end
      end

      first = Counter.new(11)
      second = Counter.new(37)
      selected = first.pick(second)
      result = 0
      ::Thread.new { result = selected.bump(1) }.join
      puts(result)
      puts(first.bump(2))
      CRYSTAL
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("ownership-borrowed-join") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(scratch, "ownership-borrowed-join")
      with_ownership_profile("bdwgc-8.2.12-hybrid-arc-v1") do |facts|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
        proof = AdamasV2::NativeInstanceOwnership.build(plan).not_nil!
        joined = program.instructions.index!(&.is_a?(AdamasV2::ProjectNativeInstanceJoinedThreadInstruction))
        proof.atomic?(0).should be_false
        proof.atomic?(1).should be_true
        drops = [] of Tuple(Int32, Int32)
        proof.each_drop(joined) { |id, aliases| drops << {id, aliases} }
        drops.should eq([{1, 1}])
      end
    end
  end

  it "resolves computed reference arguments without retaining borrowed temporaries" do
    source = <<-CRYSTAL
      class Node
        def initialize(@value : ::Int32)
        end

        def keep(other : ::Node) : ::Node
          self
        end

        def pick(other : ::Node) : ::Node
          other
        end

        def value(delta : ::Int32) : ::Int32
          @value &+ delta
        end
      end

      first = Node.new(11)
      second = Node.new(37)
      third = Node.new(71)
      selected = first.pick(second.keep(third))
      puts(selected.value(1))
      CRYSTAL
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("ownership-borrowed-argument") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(scratch, "ownership-borrowed-argument")
      with_ownership_profile("bdwgc-8.2.12-hybrid-arc-v1") do |facts|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
        proof = AdamasV2::NativeInstanceOwnership.build(plan).not_nil!
        keep, pick, value = program.invocations
        proof.origin(AdamasV2::ProjectNativeInstanceResultRef.new(keep.result_id)).should eq(1)
        proof.origin(AdamasV2::ProjectNativeInstanceResultRef.new(pick.result_id)).should eq(1)
        drops = {} of Int32 => Tuple(Int32, Int32)
        program.instructions.each_with_index do |_, index|
          proof.each_drop(index) { |id, aliases| drops[id] = {index, aliases} }
        end
        drops[0].should eq({program.instructions.index!(pick), 0})
        drops[1].should eq({program.instructions.index!(value), 1})
        drops[2].should eq({program.instructions.index!(keep), 0})
      end
    end
  end

  it "counts aliases at the final use and declines a scalar method with a nested allocation" do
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
