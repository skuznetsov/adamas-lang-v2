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

  it "admits one directly returned self-linked factory allocation" do
    prefix = File.read(METHOD_GRAPH_SOURCE).split("  def local(", 2).first
    factory = prefix + <<-CRYSTAL
        def fresh(value : ::Int32) : ::Node
          node = ::Node.new(value)
          node
        end
      end

      owner = Node.new(10)
      fresh = owner.fresh(7)
      puts(fresh.link(0).read(1))
      CRYSTAL
    with_method_graph_plan(factory) do |plan|
      method = plan.method_irs.find!(&.method.name.==("fresh"))
      method.allocation_count.should eq(1)
      method.returned_local_allocation.should_not be_nil
      call = plan.program.invocations.find!(&.method_ir.method.name.==("fresh"))
      frame = AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).as(AdamasV2::NativeInstanceMainFrame)
      frame.method_frame_bytes.should eq(0_u64)
      frame.factory_results?.should be_true
      planned = plan.class_for(method.method.owner)
      planned.klass.fields.any?(&.value_type.kind.reference?).should be_true
      layout_bytes = planned.layout.size_bytes
      frame.bytes.should eq(layout_bytes * 2_u64)
      slots = [] of Tuple(Int32, UInt64)
      frame.each_factory_site { |id, _index, bytes| slots << {id, bytes} }
      slots.should eq([{call.result_id, layout_bytes}])
      AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: false).should be_nil
    end
    with_method_graph_plan(factory, "bdwgc-8.2.12-hybrid-arc-v1") do |plan|
      AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).should be_nil
    end
  end

  it "distinguishes multi-site outputs from a factory's reference inputs" do
    prefix = File.read(METHOD_GRAPH_SOURCE).split("  def local(", 2).first
    multi = prefix + <<-CRYSTAL
        def fresh(value : ::Int32) : ::Node
          first = ::Node.new(value)
          second = ::Node.new(value)
          second
        end
      end

      owner = Node.new(10)
      fresh = owner.fresh(7)
      puts(fresh.read(1))
      CRYSTAL
    with_method_graph_plan(multi) do |plan|
      method = plan.method_irs.find!(&.method.name.==("fresh"))
      method.allocation_count.should eq(2)
      method.returned_allocation_index.should eq(1)
      frame = AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).as(AdamasV2::NativeInstanceMainFrame)
      frame.bytes.should eq(48_u64) # owner and both self-linked nodes
      AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: false).should be_nil
    end

    reference_input = prefix + <<-CRYSTAL
        def fresh(other : ::Node) : ::Node
          node = ::Node.new(7)
          node
        end
      end

      owner = Node.new(10)
      made = owner.fresh(owner)
      puts(made.read(1))
      CRYSTAL
    with_method_graph_plan(reference_input) do |plan|
      method = plan.method_irs.find!(&.method.name.==("fresh"))
      method.method.parameters.size.should eq(1)
      method.method.parameters.first.value_type.kind.reference?.should be_true
      call = plan.program.invocations.find!(&.method_ir.method.name.==("fresh"))
      frame = AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).as(AdamasV2::NativeInstanceMainFrame)
      frame.factory_result?(call.result_id).should be_true
      frame.factory_results?.should be_true
    end
  end

  it "charges private sites once across repeated calls with multiple scalar arguments" do
    source = File.read(File.join(__DIR__, "fixtures", "instance-bridge-proof-order", "main.cr"))
    with_method_graph_plan(source) do |plan|
      local = plan.method_irs.find!(&.method.name.==("local"))
      local.method.parameters.size.should eq(4)
      local.allocation_count.should eq(6)
      frame = AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).as(AdamasV2::NativeInstanceMainFrame)
      frame.bytes.should eq(16_u64)
      frame.method_frame_bytes.should eq(96_u64)
      frame.factory_results?.should be_false
    end
  end

  it "bounds private borrows by main plus the largest temporary graph" do
    external = File.read(File.join(__DIR__, "fixtures", "instance-bridge-local-links", "main.cr"))
    {0, 502, 503}.each do |count|
      padding = (0...count).map { |i| "pad#{i} = Payload.new(1)" }.join("\n")
      with_method_graph_plan(external.sub("owner = SelfLink.new(10)", "#{padding}\nowner = SelfLink.new(10)")) do |plan|
        proof = AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true)
        if count <= 502
          frame = proof.as(AdamasV2::NativeInstanceMainFrame)
          frame.bytes.should eq(48_u64 + count * 8)
          frame.method_frame_bytes.should eq(32_u64)
          frame.factory_results?.should be_false
        else
          proof.should be_nil
        end
        AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: false).should be_nil
      end
    end
  end

  it "stores a caller object into a fresh node but never the reverse" do
    source = method_graph_source.sub("local(value : ::Int32)", "local(caller : ::Node, value : ::Int32)")
      .sub("owner.local(7)", "owner.local(owner, 7)")
    with_method_graph_plan(source) { |plan| plan.program.invocations.size.should eq(1) }
    unsafe = source.sub("first.replace(second, 0)", "caller.replace(second, 0)")
    expect_raises(Exception, /reference store requires a fresh local receiver/) do
      with_method_graph_plan(unsafe) { |_| fail "published a private node" }
    end
    borrowed = source.sub("first.replace(second, 0)", "first.replace(caller, 0)")
    expect_raises(Exception, /getter must select a fresh local or a final typed reference parameter/) do
      with_method_graph_plan(borrowed) { |_| fail "read a link of the caller object" }
    end
    # The path may end at the caller object.
    ending = borrowed.sub("first.link(0).link(0).read(1)", "first.link(0).read(1)")
    with_method_graph_plan(ending) do |plan|
      frame = AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).as(AdamasV2::NativeInstanceMainFrame)
      frame.method_frame_bytes.should eq(32_u64)
    end
  end

  it "leaves mistyped private graph inputs and impure projected reads to the source boundary" do
    links = File.read(File.join(__DIR__, "fixtures", "instance-bridge-local-links", "main.cr"))
    with_method_graph_plan(links) { |plan| plan.program.invocations.empty?.should be_false }
    {
      {"holder.local(first, 13)", "holder.local(owner, 13)", /reference argument must name an object of ::Payload/},
      {"::Holder.new(value, child)", "::Holder.new(child, value)", /constructor argument requires the exact typed parameter/},
      {"alias_item.link(0).read(1)", "alias_item.link(0).step(1)", /projected scalar method must be a pure checked arithmetic leaf/},
    }.each do |from, to, message|
      changed = links.sub(from, to)
      changed.should_not eq(links)
      expect_raises(Exception, message) do
        with_method_graph_plan(changed) { |_| fail "source boundary accepted: #{to}" }
      end
    end
  end

  it "keeps factory-result inputs in the caller frame and charges them at the byte limit" do
    source = File.read(File.join(__DIR__, "fixtures", "instance-bridge-factory-arguments", "main.cr"))
    expanded = ""
    with_method_graph_plan(source) do |plan|
      frame = AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).as(AdamasV2::NativeInstanceMainFrame)
      allocating = plan.method_irs.select { |ir| ir.allocation_count > 0 }
      allocating.map(&.method.name).sort.should eq(["create", "fresh"])
      calls = plan.program.invocations.select { |call| allocating.any? { |ir| ir.method.same?(call.method_ir.method) } }
      ids = [] of Int32
      frame.each_factory_site { |id, _index, _| ids << id }
      ids.sort.should eq(calls.map(&.result_id).sort)
      ids.size.should eq(3)
      payload_factory = calls.find!(&.method_ir.method.name.==("create"))
      holder_factory = calls.find!(&.method_ir.method.name.==("fresh"))
      holder_factory.argument_at(0).should be_a(AdamasV2::ProjectNativeInstanceResultRef)
      holder_factory.argument_at(1).should be_a(AdamasV2::ProjectNativeInstanceResultRef)
      holder_factory.argument_at(2).as(AdamasV2::ProjectNativeInstanceResultRef).value_id.should eq(payload_factory.result_id)

      payload_method = plan.method_irs.find!(&.method.name.==("bump"))
      payload_bytes = plan.class_for(payload_method.method.owner).layout.size_bytes
      payload_stride = (payload_bytes + 7_u64) & ~7_u64
      remaining = 4096_u64 - frame.bytes
      (remaining % payload_stride).should eq(0_u64)
      padding_count = (remaining / payload_stride).to_i
      padding = (0...padding_count).map { |index| "padding#{index} = Payload.new(1)" }.join("\n")
      expanded = source.sub("first = Payload.new(11)", "#{padding}\nfirst = Payload.new(11)")
      expanded.should_not eq(source)
    end

    with_method_graph_plan(expanded) do |plan|
      AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true)
        .as(AdamasV2::NativeInstanceMainFrame).bytes.should eq(4096_u64)
    end
    over = expanded.sub("first = Payload.new(11)", "extra = Payload.new(1)\nfirst = Payload.new(11)")
    over.should_not eq(expanded)
    with_method_graph_plan(over) do |plan|
      AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).should be_nil
    end
  end

  it "does not issue caller stack storage for a foreign-retained program" do
    source = File.read(File.join(__DIR__, "fixtures", "instance-bridge-foreign-retention", "main.cr"))
    with_method_graph_plan(source) do |plan|
      plan.program.foreign_retention.should_not be_nil
      proof = AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true)
      proof.should_not be_a(AdamasV2::NativeInstanceMainFrame)
    end
  end
end
