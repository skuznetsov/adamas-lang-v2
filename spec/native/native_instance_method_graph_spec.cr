require "../support/native_instance_program"
require "../support/toolchain_manifest"

private METHOD_GRAPH_PROFILE = "bdwgc-8.2.12-hybrid-stack-v1"
private METHOD_GRAPH_SOURCE  = File.join(__DIR__, "fixtures", "instance-bridge-local-graphs", "main.cr")

private def method_graph_source : String
  # Keep the fixture's sealed constructors and reference accessors, with a
  # smaller cycle whose final read follows both local edges.
  prefix = File.read(METHOD_GRAPH_SOURCE).split("  def local(", 2).first
  prefix + <<-CRYSTAL
      def local(value : ::Int32) : ::Int32
        first = ::Node.new(value)
        alias_first = first
        second = ::Node.new(20)
        first.replace(second, 0)
        second.replace(alias_first, 0)
        first.link(0).link(0).read(1)
      end
    end

    owner = Node.new(10)
    puts(owner.local(7))
    CRYSTAL
end

private def with_method_graph_plan(source : String, profile : String = METHOD_GRAPH_PROFILE, & : AdamasV2::ProjectNativeInstanceEmissionPlan ->) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("method-graph-plan") do |scratch|
    File.write(File.join(scratch, "main.cr"), source)
    _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(scratch, "method-graph-plan")
    manifest = JSON.parse(File.read(AdamasV2::SpecSupport.toolchain_manifest_path))
    manifest["native_instance_runtime"].as_h["profile_id"] = JSON::Any.new(profile)
    path = File.join(scratch, "toolchain-manifest.json")
    File.write(path, manifest.to_json)
    facts = AdamasV2::NativeInstanceRuntimeFacts.load(path)
    yield AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
  end
end

describe "bounded method-local graph placement" do
  it "charges both local nodes and the main frame at the aligned limit" do
    source = method_graph_source
    {254, 255}.each do |count|
      padding = (0...(count - 1)).map { |i| "padding#{i} = Node.new(1)" }.join("\n")
      expanded = source.sub("owner = Node.new(10)", "owner = Node.new(10)\n#{padding}")
      with_method_graph_plan(expanded) do |plan|
        plan.program.constructions.size.should eq(count)
        plan.method_irs.find!(&.method.name.==("local")).allocation_count.should eq(2)
        proof = AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true)
        if count == 254
          frame = proof.as(AdamasV2::NativeInstanceMainFrame)
          frame.bytes.should eq(4064_u64)
          frame.method_frame_bytes.should eq(32_u64)
        else
          proof.should be_nil
        end
        AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: false).should be_nil
      end
    end
  end

  it "rejects escaping nodes and reference formals from the caller" do
    prefix = File.read(METHOD_GRAPH_SOURCE).split("  def local(", 2).first
    escaping = prefix + <<-CRYSTAL
        def fresh(value : ::Int32) : ::Node
          node = ::Node.new(value)
          node
        end
      end

      owner = Node.new(10)
      fresh = owner.fresh(7)
      puts(fresh.read(1))
      CRYSTAL
    with_method_graph_plan(escaping) do |plan|
      plan.method_irs.find!(&.method.name.==("fresh")).allocation_count.should eq(1)
      AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).should be_nil
    end

    # This fixture also passes a caller-owned reference into a local graph.
    external = File.read(File.join(__DIR__, "fixtures", "instance-bridge-local-links", "main.cr"))
    with_method_graph_plan(external) do |plan|
      plan.method_irs.any? { |ir| ir.allocation_count > 0 && ir.method.parameters.any? { |p| p.value_type.kind.reference? } }.should be_true
      AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).should be_nil
    end
  end
end
