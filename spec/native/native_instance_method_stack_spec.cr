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

  it "keeps cross-class links in main separate from a private temporary" do
    source = File.read(METHOD_SEQUENCE)
    with_reference = source.sub("owner = Counter.new(7)", <<-CRYSTAL)
      class Crate
        def initialize(@item : ::Counter)
        end

        def item(unused : ::Int32) : ::Counter
          @item
        end
      end

      owner = Counter.new(7)
      CRYSTAL
    with_reference += "\nbox = Crate.new(owner)\nputs(box.item(0).bump(1))\n"
    with_method_plan(with_reference) do |plan|
      frame = AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).as(AdamasV2::NativeInstanceMainFrame)
      frame.bytes.should eq(24_u64)
      frame.method_frame_bytes.should eq(8_u64)
      frame.factory_results?.should be_false
      AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: false).should be_nil
    end
  end

  it "keeps a fresh scalar return in the caller only under the elided stack contract" do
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
      frame = AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).as(AdamasV2::NativeInstanceMainFrame)
      frame.bytes.should eq(16_u64)
      frame.method_frame_bytes.should eq(0_u64)
      frame.factory_results?.should be_true
      AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: false).should be_nil
    end
    with_method_plan(escaping, METHOD_ARC_PROFILE) do |plan|
      AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).should be_nil
    end
  end

  it "charges an independent caller object for each factory call and the maximum local frame" do
    source = File.read(METHOD_SEQUENCE).sub("  def local", <<-CRYSTAL)
        def fresh(value : ::Int32) : ::Counter
          made = ::Counter.new(value)
          made
        end

        def local
      CRYSTAL
    source += "\nfirst = owner.fresh(11)\nsecond = owner.fresh(37)\nputs(first.bump(1))\nputs(second.bump(1))\n"
    {508, 509}.each do |padding|
      objects = (0...padding).map { |id| "padding#{id} = Counter.new(1)" }.join("\n")
      expanded = source.sub("owner = Counter.new(7)", "owner = Counter.new(7)\n#{objects}")
      with_method_plan(expanded) do |plan|
        calls = plan.program.invocations.select(&.method_ir.method.name.==("fresh"))
        calls.size.should eq(2)
        proof = AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true)
        if padding == 508
          frame = proof.as(AdamasV2::NativeInstanceMainFrame)
          frame.bytes.should eq(4088_u64)
          frame.method_frame_bytes.should eq(8_u64)
          slots = [] of Tuple(Int32, UInt64)
          frame.each_factory_site { |id, _index, bytes| slots << {id, bytes} }
          slots.should eq(calls.map { |call| {call.result_id, 8_u64} })
        else
          proof.should be_nil
        end
        AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: false).should be_nil
      end
    end
  end

  it "keeps a factory-only program on GC when its last caller slot crosses the cap" do
    source = File.read(File.join(__DIR__, "fixtures", "instance-bridge-method-allocation", "main.cr"))
    {508, 509}.each do |padding|
      objects = (0...padding).map { |id| "padding#{id} = Counter.new(1)" }.join("\n")
      expanded = source.sub("second = owner.fresh(37)", "#{objects}\nsecond = owner.fresh(37)")
      with_method_plan(expanded) do |plan|
        plan.program.constructions.size.should eq(padding + 2)
        proof = AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true)
        if padding == 508
          frame = proof.as(AdamasV2::NativeInstanceMainFrame)
          frame.bytes.should eq(4096_u64)
          frame.method_frame_bytes.should eq(0_u64)
        else
          proof.should be_nil
        end
      end
    end
  end

  it "charges every site at both calls for static and runtime-selected returns" do
    source = File.read(File.join(__DIR__, "fixtures", "instance-bridge-method-allocation", "main.cr"))
    {"second", "if value > 20\n      second\n    else\n      first\n    end"}.each_with_index do |result, index|
      factory = source.sub("    result = ::Counter.new(value)\n    result",
        "    first = ::Counter.new(value)\n    second = ::Counter.new(value)\n    #{result}")
      with_method_plan(factory) do |plan|
        ir = plan.method_irs.find!(&.method.name.==("fresh"))
        ir.allocation_count.should eq(2)
        if index == 0
          ir.returned_allocation_index.should eq(1)
        else
          ir.return_choice.should_not be_nil
        end
        frame = AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).as(AdamasV2::NativeInstanceMainFrame)
        frame.bytes.should eq(48_u64) # two main objects and two sites for each of two calls
        frame.method_frame_bytes.should eq(0_u64)
        calls = plan.program.invocations.select(&.method_ir.method.name.==("fresh"))
        calls.size.should eq(2)
        sites = [] of Tuple(Int32, Int32, UInt64)
        frame.each_factory_site { |id, site, bytes| sites << {id, site, bytes} }
        sites.should eq(calls.flat_map { |call| [{call.result_id, 0, 8_u64}, {call.result_id, 1, 8_u64}] })
        plan.program.invocations.each do |call|
          frame.factory_site_count(call.result_id).should eq(calls.includes?(call) ? 2 : 0)
        end
        AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: false).should be_nil
      end
      {506, 507}.each do |count|
        padding = (0...count).map { |i| "pad#{i} = Counter.new(1)" }.join("\n")
        with_method_plan(factory.sub("owner = Counter.new(7)", "#{padding}\nowner = Counter.new(7)")) do |plan|
          proof = AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true)
          if count == 506
            proof.as(AdamasV2::NativeInstanceMainFrame).bytes.should eq(4096_u64)
          else
            proof.should be_nil
          end
        end
      end
    end
  end

  it "rejects implicit observers" do
    source = File.read(METHOD_SEQUENCE)
    observed = source.sub("  def initialize", "  def finalize : ::Int32\n    0\n  end\n\n  def initialize")
    observed.should_not eq(source)
    with_method_plan(observed) do |plan|
      AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).should be_nil
    end
  end

  it "keeps caller storage live through a joined scalar reader" do
    source = File.read(METHOD_SEQUENCE)
    worker = source.sub("\nend\n\nowner =", <<-CRYSTAL)

        def read(delta : ::Int32) : ::Int32
          @value &+ delta
        end
      end

      owner =
      CRYSTAL
    worker += "\nresult = 0\n::Thread.new { result = owner.read(1) }.join\nputs(result)\n"
    with_method_plan(worker) do |plan|
      plan.program.joined_thread.should_not be_nil
      frame = AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).as(AdamasV2::NativeInstanceMainFrame)
      frame.bytes.should eq(8_u64)
      frame.method_frame_bytes.should eq(8_u64)
      AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: false).should be_nil
    end
    with_method_plan(worker, METHOD_ARC_PROFILE) do |plan|
      AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).should be_nil
    end

    # Any setter in the program can now reach either selected holder. The
    # worker needs the declared type of the field, never its old target.
    factories = File.read(File.join(__DIR__, "fixtures", "instance-stack-joined-factories", "main.cr"))
    selected = factories.sub("    second\n  end", "    if tag > 1\n      first\n    else\n      second\n    end\n  end")
    selected.should_not eq(factories)
    {factories, selected}.each do |program_source|
      with_method_plan(program_source) do |plan|
        frame = AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).as(AdamasV2::NativeInstanceMainFrame)
        frame.bytes.should eq(120_u64) # three payloads of 8 and four holders of 24
        frame.method_frame_bytes.should eq(24_u64)
      end
    end
  end
end
