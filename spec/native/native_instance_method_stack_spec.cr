require "../support/native_instance_program"
require "../support/toolchain_manifest"

private METHOD_STACK_PROFILE = "bdwgc-8.2.12-hybrid-stack-v1"
private METHOD_ARC_PROFILE   = "bdwgc-8.2.12-hybrid-arc-v1"
private METHOD_SEQUENCE      = File.join(__DIR__, "fixtures", "instance-bridge-field-sequence", "main.cr")

private def with_method_plan(source : String, profile : String = METHOD_STACK_PROFILE, & : AdamasV2::ProjectNativeInstanceEmissionPlan ->) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("method-stack-plan") do |scratch|
    File.write(File.join(scratch, "main.cr"), source)
    _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(scratch, "method-stack-plan")
    manifest = JSON.parse(File.read(AdamasV2::SpecSupport.toolchain_manifest_path))
    manifest["native_instance_runtime"].as_h["profile_id"] = JSON::Any.new(profile)
    path = File.join(scratch, "toolchain-manifest.json")
    File.write(path, manifest.to_json)
    facts = AdamasV2::NativeInstanceRuntimeFacts.load(path)
    yield AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
  end
end

describe "bounded method stack placement" do
  it "reserves one reusable method frame alongside the main frame" do
    source = File.read(METHOD_SEQUENCE)
    with_method_plan(source) do |plan|
      frame = AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).as(AdamasV2::NativeInstanceMainFrame)
      frame.bytes.should eq(8_u64)
      frame.method_frame_bytes.should eq(8_u64)
      AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: false).should be_nil
    end
    with_method_plan(source, METHOD_ARC_PROFILE) do |plan|
      AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).should be_nil
    end
  end

  it "includes the largest method frame in the 4096-byte limit" do
    source = File.read(METHOD_SEQUENCE)
    {510, 511}.each do |padding|
      objects = (0...padding).map { |id| "padding#{id} = Counter.new(1)" }.join("\n")
      expanded = source.sub("owner = Counter.new(7)", "owner = Counter.new(7)\n#{objects}")
      expanded.should_not eq(source)
      with_method_plan(expanded) do |plan|
        plan.program.constructions.size.should eq(padding + 1)
        proof = AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true)
        if padding == 510
          frame = proof.as(AdamasV2::NativeInstanceMainFrame)
          frame.bytes.should eq(4088_u64)
          frame.method_frame_bytes.should eq(8_u64)
        else
          proof.should be_nil
        end
      end
    end
  end

  it "charges each site separately and reuses space across different sequential methods" do
    source = File.read(File.join(__DIR__, "fixtures", "instance-method-stack", "main.cr"))
    smaller = <<-CRYSTAL
      def small(value : ::Int32) : ::Int32
          fresh = ::Counter.new(value, 9)
          fresh.read(2)
        end

        def compute
      CRYSTAL
    source = source.sub("def compute", smaller) + "\nputs(owner.small(1))\n"
    {253, 254}.each do |padding|
      objects = (0...padding).map { |id| "padding#{id} = Counter.new(1, 9)" }.join("\n")
      expanded = source.sub("owner = Counter.new(0, 0)", "owner = Counter.new(0, 0)\n#{objects}")
      with_method_plan(expanded) do |plan|
        plan.method_irs.map(&.allocation_count).sort.should eq([0, 1, 2])
        proof = AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true)
        if padding == 253
          frame = proof.as(AdamasV2::NativeInstanceMainFrame)
          frame.bytes.should eq(4064_u64)
          frame.method_frame_bytes.should eq(32_u64)
        else
          proof.should be_nil
        end
      end
    end
  end

  it "rejects references in the catalog and escaping allocations" do
    source = File.read(METHOD_SEQUENCE)
    with_reference = source.sub("owner = Counter.new(7)", <<-CRYSTAL)
      class Box
        def initialize(@item : ::Counter)
        end

        def item(unused : ::Int32) : ::Counter
          @item
        end
      end

      owner = Counter.new(7)
      CRYSTAL
    with_reference += "\nbox = Box.new(owner)\nputs(box.item(0).bump(1))\n"
    with_method_plan(with_reference) do |plan|
      AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).should be_nil
    end

    escaping = <<-CRYSTAL
      class Counter
        def initialize(@value : ::Int32)
        end

        def fresh(value : ::Int32) : ::Counter
          made = ::Counter.new(value)
          made
        end

        def read(delta : ::Int32) : ::Int32
          @value &+ delta
        end
      end

      owner = Counter.new(7)
      made = owner.fresh(13)
      puts(made.read(1))
      CRYSTAL
    with_method_plan(escaping) do |plan|
      AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).should be_nil
    end
  end

  it "rejects implicit observers and worker publication" do
    source = File.read(METHOD_SEQUENCE)
    %w(Object Reference).each do |base|
      with_method_plan(source.gsub("Counter", base)) do |plan|
        AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).should be_nil
      end
    end
    worker = source.sub("\nend\n\nowner =", <<-CRYSTAL)

        def read(delta : ::Int32) : ::Int32
          @value &+ delta
        end
      end

      owner =
      CRYSTAL
    worker += "\nresult = 0\n::Thread.new { result = owner.read(1) }.join\nputs(result)\n"
    with_method_plan(worker) do |plan|
      AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).should be_nil
    end
  end
end
