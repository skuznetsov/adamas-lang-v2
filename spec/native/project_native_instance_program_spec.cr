require "spec"
require "../../src/adamas_v2"
require "../support/native_instance_build_matrix"
require "../support/native_instance_program"
require "../support/toolchain_manifest"

alias SpecInstanceOpKind = AdamasV2::ProjectNativeInstanceIROperationKind

class AdamasV2::ProjectNativeInstanceInvocation
  def self.reidentify_for_spec(invocation : self, result_id : Int32)
    issue(result_id, invocation.receiver, invocation.method_ir, invocation.argument,
      invocation.argument_source, invocation.source, invocation.counter)
  end

  def self.copy_for_spec(invocation : self)
    issue(invocation.result_id, invocation.receiver, invocation.method_ir, invocation.argument,
      invocation.argument_source, invocation.source, invocation.counter)
  end

  def self.with_receiver_for_spec(invocation : self, receiver : AdamasV2::ProjectNativeInstanceReference)
    trailing = (1...invocation.argument_count).map do |index|
      AdamasV2::ProjectNativeInstanceArgument.new(invocation.argument_at(index), invocation.argument_source_at(index))
    end
    issue(invocation.result_id, receiver, invocation.method_ir, invocation.argument,
      invocation.argument_source, invocation.source, invocation.counter, trailing)
  end
end

# Exercise the experimental runtime policy with a separate manifest. The
# manifest must remain alive for the entire plan and schedule lifetime.
private def with_scalar_policy_manifest(profile : String, &block : String ->) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-virtual-policy") do |scratch|
    manifest = JSON.parse(File.read(AdamasV2::SpecSupport.toolchain_manifest_path))
    runtime = manifest["native_instance_runtime"].as_h
    runtime["profile_id"] = JSON::Any.new(profile)
    path = File.join(scratch, "toolchain-manifest.json")
    File.write(path, manifest.to_json)
    yield path
  end
end

describe "virtual scalar local schedule" do
  it "requires both the runtime policy and scalar mode, and projects every local allocation" do
    project = File.realpath(File.join(__DIR__, "fixtures/instance-bridge-live-groups"))
    _, program = build_instance_program(project, "virtual-scalar-groups")
    schedule = AdamasV2::NativeInstanceOptimizationSchedule
    with_scalar_policy_manifest("bdwgc-8.2.12-scanned-instance-v1") do |path|
      facts = AdamasV2::NativeInstanceRuntimeFacts.load(path)
      baseline = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
      caller = baseline.method_irs.find!(&.method.name.==("local"))
      schedule.run(baseline, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields).virtualized?(caller).should be_false
    end
    with_scalar_policy_manifest("bdwgc-8.2.12-virtual-scalar-locals-v1") do |path|
      facts = AdamasV2::NativeInstanceRuntimeFacts.load(path)
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
      caller = plan.method_irs.find!(&.method.name.==("local"))
      caller.allocations.size.should eq(2)
      plan.root_slot_count.should eq(6)
      {AdamasV2::NativeInstanceOptimizationMode::Direct, AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields, AdamasV2::NativeInstanceOptimizationMode::ElideLocalStores}.each do |other|
        proof = schedule.run(plan, other)
        proof.virtualized?(caller).should be_false
        proof.physical_root_count.should eq(6)
        (0...6).map { |slot| proof.physical_root_slot(slot) }.should eq([0, 1, 2, 3, 4, 5])
      end
      {schedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields, max_escape_operations: 0),
       schedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields, max_field_operations: 0)}.each do |partial|
        partial.virtualized?(caller).should be_false
        partial.physical_root_count.should eq(6)
      end
      schedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields).virtualized?(caller).should be_true
      proof = schedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields, max_escape_operations: 4096, max_field_operations: 4096)
      proof.virtualized?(caller).should be_true
      proof.physical_root_count.should eq(2)
      proof.physical_root_slot(0).should eq(0)
      proof.physical_root_slot(5).should eq(1)
      (1..4).each { |slot| expect_raises(ArgumentError) { proof.physical_root_slot(slot) } }
    end
  end

  it "retains allocations with strong edges or reference returns under the experimental policy" do
    {"instance-bridge-mixed-locals", "instance-bridge-stack-trial"}.each do |fixture|
      project = File.realpath(File.join(__DIR__, "fixtures", fixture))
      _, program = build_instance_program(project, "virtual-scalar-fallback")
      with_scalar_policy_manifest("bdwgc-8.2.12-virtual-scalar-locals-v1") do |path|
        facts = AdamasV2::NativeInstanceRuntimeFacts.load(path)
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
        proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan,
          AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
        if fixture == "instance-bridge-mixed-locals"
          plan.method_irs.select(&.allocation).each { |ir| proof.virtualized?(ir).should be_false }
        else
          returned = plan.method_irs.find!(&.method.name.==("fresh"))
          local = plan.method_irs.find!(&.method.name.==("local"))
          proof.virtualized?(returned).should be_false
          proof.virtualized?(local).should be_true
          proof.physical_root_count.should eq(plan.root_slot_count - 2)
        end
      end
    end
  end

  it "retains scalar objects when a finalizer can observe their lifetime" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-stack-trial/main.cr"))
    source = source.sub("  def initialize", "  def finalize : ::Int32\n    0\n  end\n\n  def initialize")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("virtual-finalizer") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      _, program = build_instance_program(scratch, "virtual-finalizer")
      with_scalar_policy_manifest("bdwgc-8.2.12-virtual-scalar-locals-v1") do |path|
        facts = AdamasV2::NativeInstanceRuntimeFacts.load(path)
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
        caller = plan.method_irs.find!(&.method.name.==("local"))
        proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan,
          AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
        proof.virtualized?(caller).should be_false
        proof.physical_root_count.should eq(plan.root_slot_count)
      end
    end
  end
end

describe "virtual graph local schedule" do
  it "retires all allocations in a closed graph only with complete proofs and explicit permission" do
    project = File.realpath(File.join(__DIR__, "fixtures/instance-bridge-local-graphs"))
    _, program = build_instance_program(project, "closed-graph")
    schedule = AdamasV2::NativeInstanceOptimizationSchedule
    mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
    {"bdwgc-8.2.12-scanned-instance-v1", "bdwgc-8.2.12-virtual-scalar-locals-v1", "bdwgc-8.2.12-virtual-graph-locals-v1"}.each do |profile|
      with_scalar_policy_manifest(profile) do |path|
        facts = AdamasV2::NativeInstanceRuntimeFacts.load(path)
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
        caller = plan.method_irs.find!(&.method.name.==("local"))
        caller.allocation_count.should eq(5)
        plan.root_slot_count.should eq(6)
        proof = schedule.run(plan, mode)
        if profile == "bdwgc-8.2.12-virtual-graph-locals-v1"
          proof.virtualized?(caller).should be_true
          proof.physical_root_count.should eq(1)
          (1..5).each { |slot| expect_raises(ArgumentError) { proof.physical_root_slot(slot) } }
          {schedule.run(plan, mode, max_escape_operations: 1),
           schedule.run(plan, mode, max_field_operations: 1),
           schedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields),
           schedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::ElideLocalStores),
           schedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::Direct)}.each do |partial|
            partial.virtualized?(caller).should be_false
            partial.physical_root_count.should eq(6)
          end
        else
          proof.virtualized?(caller).should be_false
          proof.physical_root_count.should eq(6)
        end
      end
    end
  end

  it "keeps every external edge physical even if it is never read" do
    with_scalar_policy_manifest("bdwgc-8.2.12-virtual-graph-locals-v1") do |path|
      facts = AdamasV2::NativeInstanceRuntimeFacts.load(path)
      {"instance-bridge-mixed-locals", "instance-bridge-local-links"}.each do |fixture|
        project = File.realpath(File.join(__DIR__, "fixtures", fixture))
        _, program = build_instance_program(project, "open-graph")
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
        proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
        methods = plan.method_irs.select(&.allocation)
        methods.size.should eq(2)
        closed = methods.find! { |ir| ir.method.parameters.size == 1 }
        open = methods.find! { |ir| ir.method.parameters.size == 2 }
        proof.virtualized?(closed).should be_true
        proof.virtualized?(open).should be_false
        proof.scalarized?(open).should be_true
        proof.physical_root_count.should eq(fixture == "instance-bridge-mixed-locals" ? 5 : 8)
      end
    end
  end
end

# Expose the actual plan tables only in this spec to exercise validation after
# corruption. No production accessor permits mutation of the tables.
class AdamasV2::ProjectNativeInstanceEmissionPlan
  def root_tables_for_spec : Tuple(Hash(Int32, Int32), Hash(Int32, Tuple(Int32, Int32?)))
    {@construction_slots, @invocation_slots}
  end
end

class AdamasV2::ProjectNativeInstanceMethodIR
  def self.issue_for_spec(ir : self, operations : Array(AdamasV2::ProjectNativeInstanceIROperation))
    issue(ir.inventory, ir.method, ir.formals, operations, ir.reference_tail)
  end

  def self.issue_for_spec(inventory : AdamasV2::ProjectNativeInstanceInventory, method : AdamasV2::ProjectNativeInstanceMethod, operations : Array(AdamasV2::ProjectNativeInstanceIROperation))
    parameter = method.parameters.first
    formals = [
      AdamasV2::ProjectNativeInstanceIRFormal.issue(0, AdamasV2::ProjectNativeInstanceValueType.reference(method.owner), nil),
      AdamasV2::ProjectNativeInstanceIRFormal.issue(1, parameter.value_type, parameter),
    ]
    issue(inventory, method, formals, operations)
  end
end

class AdamasV2::ProjectNativeInstanceInitializerIR
  def self.issue_for_spec(ir : self, writes : Array(AdamasV2::ProjectNativeInstanceFieldWrite))
    issue(ir.inventory, ir.klass, ir.method, ir.formals, writes)
  end
end

class AdamasV2::ProjectNativeInstanceFieldWrite
  def self.issue_for_spec(receiver_id : Int32, value_id : Int32, field : AdamasV2::ProjectNativeInstanceField, source : AdamasV2::ProjectHirNodeHandle)
    issue(receiver_id, value_id, field, source)
  end
end

class AdamasV2::ProjectNativeInstanceIROperation
  def self.choice_for_spec(choice, source)
    return_choice(choice, source)
  end

  def self.forge_for_spec(kind : AdamasV2::ProjectNativeInstanceIROperationKind, result_id : Int32?, receiver_id : Int32?, left_id : Int32?, right_id : Int32?, field : AdamasV2::ProjectNativeInstanceField?, binding : AdamasV2::ProjectNativeCoreBinding?, source : AdamasV2::ProjectHirNodeHandle, initializer : AdamasV2::ProjectNativeInstanceInitializerIR? = nil, call : AdamasV2::ProjectNativeInstanceIRCall? = nil, literal : Int32 | AdamasV2::ProjectNativeInstanceIRComputedArgument | Nil = nil, factory : AdamasV2::ProjectNativeInstanceIRFactoryCall? = nil, slot : Int32? = nil, constant : Int32? = nil, inner_call : AdamasV2::ProjectNativeInstanceIRInnerCall? = nil, jump_if : Bool = false)
    new(kind, result_id, receiver_id, left_id, right_id, field, binding, source, initializer, call, literal, factory_call: factory, local_slot: slot, literal: constant, inner_call: inner_call, jump_if: jump_if)
  end
end

private INSTANCE_PROGRAM_PROJECT = File.realpath(File.expand_path("fixtures/instance-bridge-basic", __DIR__))

private def assert_native_field_write(source : AdamasV2::NativeInstanceFieldSource, call : AdamasV2::ProjectNativeInstanceIROperation, write : AdamasV2::ProjectNativeInstanceIROperation)
  definition = source.as(AdamasV2::NativeInstanceFieldWrite)
  definition.call.same?(call).should be_true
  definition.write.same?(write).should be_true
end

private def build_instance_program(project_root : String, workspace_id : String)
  AdamasV2::SpecSupport::NativeInstanceProgram.build(project_root, workspace_id)
end

private FOREIGN_GRAPH_PROJECT = File.realpath(File.join(__DIR__, "fixtures/instance-bridge-foreign-graph"))

private def build_foreign_graph_variant(source : String)
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("foreign-graph") do |scratch|
    File.write(File.join(scratch, "main.cr"), source)
    build_instance_program(scratch, "foreign-graph-variant").last
  end
end

module AdamasV2::NativeInstanceOptimizationSchedule
  def self.closed_partition_for_spec?(ir, ids)
    closed_local_links?(ir, ids)
  end
end

private PARTIAL_GRAPH_PROJECT = File.realpath(File.join(__DIR__, "fixtures/instance-bridge-partial-graphs"))
private PARTIAL_GRAPH_PROFILE = "bdwgc-8.2.12-partial-graph-locals-v1"

describe "partial graph placement" do
  it "keeps the outward closure by allocation identity and compacts each invocation independently" do
    _, program = build_instance_program(PARTIAL_GRAPH_PROJECT, "partial-graph")
    ir = program.method_irs.find!(&.method.name.==("local"))
    allocations = ir.allocations
    allocations.size.should eq(6)
    ir.returned_local_allocation.should be(allocations.first)
    ir.returned_allocation.should be_nil
    facts = AdamasV2::ProjectNativeInstanceEscapeAnalysis.query_all(ir, max_operations: 64)
    facts.map(&.allocation).should eq(allocations.map(&.source))
    facts.map(&.escape.escapes_to_caller?).should eq([true, false, true, false, true, false])
    facts.map(&.escape.no_escape?).should eq([false, true, false, true, false, true])

    # The initial link was self. The setter makes that fact stale before
    # the first getter in main, even though the returned identity is known.
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    program.returned_allocations.size.should eq(2)
    program.returned_allocations.each do |object|
      flow.origin_of_result(object.invocation, max_transfers: 1).allocation.should be(object)
    end
    getters = program.invocations.select(&.direct_reference_getter?)
    getters.size.should eq(6)
    getters.each do |getter|
      flow.origin_of_result(getter, max_transfers: 64).unknown_reason.try(&.unresolved_reference?).should be_true
    end

    schedule = AdamasV2::NativeInstanceOptimizationSchedule
    mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
    with_scalar_policy_manifest(PARTIAL_GRAPH_PROFILE) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      plan.root_slot_count.should eq(13)
      schedule.reference_forwards(plan, mode).should be_empty
      proof = schedule.run(plan, mode)
      proof.virtualized?(ir).should be_false
      proof.scalarized?(ir).should be_true
      allocations.map { |a| proof.virtual_allocation?(ir, a.result_id.not_nil!) }.should eq([false, true, false, true, false, true])
      proof.physical_allocation_count(ir).should eq(3)
      proof.physical_root_count.should eq(7)
      [0, 1, 3, 5, 7, 9, 11].map { |slot| proof.physical_root_slot(slot) }.should eq((0..6).to_a)
      [2, 4, 6, 8, 10, 12].each { |slot| expect_raises(ArgumentError) { proof.physical_root_slot(slot) } }
      {schedule.run(plan, mode, max_escape_operations: 1),
       schedule.run(plan, mode, max_field_operations: 1),
       schedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::Direct),
       schedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::ElideLocalStores)}.each do |fallback|
        fallback.physical_root_count.should eq(13)
        fallback.physical_allocation_count(ir).should eq(6)
        allocations.any? { |a| fallback.virtual_allocation?(ir, a.result_id.not_nil!) }.should be_false
      end
    end
    with_scalar_policy_manifest("bdwgc-8.2.12-virtual-graph-locals-v1") do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      schedule.run(plan, mode).physical_root_count.should eq(13)
    end
  end

  it "retains every historical target of a physical setter, including aliases and both arms" do
    source = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr"))
    # In the second arm a single outward edge pulls in the otherwise private
    # cycle. The overwrite cannot make that earlier store safe to virtualize.
    source = source.sub("    first.replace(second, 0)", <<-CRYSTAL_BODY
    candidate = dead_b
    if value > 0
      first.replace(second, 0)
    else
      first.replace(candidate, 0)
    end
    first.replace(second, 0)
    CRYSTAL_BODY
    )
    program = build_foreign_graph_variant(source)
    ir = program.method_irs.find!(&.method.name.==("local"))
    facts = AdamasV2::ProjectNativeInstanceEscapeAnalysis.query_all(ir, max_operations: 128)
    facts.map(&.escape.escapes_to_caller?).should eq([true, true, true, true, true, false])

    # Challenge the consumer independently of the escape walk. The private
    # cycle has only one incoming edge, in the overwritten else arm.
    ids = ir.allocations.map(&.result_id.not_nil!)
    schedule = AdamasV2::NativeInstanceOptimizationSchedule
    schedule.closed_partition_for_spec?(ir, Set{ids[5]}).should be_true
    schedule.closed_partition_for_spec?(ir, Set{ids[1], ids[3], ids[5]}).should be_false
    schedule.closed_partition_for_spec?(ir, Set{ids[4], ids[5]}).should be_false
    with_scalar_policy_manifest(PARTIAL_GRAPH_PROFILE) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
      proof.physical_root_count.should eq(11)
      ir.allocations.map { |a| proof.virtual_allocation?(ir, a.result_id.not_nil!) }.should eq([false, false, false, false, false, true])
    end
  end

  it "leaves a fully reachable graph and any graph with a finalizer physical" do
    source = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr"))
    {source.sub("    first.replace(second, 0)", "    first.replace(incoming, 0)\n    first.replace(dead_a, 0)\n    first.replace(second, 0)"),
     source.sub("  def initialize", "  def finalize : ::Int32\n    0\n  end\n\n  def initialize")}.each do |variant|
      program = build_foreign_graph_variant(variant)
      with_scalar_policy_manifest(PARTIAL_GRAPH_PROFILE) do |path|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
        proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
        plan.root_slot_count.should eq(13)
        proof.physical_root_count.should eq(13)
      end
    end
  end

  it "resolves an alias of a later allocation and its outward closure for each invocation" do
    source = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr"))
      .sub("    first\n  end", "    chosen = dead_a\n    chosen\n  end")
    program = build_foreign_graph_variant(source)
    ir = program.method_irs.find!(&.method.name.==("local"))
    allocations = ir.allocations
    ir.returned_allocation.should be_nil
    ir.returned_allocation_index.should eq(1)
    ir.returned_local_allocation.should be(allocations[1])
    facts = AdamasV2::ProjectNativeInstanceEscapeAnalysis.query_all(ir, max_operations: 128)
    facts.map(&.escape.escapes_to_caller?).should eq([false, true, false, true, false, false])
    returned = program.returned_allocations
    returned.size.should eq(2)
    returned.each do |object|
      object.operation.should be(allocations[1])
      object.initializer.should be(ir.allocation_initialization(allocations[1]).not_nil!.initializer.not_nil!)
    end
    returned[0].logical_object_id.should_not eq(returned[1].logical_object_id)

    with_scalar_policy_manifest(PARTIAL_GRAPH_PROFILE) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
      plan.root_slot_count.should eq(13)
      proof.physical_root_count.should eq(5)
      returned.each_with_index do |object, index|
        call = object.invocation
        base = 1 + 6 * index
        plan.invocation_root_slot(call.result_id).should eq(base)
        plan.invocation_result_root_slot(call.result_id).should eq(base + 1)
        expect_raises(ArgumentError) { proof.physical_root_slot(base) }
        proof.invocation_physical_root_slot(plan, call).should eq(1 + 2 * index)
        proof.physical_root_slot(base + 1).should eq(1 + 2 * index)
      end
      # Keep the range intact but substitute a different surviving node.
      _, slots = plan.root_tables_for_spec
      slots[returned.first.invocation.result_id] = {1, 4}
      error = expect_raises(AdamasV2::ProjectNativeInstanceEmissionPlanError) { plan.validate! }
      error.code.should eq("InvalidRootSlots")
    end

    ops = ir.operations
    last = ops.last
    op = AdamasV2::ProjectNativeInstanceIROperation
    ops[-1] = op.forge_for_spec(SpecInstanceOpKind::ReturnValue, nil, nil, allocations.first.result_id, nil, nil, nil, last.source)
    expect_raises(ArgumentError, /exact constructed reference/) do
      AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, ops)
    end
  end

  it "protects both dynamic return closures even when one is a separate cycle" do
    source = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr"))
      .sub("    first\n  end", "    result = dead_b\n    if value > 11\n      second\n    else\n      result\n    end\n  end")
    program = build_foreign_graph_variant(source)
    ir = program.method_irs.find!(&.method.name.==("local"))
    ids = ir.allocations.map(&.result_id.not_nil!)
    choice = ir.return_choice.not_nil!
    {choice.then_id, choice.else_id}.should eq({ids[2], ids[3]})
    ir.operations.last.left_id.should be_nil
    ir.returned_local_allocation.should be_nil
    ir.returned_allocation_index.should be_nil
    program.returned_allocations.should be_empty
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    calls = program.invocations.select { |call| call.method_ir.same?(ir) }
    calls.size.should eq(2)
    calls.each do |call|
      flow.origin_of_result(call, max_transfers: 64).unknown_reason.try(&.unresolved_reference?).should be_true
    end
    analysis = AdamasV2::ProjectNativeInstanceEscapeAnalysis
    facts = analysis.query_all(ir, max_operations: 128)
    facts.map(&.escape.escapes_to_caller?).should eq([true, true, true, true, true, false])
    trace = facts.first.evidence
    trace.last(3).should eq([choice.condition, choice.then_call, choice.else_call])
    short = analysis.query_all(ir, max_operations: trace.size - 1)
    short.all? { |fact| fact.escape.unknown? && fact.unknown_reason.try(&.budget_exhausted?) }.should be_true
    fields = AdamasV2::ProjectNativeInstanceTaintAnalysis.query(ir, max_operations: 128)
    fields.evidence.last(3).should eq(trace.last(3))
    schedule = AdamasV2::NativeInstanceOptimizationSchedule
    # Dropping either whole cycle would still preserve every physical field edge.
    schedule.closed_partition_for_spec?(ir, Set{ids[1], ids[3], ids[5]}).should be_false
    schedule.closed_partition_for_spec?(ir, Set{ids[0], ids[2], ids[4], ids[5]}).should be_false
    schedule.closed_partition_for_spec?(ir, Set{ids[5]}).should be_true
    with_scalar_policy_manifest(PARTIAL_GRAPH_PROFILE) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
      schedule.reference_forwards(plan, mode).should be_empty
      proof = schedule.run(plan, mode)
      proof.physical_root_count.should eq(11)
      ids.map { |id| proof.virtual_allocation?(ir, id) }.should eq([false, false, false, false, false, true])
      schedule.run(plan, mode, max_escape_operations: trace.size - 1).physical_root_count.should eq(13)
      schedule.run(plan, mode, max_field_operations: fields.evidence.size - 1).physical_root_count.should eq(13)
      calls.each_with_index do |call, index|
        plan.invocation_result_root_slot(call.result_id).should be_nil
        proof.invocation_physical_root_slot(plan, call).should eq(1 + 5 * index)
      end
      _, slots = plan.root_tables_for_spec
      slots[calls.first.result_id] = {1, 3}
      expect_raises(AdamasV2::ProjectNativeInstanceEmissionPlanError) { plan.validate! }.code.should eq("InvalidRootSlots")
    end

    ops = ir.operations
    replaced = AdamasV2::ProjectNativeInstanceIRReferenceChoice.new(choice.parameter_id, ids[1], choice.comparison,
      choice.condition, choice.then_call, choice.else_call, choice.threshold, choice.then_id)
    ops[-1] = AdamasV2::ProjectNativeInstanceIROperation.choice_for_spec(replaced, ops.last.source)
    expect_raises(ArgumentError, /exact constructed local references/) do
      AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, ops)
    end
    changed = AdamasV2::ProjectNativeInstanceIRReferenceChoice.new(choice.parameter_id, choice.else_id, choice.comparison,
      choice.condition, choice.then_call, choice.else_call, choice.threshold + 1, choice.then_id)
    ops[-1] = AdamasV2::ProjectNativeInstanceIROperation.choice_for_spec(changed, ops.last.source)
    expect_raises(ArgumentError, /guard or arms differ/) do
      AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, ops)
    end
  end

  it "tracks dynamic getter provenance per call and charges the complete path through cycles" do
    source = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr"))
      .sub("    first\n  end", "    if value > 11\n      second\n    else\n      dead_b\n    end\n  end")
    program = build_foreign_graph_variant(source)
    factories = program.invocations.select(&.method_ir.return_choice)
    getters = program.invocations.select(&.direct_reference_getter?)
    factories.size.should eq(2)
    getters.size.should eq(6)
    analysis = AdamasV2::ProjectNativeInstanceChoiceFlow
    flow = analysis.new(program, 64)
    projections = getters.map { |getter| flow.origin_of_result(getter).not_nil! }
    # second -> third -> first, dead_b -> dead_a -> dead_b. The first
    # write of second.link is overwritten before the factory returns.
    projections.each_with_index do |origin, index|
      origin.producer.same?(factories[index // 3]).should be_true
      origin.targets.should eq(index % 3 == 2 ? {2 => 0, 3 => 3} : {2 => 4, 3 => 1})
    end
    last = projections.last
    exact = analysis.new(program, last.cost)
    exact.origin_of_result(getters.last).try(&.targets).should eq(last.targets)
    short = analysis.new(program, last.cost - 1)
    short.origin_of_result(getters.last).try(&.targets).should be_nil
    short.origin_of_result(getters.first).try(&.targets).should eq(projections.first.targets)
    other = build_foreign_graph_variant(source).invocations.find!(&.direct_reference_getter?)
    other.result_id.should eq(getters.first.result_id)
    flow.origin_of_result(other).try(&.targets).should be_nil

    with_scalar_policy_manifest(PARTIAL_GRAPH_PROFILE) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      schedule = AdamasV2::NativeInstanceOptimizationSchedule
      mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
      schedule.choice_forwards(plan, AdamasV2::NativeInstanceOptimizationMode::Direct).size.should eq(0)
      schedule.choice_forwards(plan, mode, max_transfers: 0).size.should eq(0)
      expect_raises(ArgumentError) { schedule.choice_forwards(plan, mode, max_transfers: -1) }
      schedule.choice_forwards(plan, mode, max_transfers: last.cost - 1).keys.map(&.result_id).should eq(getters[0...-1].map(&.result_id))
      scheduled = schedule.choice_forwards(plan, mode)
      scheduled.size.should eq(getters.size)
      getters.each_with_index do |getter, index|
        actual = scheduled[getter]
        actual.producer.same?(projections[index].producer).should be_true
        actual.targets.should eq(projections[index].targets)
        actual.cost.should eq(projections[index].cost)
      end
    end
  end

  it "keeps dynamic getter provenance at the read across writes through a different alias" do
    source = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr"))
      .sub("    first\n  end", "    if value > 11\n      first\n    else\n      second\n    end\n  end")
    source = source.split("puts(one.read(1))", 2).first + <<-CRYSTAL
      alias_one = one
      saved = one.link(0)
      puts(alias_one.replace(two, 0))
      current = one.link(0)
      puts(saved.read(1))
      puts(current.read(1))
      puts(saved.link(0).read(1))
      CRYSTAL
    program = build_foreign_graph_variant(source)
    factories = program.invocations.select(&.method_ir.return_choice)
    getters = program.invocations.select(&.direct_reference_getter?)
    getters.size.should eq(3)
    flow = AdamasV2::ProjectNativeInstanceChoiceFlow.new(program, 64)
    saved = flow.origin_of_result(getters.first).not_nil!
    saved.producer.same?(factories.first).should be_true
    saved.targets.should eq({0 => 2, 2 => 4})
    current = flow.origin_of_result(getters[1]).not_nil!
    current.producer.same?(factories.last).should be_true
    current.targets.should eq({0 => 0, 2 => 2})
    # The saved object might be second, one of the possible holders.
    # This lookup may not reuse a pre-write fact about its link.
    flow.origin_of_result(getters.last).try(&.targets).should be_nil
  end

  it "drops incomplete dynamic getter provenance and recovers after a definite store" do
    source = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr")).split("    first\n  end", 2).first + <<-CRYSTAL
        if value > 15
          first.replace(second, 0)
        else
          first.replace(third, 0)
        end
        if value > 11
          first
        else
          second
        end
      end
    end

    owner = Node.new(10)
    selected = owner.local(12)
    puts(selected.link(0).read(1))
    puts(selected.replace(owner, 0))
    puts(selected.link(0).read(1))
    CRYSTAL
    program = build_foreign_graph_variant(source)
    getters = program.invocations.select(&.direct_reference_getter?)
    getters.size.should eq(2)
    flow = AdamasV2::ProjectNativeInstanceChoiceFlow.new(program, 64)
    flow.origin_of_result(getters.first).try(&.targets).should be_nil
    root = AdamasV2::ProjectNativeInstanceRootRef.new(0)
    flow.origin_of_result(getters.last).not_nil!.targets.should eq({0 => root, 2 => root})
    with_scalar_policy_manifest(PARTIAL_GRAPH_PROFILE) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      llvm = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
      symbol = plan.method_symbol(getters.first.method_ir)
      llvm.scan(/%value_(\d+) = call ptr @#{symbol}\(/).map(&.[1]).should eq([getters.first.result_id.to_s])
      llvm.should contain("%value_#{getters.last.result_id} = load volatile ptr, ptr %root_slot_0\n")
    end
  end

  it "drops dynamic getter provenance at a factory that calls another factory" do
    source = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr"))
      .sub("    first\n  end", "    if value > 11\n      first\n    else\n      second\n    end\n  end")
    outer = <<-CRYSTAL

        def outer(value : ::Int32) : ::Node
          made = ::Node.new(value)
          inner = made.local(value)
          made.replace(inner, 0)
          made
        end
      end

      owner = Node.new(10)
      selected = owner.local(12)
      puts(selected.link(0).read(1))
      other = owner.outer(3)
      puts(selected.link(0).read(1))
      puts(other.link(0).read(1))
      puts(selected.replace(owner, 0))
      puts(selected.link(0).read(1))
      CRYSTAL
    head = source[0, source.index!("\nend\n") + 1]
    {true, false}.each do |nested|
      text = head + outer
      text = text.sub("made.local(value)", "::Node.new(value)") unless nested
      program = build_foreign_graph_variant(text)
      getters = program.invocations.select(&.direct_reference_getter?)
      getters.size.should eq(4)
      flow = AdamasV2::ProjectNativeInstanceChoiceFlow.new(program, 64)
      before, after, inside, stored = getters.map { |getter| flow.origin_of_result(getter).try(&.targets) }
      before.should_not be_nil
      after.should eq(nested ? nil : before)
      inside.should be_nil if nested
      root = AdamasV2::ProjectNativeInstanceRootRef.new(0)
      stored.should eq({0 => root, 2 => root})
    end
  end

  it "bounds dynamic getter provenance by distinct factory results after nested choices and forwarding" do
    prefix = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr")).split("    first = ", 2).first
    {8, 9}.each do |count|
      nodes = (0...count).map { |i| "    n#{i} = ::Node.new(#{i})" }.join("\n")
      choice = (1...count).reduce("n0") { |arm, i| "if value > #{i}\n  n#{i}\nelse\n  #{arm}\nend" }
      source = prefix + nodes + "\n" + choice + <<-CRYSTAL

        end
        def keep(other : ::Node) : ::Node
          self
        end
        def pick(other : ::Node) : ::Node
          other
        end
      end

      owner = Node.new(10)
      selected = owner.local(11)
      held = selected.keep(owner)
      chosen = owner.pick(held)
      puts(chosen.link(0).read(0))
      CRYSTAL
      program = build_foreign_graph_variant(source)
      getter = program.invocations.find!(&.direct_reference_getter?)
      origin = AdamasV2::ProjectNativeInstanceChoiceFlow.new(program, 64).origin_of_result(getter).not_nil!
      origin.producer.same?(program.invocations.first).should be_true
      origin.targets.should eq((0...count).to_h { |i| {i, i} })
      with_scalar_policy_manifest(PARTIAL_GRAPH_PROFILE) do |path|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
        mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
        scheduled = AdamasV2::NativeInstanceOptimizationSchedule.choice_forwards(plan, mode)
        scheduled.has_key?(getter).should eq(count == 8)
        llvm = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode)
        symbol = plan.method_symbol(getter.method_ir)
        llvm.includes?("%value_#{getter.result_id} = call ptr @#{symbol}(").should eq(count == 9)
      end
    end
  end

  it "keeps independent factory choices scoped to their producer through a saved link and alias writes" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-independent-factories/main.cr"))
    source = source.split("b = factory.wrap", 2).first + <<-CRYSTAL
      chosen = a.item(0)
      saved = chosen.link(0)
      puts(chosen.replace(owner, 0))
      current = chosen.link(0)
      puts(left.link(0).read(1))
      puts(right.link(0).read(1))
      puts(saved.read(1))
      puts(current.read(1))
      CRYSTAL
    program = build_foreign_graph_variant(source)
    factories = program.invocations.select(&.method_ir.return_choice)
    getters = program.invocations.select(&.direct_reference_getter?)
    factories.size.should eq(3)
    getters.size.should eq(5)
    flow = AdamasV2::ProjectNativeInstanceChoiceFlow.new(program, 64)
    saved = flow.origin_of_result(getters[1]).not_nil!
    saved.producer.same?(factories.last).should be_true
    saved.targets.keys.sort.should eq([0, 1])
    # Both children use the same constructor ordinals in different calls.
    # The link follows the opposite member of each two-node cycle.
    {0, 1}.each do |i|
      child = saved.targets[i].as(AdamasV2::ProjectNativeInstanceChoiceOrigin)
      child.producer.same?(factories[i]).should be_true
      child.targets.should eq({1 => 2, 2 => 1})
    end
    short = AdamasV2::ProjectNativeInstanceChoiceFlow.new(program, saved.cost - 1)
    short.origin_of_result(getters.first).nil?.should be_false
    short.origin_of_result(getters[1]).nil?.should be_true
    current = flow.origin_of_result(getters[2]).not_nil!
    root = AdamasV2::ProjectNativeInstanceRootRef.new(0)
    current.targets.should eq({0 => root, 1 => root})
    # Either original receiver could have been written through chosen.
    flow.origin_of_result(getters[3]).nil?.should be_true
    flow.origin_of_result(getters[4]).nil?.should be_true
  end

  it "shares each arm predicate separately across two projections of a three-way cycle" do
    original = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr"))
    source = original.split("    first\n  end", 2).first + <<-CRYSTAL
        if value > 50
          third
        else
          if value > 20
            second
          else
            first
          end
        end
      end
    end

    owner = Node.new(10)
    chosen = owner.local(31)
    next_node = chosen.link(0)
    puts(next_node.read(1))
    puts(next_node.link(0).read(1))
    CRYSTAL
    program = build_foreign_graph_variant(source)
    getters = program.invocations.select(&.direct_reference_getter?)
    getters.size.should eq(2)
    with_scalar_policy_manifest(PARTIAL_GRAPH_PROFILE) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
      ir = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode)
      # The two steps rotate the cycle by different distances. Share both
      # comparisons, but keep the target mapping specific to each step.
      arms = ir.scan(/(%\w+) = icmp eq ptr %selected_root_\d+, (%root_slot_\d+)\n/)
      arms.size.should eq(2)
      arms.map { |arm| arm[2] }.uniq.size.should eq(2)
      arms.each do |arm|
        targets = getters.map do |getter|
          ir.match(/%choice_root_#{getter.result_id}_select_\d+ = select i1 #{arm[1]}, ptr (%root_slot_\d+),/).not_nil![1]
        end
        targets.uniq.size.should eq(2)
      end
    end
  end

  it "groups scattered equal targets by root slot even when distinct nodes hold the same value" do
    prefix = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr")).split("    first = ", 2).first
    source = prefix + <<-CRYSTAL
        a = ::Node.new(7)
        b = ::Node.new(7)
        c = ::Node.new(7)
        d = ::Node.new(7)
        e = ::Node.new(7)
        f = ::Node.new(7)
        g = ::Node.new(7)
        h = ::Node.new(7)
        a.replace(c, 0)
        b.replace(h, 0)
        c.replace(a, 0)
        d.replace(b, 0)
        e.replace(a, 0)
        f.replace(a, 0)
        g.replace(b, 0)
        if value > 3
          f
        else
          if value > 2
            g
          else
            if value > 1
              c
            else
              if value > 0
                d
              else
                e
              end
            end
          end
        end
      end
    end

    owner = Node.new(10)
    chosen = owner.local(1)
    first = chosen.link(0)
    second = chosen.link(0)
    third = first.link(0)
    fourth = third.link(0)
    puts(first.read(1))
    puts(second.read(2))
    puts(third.read(3))
    puts(fourth.read(4))
    CRYSTAL
    program = build_foreign_graph_variant(source)
    choice = program.invocations.find!(&.method_ir.return_choice)
    getters = program.invocations.select(&.direct_reference_getter?)
    getters.size.should eq(4)
    with_scalar_policy_manifest(PARTIAL_GRAPH_PROFILE) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
      ir = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode)
      # The same predicate selects b/h/h for g and d, or a/c/a otherwise.
      # The last selection differs from each earlier one by just one arm.
      comparisons = ir.scan(/(%\w+) = icmp eq ptr %selected_root_#{choice.result_id}, %root_slot_(\d+)\n/)
      comparisons.map { |m| m[2] }.sort.should eq(["4", "7"])
      ir.scan(/= or i1 /).size.should eq(1)
      either = ir.match(/(%\w+) = or i1 (%\w+), (%\w+)\n/).not_nil!
      [either[2], either[3]].sort.should eq(comparisons.map { |m| m[1] }.sort)
      selects = ir.scan(/(%choice_root_\d+_select_\d+) = select i1 (%\w+), ptr (%\w+), ptr (%\w+)\n/)
      selects.size.should eq(3)
      { {2, 1}, {8, 3}, {8, 1} }.each_with_index do |(yes, no), index|
        selection = selects[index]
        {selection[2], selection[3], selection[4]}.should eq({either[1], "%root_slot_#{yes}", "%root_slot_#{no}"})
      end
      getters.each_with_index do |getter, index|
        slot = selects[{0, 0, 1, 2}[index]][1]
        ir.should contain("%value_#{getter.result_id} = load volatile ptr, ptr #{slot}\n")
      end
    end
  end

  it "keeps the original outer selection when an inverse appears between identical reads" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-inverted-choice/main.cr"))
      .split("b = factory.choose", 2).first + <<-CRYSTAL
      puts(a.link(0).read(1))
      puts(a.item(0).read(1))
      puts(a.link(0).read(2))
      CRYSTAL
    program = build_foreign_graph_variant(source)
    first, _, last = program.invocations.select(&.direct_reference_getter?)
    with_scalar_policy_manifest(PARTIAL_GRAPH_PROFILE) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      ir = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
      slot = ir.match(/%value_#{first.result_id} = load volatile ptr, ptr (%\w+)\n/).not_nil![1]
      ir.should contain("%value_#{last.result_id} = load volatile ptr, ptr #{slot}\n")
      ir.scan(/%choice_root_\w+ = select i1 /).size.should eq(3)
    end
  end

  it "limits inverse reuse to the keys masked by the enclosing selection" do
    # Fields across A..F map to YYYYXX, ZZYYXX and ZXYYXX. For the last
    # field B is no longer masked, so reusing the first selection would
    # return Y instead of X. The inner C/D test must be emitted there.
    prefix = File.read(File.join(__DIR__, "fixtures/instance-bridge-inverted-choice/main.cr")).split("class Holder", 2).first
    source = prefix + <<-CRYSTAL
    class Holder
      def initialize(@item : ::Node, @link : ::Node, @other : ::Node)
      end

      def choose(x : ::Node, y : ::Node, z : ::Node, choice : ::Int32) : ::Holder
        a = ::Holder.new(y, z, z)
        b = ::Holder.new(y, z, x)
        c = ::Holder.new(y, y, y)
        d = ::Holder.new(y, y, y)
        e = ::Holder.new(x, x, x)
        f = ::Holder.new(x, x, x)
        if choice > 4
          a
        else
          if choice > 3
            b
          else
            if choice > 2
              c
            else
              if choice > 1
                d
              else
                if choice > 0
                  e
                else
                  f
                end
              end
            end
          end
        end
      end

      def item(unused : ::Int32) : ::Node
        @item
      end

      def link(unused : ::Int32) : ::Node
        @link
      end

      def other(unused : ::Int32) : ::Node
        @other
      end
    end

    x = Node.new(11)
    y = Node.new(71)
    z = Node.new(91)
    factory = Holder.new(x, y, z)
    chosen = factory.choose(x, y, z, 4)
    puts(chosen.item(0).read(0))
    puts(chosen.link(0).read(0))
    puts(chosen.other(0).read(0))
    puts(chosen.link(0).read(1))
    CRYSTAL
    program = build_foreign_graph_variant(source)
    item, link, other, again = program.invocations.select(&.direct_reference_getter?)
    with_scalar_policy_manifest(PARTIAL_GRAPH_PROFILE) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
      ir = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode)
      first = ir.match(/%value_#{item.result_id} = load volatile ptr, ptr (%\w+)\n/).not_nil![1]
      ir.scan(/%choice_root_#{item.result_id}_\w+ = or i1 /).size.should eq(1)
      ir.scan(/%choice_root_#{link.result_id}_\w+ = select i1 /).size.should eq(1)
      ir.should match(/%choice_root_#{link.result_id}_select_\d+ = select i1 %\w+, ptr %\w+, ptr #{first}\n/)
      ir.scan(/%choice_root_#{other.result_id}_\w+ = select i1 /).size.should eq(2)
      ir.scan(/%choice_root_#{other.result_id}_\w+ = or i1 /).size.should eq(1)
      # The newly available direct C/D choice must not displace the inverse.
      slot = ir.match(/%value_#{link.result_id} = load volatile ptr, ptr (%\w+)\n/).not_nil![1]
      ir.should contain("%value_#{again.result_id} = load volatile ptr, ptr #{slot}\n")
    end
  end

  it "restricts repeated guards separately on both paths and preserves the strong store" do
    prefix = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr")).split("    first = ", 2).first
    source = prefix + <<-CRYSTAL
        a = ::Node.new(11)
        b = ::Node.new(71)
        c = ::Node.new(91)
        if value > 0
          if value > 0
            a.replace(b, 0)
          else
            a.replace(c, 0)
          end
        else
          if value > 0
            a.replace(c, 0)
          else
            a.replace(b, 0)
          end
        end
        if value > 0
          if value > 0
            a
          else
            b
          end
        else
          if value > 0
            b
          else
            c
          end
        end
      end
    end

    owner = Node.new(10)
    chosen = owner.local(1)
    puts(chosen.link(0).read(1))
    CRYSTAL
    # Inverting both levels keeps b. Inverting only the outer setter picks c.
    variants = {source => 3, source.gsub("if value > 0", "unless value > 0") => 3,
                source.sub("if value > 0", "unless value > 0") => 4}
    variants.each do |variant, target|
      program = build_foreign_graph_variant(variant)
      with_scalar_policy_manifest(PARTIAL_GRAPH_PROFILE) do |path|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
        setter = plan.method_irs.find! { |entry| entry.method.name == "replace" }
        AdamasV2::NativeInstanceOptimizationMode.values.each do |mode|
          ir = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode)
          ir.scan(/%link_argument_\d+(?:_\d+)? = select i1 /).size.should eq(mode.field_forwarding_enabled? ? 0 : 3)
          ir.scan(/%return_root_\d+(?:_\d+)? = select i1 /).size.should eq(mode.field_forwarding_enabled? ? 1 : 3)
          ir.scan(/call i32 @#{plan.method_symbol(setter)}\(/).size.should eq(1)
          ir.scan(/call ptr @GC_malloc\(/).size.should eq(4)
          if mode.field_forwarding_enabled?
            ir.should contain("call i32 @#{plan.method_symbol(setter)}(ptr %value_2, ptr %value_#{target}, i32 0)")
          end
        end
      end
    end
  end

  it "folds identical link and return arms without dropping the strong store or the outer choice" do
    prefix = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr")).split("    first = ", 2).first
    source = prefix + <<-CRYSTAL
        a = ::Node.new(value)
        same = a
        b = ::Node.new(value)
        if value > 0
          b.replace(a, 0)
        else
          b.replace(same, 0)
        end
        if value > 5
          b
        else
          if value > 1
            a
          else
            same
          end
        end
      end
    end

    owner = Node.new(10)
    chosen = owner.local(1)
    puts(chosen.link(0).read(1))
    CRYSTAL
    # Even a comparison whose arms denote the same object needs source authority.
    expect_raises(Exception, /UnsupportedReferenceReturn/) do
      build_foreign_graph_variant(source.sub("if value > 1", "if value < 1"))
    end
    program = build_foreign_graph_variant(source)
    with_scalar_policy_manifest(PARTIAL_GRAPH_PROFILE) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      setter = plan.method_irs.find! { |entry| entry.method.name == "replace" }
      AdamasV2::NativeInstanceOptimizationMode.values.each do |mode|
        original = mode.direct? || mode.empty_schedule? || mode.elide_local_ownership?
        ir = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode)
        ir.scan(/%link_argument_\d+ = select i1 /).size.should eq(original ? 1 : 0)
        ir.scan(/%return_root_\d+(?:_\d+)? = select i1 /).size.should eq(original ? 2 : 1)
        cuts = ir.scan(/%link_condition_\d+ = icmp sgt i32 %argument, (\d+)\n/).map(&.[1])
        cuts.sort.should eq(original ? %w(0 1 5) : %w(5))
        ir.scan(/call i32 @#{plan.method_symbol(setter)}\(/).size.should eq(1)
        ir.scan(/call ptr @GC_malloc\(/).size.should eq(3)
      end
    end
  end

  it "narrows nested setter thresholds and restores the sibling interval" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-independent/main.cr"))
    start = source.index("    a.replace(d, 0)").not_nil!
    finish = source.index("    b_alias.step", start).not_nil!
    branch = <<-CRYSTAL
        if x > 10
          if x > 20
            hub.replace(b, 0)
          else
            if x > 5
              hub.replace(c, 0)
            else
              hub.replace(d, 0)
            end
          end
        else
          if x > 20
            hub.replace(d, 0)
          else
            if x > 0
              hub.replace(d, 0)
            else
              hub.replace(b, 0)
            end
          end
        end
      CRYSTAL
    program = build_foreign_graph_variant(source[0, start] + branch + "\n" + source[finish..])
    # Keep the setter physical even under scalar replacement.
    with_scalar_policy_manifest("bdwgc-8.2.12-scanned-instance-v1") do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      method_ir = plan.method_irs.find! { |entry| entry.method.name == "local" }
      op = method_ir.operations.find! { |entry| entry.scalar_call.try(&.choice) }
      setter = op.scalar_call.not_nil!.target
      _, b, c, d, hub = method_ir.allocations.map { |entry| "%value_#{entry.result_id}" }
      AdamasV2::NativeInstanceOptimizationMode.values.each do |mode|
        original = mode.direct? || mode.empty_schedule? || mode.elide_local_ownership?
        llvm = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode)
        selects = llvm.scan(/(%link_argument_\d+(?:_\d+)?) = select i1 (%\w+), ptr (%\w+), ptr (%\w+)/)
        selects.size.should eq(original ? 5 : 3)
        llvm.scan(/call i32 @#{plan.method_symbol(setter)}\(/).size.should eq(1)
        llvm.scan(/call ptr @GC_malloc\(/).size.should eq(8)
        comparisons = llvm.scan(/(%link_condition_\d+) = icmp sgt i32 %argument, (-?\d+)/)
        comparisons.map(&.[2].to_i).sort.should eq(original ? [0, 5, 10, 20] : [0, 10, 20])
        next if original
        conditions = comparisons.to_h { |m| {m[2], m[1]} }
        high = selects.find! { |m| m[2] == conditions["20"] && m[3] == b && m[4] == c }
        low = selects.find! { |m| m[2] == conditions["0"] && m[3] == d && m[4] == b }
        root = selects.find! { |m| m[2] == conditions["10"] && m[3] == high[1] && m[4] == low[1] }
        llvm.should match(/call i32 @#{plan.method_symbol(setter)}\(ptr #{hub}, ptr #{root[1]}, i32 0\)/)
      end
    end
  end

  it "keeps independent predicates and restores them between nested setter arms" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-independent/main.cr"))
    start = source.index("    if x > 0\n      if y > 0").not_nil!
    finish = source.index("    b_alias.step", start).not_nil!
    branch = <<-CRYSTAL
        if x > 10
          if y > 10
            unless x > 10
              hub.replace(d, 0)
            else
              hub.replace(b, 0)
            end
          else
            if x > 20
              hub.replace(d, 0)
            else
              hub.replace(c, 0)
            end
          end
        else
          if y > 10
            hub.replace(d, 0)
          else
            hub.replace(c, 0)
          end
        end
      CRYSTAL
    source = source[0, start] + branch + "\n" + source[finish..]
    # The first d store is impossible, but its source still needs a valid setter.
    expect_raises(Exception, /MethodRejected:UnsupportedLocalAllocationCall/) do
      build_foreign_graph_variant(source.sub("hub.replace(d, 0)", "hub.step(0)"))
    end
    program = build_foreign_graph_variant(source)
    with_scalar_policy_manifest(PARTIAL_GRAPH_PROFILE) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      method_ir = plan.method_irs.find! { |entry| entry.method.name == "local" }
      op = method_ir.operations.select { |entry| entry.scalar_call.try(&.choice) }[1]
      {AdamasV2::NativeInstanceOptimizationMode::Direct,
       AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields}.each do |mode|
        llvm = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode)
        selects = llvm.scan(/%link_argument_#{op.result_id}(?:_\d+)? = select i1 (%\w+), ptr /).map(&.[1])
        selects.size.should eq(mode.direct? ? 5 : 4)
        # y > 10 is live on each side of x > 10. x > 20 is a separate test.
        selects.uniq.size.should eq(3)
      end
    end
  end

  it "bounds independent factory choices across the complete getter projection" do
    original = File.read(File.join(__DIR__, "fixtures/instance-bridge-independent-factories/main.cr"))
    {4, 5}.each do |count|
      nodes = (0...count).map { |i| "    n#{i} = ::Node.new(#{i})" }.join("\n")
      choice = (1...count).reduce("n0") { |arm, i| "if value > #{i}\n  n#{i}\nelse\n  #{arm}\nend" }
      source = original.sub(/    dead = .*?\n  end/m, "#{nodes}\n#{choice}\n  end")
        .split("b = factory.wrap", 2).first + "puts(a.item(0).read(1))\n"
      program = build_foreign_graph_variant(source)
      getter = program.invocations.find!(&.direct_reference_getter?)
      origin = AdamasV2::ProjectNativeInstanceChoiceFlow.new(program, 64).origin_of_result(getter).not_nil!
      leaves = origin.targets.values.sum { |arm| arm.as(AdamasV2::ProjectNativeInstanceChoiceOrigin).targets.size }
      leaves.should eq(count * 2)
      with_scalar_policy_manifest(PARTIAL_GRAPH_PROFILE) do |path|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
        mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
        scheduled = AdamasV2::NativeInstanceOptimizationSchedule.choice_forwards(plan, mode)
        scheduled.has_key?(getter).should eq(count == 4)
        llvm = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode)
        symbol = plan.method_symbol(getter.method_ir)
        llvm.includes?("%value_#{getter.result_id} = call ptr @#{symbol}(").should eq(count == 5)
        llvm.includes?("%choice_root_#{getter.result_id}_").should eq(count == 4)
      end
    end
  end

  it "rejects dynamic return choices with missing, effectful or nonlocal arms and unsupported comparisons" do
    source = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr"))
    {"if value > 11\n      first\n    end",
     "if value > 11\n      first.step(1)\n      first\n    else\n      second\n    end",
     "if value > 11\n      self\n    else\n      second\n    end",
     "if value > 11\n      first\n    else\n      value\n    end",
     "if value < 11\n      first\n    else\n      second\n    end"}.each do |body|
      variant = source.sub("    first\n  end", "    #{body}\n  end")
      expect_raises(Exception, /UnsupportedReferenceReturn/) { build_foreign_graph_variant(variant) }
    end
  end

  it "refuses a return of a formal or the receiver in an allocating method" do
    source = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr"))
    {"value", "self"}.each do |name|
      variant = source.sub("    first\n  end", "    #{name}\n  end")
      expect_raises(Exception, /UnsupportedReferenceReturn/) { build_foreign_graph_variant(variant) }
    end
  end
end

private THREAD_GRAPH_PROJECT   = File.realpath(File.join(__DIR__, "fixtures/instance-bridge-thread-graph"))
private THREAD_CAPTURE_PROJECT = File.realpath(File.join(__DIR__, "fixtures/instance-bridge-thread-capture"))

describe "joined thread getter capture provenance" do
  it "follows the returned argument and self through historical getters" do
    forwarding = <<-CRYSTAL
      def choose(other : ::Node) : ::Node
        other
      end

      def itself(other : ::Node) : ::Node
        self
      end
    CRYSTAL
    source = File.read(File.join(THREAD_CAPTURE_PROJECT, "main.cr"))
      .sub("class Node\n", "class Node\n#{forwarding}\n")
      .split("puts(a.replace(b, 0))").first + <<-CRYSTAL
      chosen = a.choose(b)
      saved = chosen.itself(c)
      payload = saved.item(0)
      puts(saved.replace_item(first, 0))
      result = 0
      ::Thread.new { result = payload.bump(1) }.join
      puts(result)
      CRYSTAL
    program = build_foreign_graph_variant(source)
    first, second, third, a, b, c = program.constructions
    choose, itself, item, replace = program.invocations
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    origin = flow.origin_of_result(item, max_transfers: 3)
    origin.allocation.not_nil!.same?(second).should be_true
    origin.transfers.map(&.call_source).should eq([item.source, itself.source, choose.source])
    origin.transfers[1].argument_source.should be_nil
    origin.transfers[2].argument_source.should eq(choose.argument_source)
    origin.transfers.first.field_retention.not_nil!.holder.should eq(b)
    origin.transfers.map(&.call_source).should_not contain(replace.source)
    (0...3).each do |budget|
      partial = flow.origin_of_result(item, max_transfers: budget)
      partial.allocation.should be_nil
      partial.unknown_reason.should eq(AdamasV2::ProjectNativeInstanceReferenceUnknown::BudgetExhausted)
      partial.transfers.should eq(origin.transfers.first(budget))
    end
    (0..4).each do |budget|
      publication = flow.thread_publication(second, max_operations: budget)
      if budget == 4
        publication.state.known_present?.should be_true
        publication.witness.not_nil!.transfers.should eq(origin.transfers)
      else
        publication.state.unknown?.should be_true
        publication.unknown_reason.should eq(AdamasV2::ProjectNativeInstanceReferenceUnknown::BudgetExhausted)
      end
    end
    [first, third, a, b, c].each do |decoy|
      flow.thread_publication(decoy, max_operations: 4).state.known_absent?.should be_true
    end
  end

  it "keeps a forwarded getter unknown when its selected field was invalidated" do
    methods = <<-CRYSTAL
      def choose(other : ::Node) : ::Node
        other
      end

      def maybe(other : ::Node, depth : ::Int32) : ::Int32
        if depth > 0
          self.replace(other, depth &- 1)
        else
          0
        end
      end
    CRYSTAL
    source = File.read(File.join(THREAD_CAPTURE_PROJECT, "main.cr"))
      .sub("class Node\n", "class Node\n#{methods}\n")
      .split("puts(a.replace(b, 0))").first + <<-CRYSTAL
      puts(b.maybe(c, 1))
      linked = b.link(0)
      chosen = a.choose(linked)
      payload = chosen.item(0)
      result = 0
      ::Thread.new { result = payload.bump(1) }.join
      puts(result)
      CRYSTAL
    program = build_foreign_graph_variant(source)
    item = program.invocations.last
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    origin = flow.origin_of_result(item, max_transfers: 64)
    origin.allocation.should be_nil
    origin.unknown_reason.try(&.unresolved_reference?).should be_true
    analysis = AdamasV2::ProjectNativeInstanceEscapeAnalysis
    closure = analysis.thread_publication(program, max_operations: 64)
    program.constructions.each do |allocation|
      publication = flow.thread_publication(allocation, max_operations: 64)
      publication.state.unknown?.should be_true
      publication.unknown_reason.try(&.unresolved_reference?).should be_true
      closure.query(allocation).escape.unknown?.should be_true
    end

    # The same unknown receiver does not invalidate the returned argument.
    other = build_foreign_graph_variant(source.sub("a.choose(linked)", "linked.choose(a)"))
    known = analysis.thread_publication(other, max_operations: 3).query(other.constructions.first)
    known.escape.escapes_to_thread?.should be_true
    known.transfers.map(&.result_id).should eq([3, 2])
  end

  it "distinguishes histories of aliases even when the worker sees the same object" do
    {"self" => 0, "other" => 1}.each do |returned, selected|
      source = File.read(File.join(THREAD_CAPTURE_PROJECT, "main.cr"))
        .sub("class Node\n", "class Node\n  def choose(other : ::Node) : ::Node\n    #{returned}\n  end\n")
        .split("puts(a.replace(b, 0))").first + <<-CRYSTAL
        left = a.link(0)
        right = a.link(1)
        chosen = left.choose(right)
        result = 0
        ::Thread.new { result = chosen.item(0).bump(1) }.join
        puts(result)
        CRYSTAL
      program = build_foreign_graph_variant(source)
      first, _, _, a = program.constructions
      analysis = AdamasV2::ProjectNativeInstanceEscapeAnalysis
      closure = analysis.thread_publication(program, max_operations: 4)
      child = closure.query(first)
      child.escape.escapes_to_thread?.should be_true
      child.path.map(&.holder).should eq([a])
      child.transfers.map(&.result_id).should eq([2, selected])
      child.transfers.should eq(closure.query(a).transfers)
      short = analysis.thread_publication(program, max_operations: 3)
      short.query(first).escape.unknown?.should be_true
    end
  end

  it "charges the complete main getter chain and retains its exact witnesses" do
    _, program = build_instance_program(THREAD_CAPTURE_PROJECT, "thread-getter-capture")
    first, second, third, a, b, c = program.constructions
    replace, link, item, _, _, rewire, change_item = program.invocations
    thread = program.joined_thread.not_nil!
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    origin = flow.origin_of_result(item, max_transfers: 64)
    origin.allocation.not_nil!.same?(second).should be_true
    origin.transfers.map(&.call_source).should eq([item.source, link.source, replace.source])
    origin.transfers.last.field_store.not_nil!.source.should eq(replace.method_ir.reference_tail.not_nil!.store.not_nil!.source)
    origin.transfers.last.argument_source.should eq(replace.argument_source)
    origin.transfers.first.field_retention.not_nil!.holder.should eq(b)
    origin.transfers.first.field_retention.not_nil!.retained.should eq(second)
    origin.transfers.map(&.call_source).should_not contain(rewire.source)
    edges, unresolved = flow.thread_strong_edges(b)
    unresolved.should be_false
    edges.first.retained.should eq(first)
    edges.first.call_source.should eq(change_item.source)
    (0...origin.transfers.size).each do |budget|
      partial = flow.origin_of_result(item, max_transfers: budget)
      partial.allocation.should be_nil
      partial.unknown_reason.should eq(AdamasV2::ProjectNativeInstanceReferenceUnknown::BudgetExhausted)
      partial.transfers.should eq(origin.transfers.first(budget))
    end
    origin.transfers.clear
    origin = flow.origin_of_result(item, max_transfers: 64)

    cost = origin.transfers.size + 1
    (0..cost).each do |budget|
      fact = flow.thread_publication(second, max_operations: budget)
      if budget == cost
        fact.state.known_present?.should be_true
        fact.witness.not_nil!.transfers.should eq(origin.transfers)
        fact.witness.not_nil!.call_source.should eq(thread.capture.source)
        fact.witness.not_nil!.join_source.should eq(thread.source)
      else
        fact.state.unknown?.should be_true
        fact.unknown_reason.should eq(AdamasV2::ProjectNativeInstanceReferenceUnknown::BudgetExhausted)
      end
    end
    absent = flow.thread_publication(b, max_operations: cost)
    absent.state.known_absent?.should be_true
    closure = AdamasV2::ProjectNativeInstanceEscapeAnalysis.thread_publication(program, max_operations: cost)
    closure.query(second).escape.escapes_to_thread?.should be_true
    [first, third, a, b, c].each { |allocation| closure.query(allocation).escape.no_escape?.should be_true }
    (0...cost).each do |budget|
      short = AdamasV2::ProjectNativeInstanceEscapeAnalysis.thread_publication(program, max_operations: budget)
      program.constructions.each do |allocation|
        fact = short.query(allocation)
        fact.escape.unknown?.should be_true
        fact.unknown_reason.try(&.budget_exhausted?).should be_true
        fact.transfers.should be_empty
      end
    end
    positive = closure.query(second)
    positive.transfers.should eq(origin.transfers)
    positive.transfers.clear
    closure.query(second).transfers.should eq(origin.transfers)
    witness = flow.thread_publication(second, max_operations: cost).witness.not_nil!
    witness.transfers.clear
    witness.transfers.should eq(origin.transfers)
  end

  it "deduplicates shared getter evidence for a store receiver and its value" do
    source = File.read(File.join(THREAD_CAPTURE_PROJECT, "main.cr"))
      .sub("payload = saved.item(0)", "puts(saved.replace(saved, 0))\nagain = saved.link(0)\npayload = again.item(0)")
    program = build_foreign_graph_variant(source)
    second = program.constructions[1]
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    calls = program.invocations
    item = calls.find!(&.method_ir.method.name.==("item"))
    origin = flow.origin_of_result(item, max_transfers: 64)
    origin.allocation.not_nil!.same?(second).should be_true
    ids = origin.transfers.map(&.result_id)
    ids.uniq.should eq(ids)
    # The two paths to saved share both its getter and the original store.
    ids.should eq([4, 3, 1, 0, 2])
    store = origin.transfers.last
    store.field_store.should_not be_nil
    replacement = calls[2]
    store.call_source.should eq(replacement.source)
    store.argument_source.should eq(replacement.argument_source)
    short = flow.origin_of_result(item, max_transfers: 3)
    short.unknown_reason.should eq(AdamasV2::ProjectNativeInstanceReferenceUnknown::BudgetExhausted)
    short.transfers.should eq(origin.transfers.first(3))
    closure = AdamasV2::ProjectNativeInstanceEscapeAnalysis.thread_publication(program, max_operations: 6)
    closure.query(second).transfers.should eq(origin.transfers)
    closure.query(second).escape.escapes_to_thread?.should be_true
  end

  it "reads the captured node at handoff and follows its current strong fields" do
    source = File.read(File.join(THREAD_CAPTURE_PROJECT, "main.cr"))
      .sub("result = 0", "puts(b.replace(c, 0))\nresult = 0")
      .sub("payload.bump(1)", "saved.item(7).bump(1)")
    program = build_foreign_graph_variant(source)
    first, second, third, a, b, c = program.constructions
    thread = program.joined_thread.not_nil!
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    thread.getter_call.should_not be_nil
    link = program.invocations.find!(&.method_ir.method.name.==("link"))
    origin = flow.origin_of_result(link, max_transfers: 64)
    origin.allocation.not_nil!.same?(b).should be_true
    cost = origin.transfers.size + 3
    closure = AdamasV2::ProjectNativeInstanceEscapeAnalysis.thread_publication(program, max_operations: cost)
    closure.query(b).transfers.should eq(origin.transfers)
    closure.query(b).path.should be_empty
    closure.query(first).path.map(&.holder).should eq([b])
    closure.query(c).path.map(&.holder).should eq([b])
    closure.query(third).unknown_reason.try(&.budget_exhausted?).should be_true
    # Expanding c requires one more operation to certify its payload.
    full = AdamasV2::ProjectNativeInstanceEscapeAnalysis.thread_publication(program, max_operations: cost + 1)
    full.query(third).path.map(&.holder).should eq([b, c])
    full.query(third).transfers.should eq(origin.transfers)
    [second, a].each { |allocation| full.query(allocation).escape.no_escape?.should be_true }
    edges, unresolved = flow.thread_strong_edges(b)
    unresolved.should be_false
    edges.map(&.retained).should eq([first, c])
  end

  it "leaves an unresolved getter capture unknown after a guarded store" do
    guarded = <<-CRYSTAL
      def maybe(other : ::Node, depth : ::Int32) : ::Int32
        if depth > 0
          self.replace(other, depth &- 1)
        else
          0
        end
      end
    CRYSTAL
    source = File.read(File.join(THREAD_CAPTURE_PROJECT, "main.cr"))
      .sub("class Node\n", "class Node\n#{guarded}\n")
      .sub("got = a.link(0)", "puts(a.maybe(c, 1))\ngot = a.link(0)")
    program = build_foreign_graph_variant(source)
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    closure = AdamasV2::ProjectNativeInstanceEscapeAnalysis.thread_publication(program, max_operations: 64)
    program.constructions.each do |allocation|
      publication = flow.thread_publication(allocation, max_operations: 64)
      publication.state.unknown?.should be_true
      publication.unknown_reason.try(&.unresolved_reference?).should be_true
      fact = closure.query(allocation)
      fact.escape.unknown?.should be_true
      fact.unknown_reason.try(&.uncovered_use?).should be_true
      fact.transfers.should be_empty
      fact.path.should be_empty
    end
  end
end

describe "joined thread graph publication" do
  it "publishes the first fresh field value across a later identical factory call" do
    source = File.read(File.join(THREAD_CAPTURE_PROJECT, "main.cr"))
    fresh = <<-CRYSTAL
      def fresh(value : ::Int32) : ::Payload
        child = ::Payload.new(value)
        child
      end
    CRYSTAL
    source = source.sub("class Payload\n", "class Payload\n#{fresh}\n")
    source = source.split("first = Payload.new", 2).first + <<-CRYSTAL
      factory = Payload.new(0)
      a = Node.new(factory)
      first = factory.fresh(11)
      puts(a.replace_item(first, 0))
      second = factory.fresh(11)
      result = 0
      ::Thread.new { result = a.item(0).bump(1) }.join
      puts(result)
      CRYSTAL
    program = build_foreign_graph_variant(source)
    factory, node = program.constructions
    first, second = program.returned_allocations
    closure = AdamasV2::ProjectNativeInstanceEscapeAnalysis.thread_publication(program, max_operations: 2)
    fact = closure.query(first)
    fact.escape.escapes_to_thread?.should be_true
    fact.path.map(&.holder).should eq([node])
    fact.path.first.retained.same?(first).should be_true
    [factory, second].each { |outside| closure.query(outside).escape.no_escape?.should be_true }
    partial = AdamasV2::ProjectNativeInstanceEscapeAnalysis.thread_publication(program, max_operations: 1)
    partial.query(first).unknown_reason.try(&.budget_exhausted?).should be_true
  end

  it "publishes the captured receiver and its strong graph with a bounded walk" do
    _, program = build_instance_program(THREAD_GRAPH_PROJECT, "thread-graph-budget")
    first, second, third, a, b, c = program.constructions
    thread = program.joined_thread.not_nil!
    analysis = AdamasV2::ProjectNativeInstanceEscapeAnalysis
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    snapshot = program.inventory.bridge.hir_snapshot
    snapshot.resolve(thread.published_at).name.should eq("new")
    snapshot.resolve(thread.source).name.should eq("join")
    snapshot.resolve(thread.capture.source).name.should eq("item")
    flow.thread_publication(b, max_operations: 1).state.known_present?.should be_true
    flow.thread_publication(a, max_operations: 1).state.known_absent?.should be_true
    expect_raises(ArgumentError) { analysis.thread_publication(program, max_operations: -1) }
    order = [b, second, a, first]
    (0..order.size).each do |budget|
      closure = analysis.thread_publication(program, max_operations: budget)
      order.reverse_each do |allocation|
        fact = closure.query(allocation)
        if order.index!(allocation) < budget
          fact.escape.escapes_to_thread?.should be_true
          fact.published_at.should eq(thread.published_at)
          fact.joined_at.should eq(thread.source)
          fact.unknown_reason.should be_nil
        else
          fact.escape.unknown?.should be_true
          fact.unknown_reason.try(&.budget_exhausted?).should be_true
          fact.path.should be_empty
        end
      end
      [third, c].each do |outside|
        fact = closure.query(outside)
        fact.escape.no_escape?.should eq(budget == order.size)
        fact.unknown_reason.try(&.budget_exhausted?).should be_true if budget < order.size
      end
    end
    closure = analysis.thread_publication(program, max_operations: order.size)
    closure.query(b).path.should be_empty
    closure.query(second).path.map(&.holder).should eq([b])
    closure.query(a).path.map(&.holder).should eq([b])
    closure.query(first).path.map(&.holder).should eq([b, a])
    store = program.invocations.select(&.method_ir.method.name.==("replace")).last
    edge = closure.query(a).path.first
    edge.call_source.should eq(store.source)
    edge.argument_source.should eq(store.argument_source)
    edge.source.should eq(store.method_ir.reference_tail.not_nil!.store.not_nil!.source)
    closure.query(first).path.clear
    closure.query(first).path.map(&.holder).should eq([b, a])
    edges, unresolved = flow.thread_strong_edges(b)
    unresolved.should be_false
    edges.map(&.retained).should eq([second, a])
    _, other = build_instance_program(THREAD_GRAPH_PROJECT, "thread-graph-recapture")
    foreign = analysis.thread_publication(other, max_operations: order.size).query(b)
    foreign.escape.unknown?.should be_true
    foreign.published_at.should be_nil
    foreign.joined_at.should be_nil
    foreign.path.should be_empty
  end

  it "uses alias stores before publication and ignores rewiring after join" do
    source = File.read(File.join(THREAD_GRAPH_PROJECT, "main.cr"))
    analysis = AdamasV2::ProjectNativeInstanceEscapeAnalysis
    before = source.sub("selected = b", "puts(got.replace(c, 0))\nselected = b")
    after = source.sub("puts(result)", "puts(result)\nputs(got.replace(c, 0))")
    {before => true, after => false}.each do |variant, rewired|
      program = build_foreign_graph_variant(variant)
      first, second, third, a, b, c = program.constructions
      closure = analysis.thread_publication(program, max_operations: 4)
      [b, second].each { |allocation| closure.query(allocation).escape.escapes_to_thread?.should be_true }
      [a, first].each do |allocation|
        fact = closure.query(allocation)
        (rewired ? fact.escape.no_escape? : fact.escape.escapes_to_thread?).should be_true
      end
      [c, third].each do |allocation|
        fact = closure.query(allocation)
        (rewired ? fact.escape.escapes_to_thread? : fact.escape.no_escape?).should be_true
      end
      target = rewired ? c : a
      closure.query(target).path.map(&.holder).should eq([b])
      edges, unresolved = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program).thread_strong_edges(b)
      unresolved.should be_false
      edges.map(&.retained).should eq([second, target])
    end
  end

  it "terminates a self cycle and excludes disconnected mutual cycles" do
    source = File.read(File.join(THREAD_GRAPH_PROJECT, "main.cr")).sub("selected = b", "selected = c")
    program = build_foreign_graph_variant(source)
    first, second, third, a, b, c = program.constructions
    analysis = AdamasV2::ProjectNativeInstanceEscapeAnalysis
    closure = analysis.thread_publication(program, max_operations: 2)
    closure.query(c).escape.escapes_to_thread?.should be_true
    closure.query(third).path.map(&.holder).should eq([c])
    [first, second, a, b].each { |outside| closure.query(outside).escape.no_escape?.should be_true }
    partial = analysis.thread_publication(program, max_operations: 1)
    partial.query(c).escape.escapes_to_thread?.should be_true
    partial.query(third).unknown_reason.try(&.budget_exhausted?).should be_true
  end

  it "preserves a known sibling when a guarded store leaves a missing edge" do
    method = <<-CRYSTAL
      def maybe(other : ::Node, depth : ::Int32) : ::Int32
        if depth > 0
          self.replace(other, depth &- 1)
        else
          0
        end
      end
    CRYSTAL
    source = File.read(File.join(THREAD_GRAPH_PROJECT, "main.cr"))
      .sub("class Node\n", "class Node\n#{method}\n")
      .sub("selected = b", "puts(got.maybe(c, 1))\nselected = b")
    program = build_foreign_graph_variant(source)
    first, second, third, a, b, c = program.constructions
    closure = AdamasV2::ProjectNativeInstanceEscapeAnalysis.thread_publication(program, max_operations: 6)
    closure.query(b).escape.escapes_to_thread?.should be_true
    closure.query(second).path.map(&.holder).should eq([b])
    [first, third, a, c].each do |allocation|
      fact = closure.query(allocation)
      fact.escape.unknown?.should be_true
      fact.unknown_reason.try(&.uncovered_use?).should be_true
      fact.path.should be_empty
    end
    edges, unresolved = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program).thread_strong_edges(b)
    unresolved.should be_true
    edges.map(&.retained).should eq([second])
  end

  it "does not certify absence without a joined handoff" do
    _, program = build_instance_program(INSTANCE_PROGRAM_PROJECT, "thread-graph-no-join")
    program.joined_thread.should be_nil
    closure = AdamasV2::ProjectNativeInstanceEscapeAnalysis.thread_publication(program, max_operations: 64)
    fact = closure.query(program.constructions.first)
    fact.escape.unknown?.should be_true
    fact.unknown_reason.try(&.uncovered_use?).should be_true
    fact.published_at.should be_nil
    fact.joined_at.should be_nil
  end
end

describe "strong reference escape through a foreign slot" do
  it "charges each reachable construction once and never infers absence from a partial walk" do
    _, program = build_instance_program(FOREIGN_GRAPH_PROJECT, "foreign-graph-budget")
    analysis = AdamasV2::ProjectNativeInstanceEscapeAnalysis
    first, second, _, holder, _, envelope, _ = program.constructions
    expect_raises(ArgumentError) { analysis.foreign_retention(program, max_operations: -1) }
    chain = [envelope, holder, second]
    (0..chain.size).each do |limit|
      closure = analysis.foreign_retention(program, max_operations: limit)
      # Query in reverse to catch traversal state accidentally left in the index.
      chain.reverse_each do |allocation|
        depth = chain.index!(allocation)
        fact = closure.query(allocation)
        if depth < limit
          fact.escape.escapes_to_foreign_slot?.should be_true
          fact.path.size.should eq(depth)
          fact.unknown_reason.should be_nil
        else
          fact.escape.unknown?.should be_true
          fact.unknown_reason.try(&.budget_exhausted?).should be_true
          fact.path.should be_empty
        end
      end
      absent = closure.query(first)
      if limit < chain.size
        absent.escape.unknown?.should be_true
        absent.unknown_reason.try(&.budget_exhausted?).should be_true
      else
        absent.escape.no_escape?.should be_true
        absent.unknown_reason.should be_nil
      end
    end

    fact = analysis.foreign_retention(program, max_operations: 3).query(second)
    fact.path.clear
    fact.path.map(&.call_source).should eq([envelope.call_source, program.invocations.first.source])
    fact.path.last.call_source.should_not eq(program.invocations.select(&.method_ir.method.name.==("replace")).last.source)
    _, recaptured = build_instance_program(FOREIGN_GRAPH_PROJECT, "foreign-graph-recapture")
    other = analysis.foreign_retention(recaptured, max_operations: 3)
    foreign = other.query(second)
    foreign.escape.unknown?.should be_true
    foreign.retained_at.should be_nil
    foreign.released_at.should be_nil
    other.query(recaptured.constructions[1]).escape.escapes_to_foreign_slot?.should be_true
  end

  it "follows a longer chain to a shared child without escaping its other owners" do
    source = File.read(File.join(FOREIGN_GRAPH_PROJECT, "main.cr"))
    outer = <<-CRYSTAL
      class Package
        def initialize(@inner : ::Envelope)
        end
      end
      CRYSTAL
    source = source.sub("first = Payload", "#{outer}\nfirst = Payload")
      .sub("other_holder = Holder.new(third)", "other_holder = Holder.new(second)")
      .sub("selected = envelope", "selected = other_envelope\nouter = Package.new(selected)")
      .gsub("selected.as(::Void*)", "outer.as(::Void*)")
    program = build_foreign_graph_variant(source)
    _, shared, _, left, right, left_outer, right_outer, root = program.constructions
    closure = AdamasV2::ProjectNativeInstanceEscapeAnalysis.foreign_retention(program, max_operations: 4)
    closure.query(shared).path.map(&.holder).should eq([root, right_outer, right])
    closure.query(left).escape.no_escape?.should be_true
    closure.query(left_outer).escape.no_escape?.should be_true
  end

  it "does not use a missing foreign destination to certify non-escape" do
    project = File.realpath(File.join(__DIR__, "fixtures/instance-bridge-field-flow"))
    _, program = build_instance_program(project, "foreign-graph-no-slot")
    query = AdamasV2::ProjectNativeInstanceEscapeAnalysis.foreign_retention(program, max_operations: 64)
    fact = query.query(program.constructions.first)
    fact.escape.unknown?.should be_true
    fact.retained_at.should be_nil
    fact.released_at.should be_nil
  end

  it "keeps the proven prefix but widens a reachable unknown field until a definite store" do
    source = File.read(File.join(FOREIGN_GRAPH_PROJECT, "main.cr"))
    guarded = <<-CRYSTAL
      def maybe(item : ::Payload, depth : ::Int32) : ::Int32
        if depth > 0
          self.replace(item, depth &- 1)
        else
          0
        end
      end
    CRYSTAL
    source = source.sub("class Holder\n", "class Holder\n#{guarded}\n")
    variants = {
      "puts(alias_holder.maybe(first, 1))"                                  => false,
      "puts(other_holder.maybe(first, 1))"                                  => true,
      "puts(alias_holder.maybe(first, 1))\nputs(holder.replace(second, 0))" => true,
    }
    variants.each do |calls, covered|
      program = build_foreign_graph_variant(source.sub("selected = envelope", "#{calls}\nselected = envelope"))
      first, second, _, holder, _, envelope, _ = program.constructions
      closure = AdamasV2::ProjectNativeInstanceEscapeAnalysis.foreign_retention(program, max_operations: 3)
      closure.query(envelope).escape.escapes_to_foreign_slot?.should be_true
      closure.query(holder).escape.escapes_to_foreign_slot?.should be_true
      if covered
        closure.query(second).escape.escapes_to_foreign_slot?.should be_true
        closure.query(first).escape.no_escape?.should be_true
      else
        [first, second].each do |child|
          unresolved = closure.query(child)
          unresolved.escape.unknown?.should be_true
          unresolved.unknown_reason.try(&.uncovered_use?).should be_true
          unresolved.path.should be_empty
        end
      end
    end
  end
end

describe "ordered reference field origins" do
  it "preserves getter snapshots and isolates holders across direct stores and aliases" do
    project = File.realpath(File.expand_path("fixtures/instance-bridge-field-flow", __DIR__))
    _, program = build_instance_program(project, "native-ordered-reference-fields")
    first, second, left, right = program.constructions
    calls = program.invocations
    calls.map(&.method_ir.method.name).should eq([
      "local", "item", "replace", "item", "item", "bump", "bump", "bump", "replace", "item", "bump", "bump",
    ])
    saved, current, untouched, again = [calls[1], calls[3], calls[4], calls[9]]
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    expected = [first, second, first, first]
    [saved, current, untouched, again].zip(expected).each do |call, allocation|
      origin = flow.origin_of_result(call, max_transfers: 64)
      origin.unknown_reason.should be_nil
      origin.allocation.not_nil!.same?(allocation).should be_true
    end
    # A restored field must carry the restoring store and the earlier getter
    # provenance, even though its value equals the constructor's operand.
    restored = flow.origin_of_result(again, max_transfers: 64)
    restore = calls[8]
    store = restore.method_ir.reference_tail.not_nil!.store.not_nil!
    restored.transfers.any? { |edge| edge.call_source == restore.source && edge.field_store.try(&.source) == store.source }.should be_true
    restored.transfers.any? { |edge| edge.call_source == saved.source }.should be_true
    restored.transfers.first.field_retention.should be_nil
    # The earlier getter remains the original payload after the holder changes.
    [calls[5], calls[6], calls[7], calls[10], calls[11]].zip([first, second, first, first, second]).each do |call, allocation|
      flow.origin_of_receiver(call, max_transfers: 64).allocation.not_nil!.same?(allocation).should be_true
    end
    flow.origin_of_receiver(calls[2], max_transfers: 0).allocation.not_nil!.same?(left).should be_true
    flow.origin_of_receiver(calls[8], max_transfers: 0).allocation.not_nil!.same?(left).should be_true
    flow.origin_of_receiver(calls[4], max_transfers: 0).allocation.not_nil!.same?(right).should be_true

    # Constructor retention remains a historical fact after mutation.
    flow.field_retention(left, max_operations: 1).witness.not_nil!.retained.same?(first).should be_true
    flow.field_retention(right, max_operations: 1).witness.not_nil!.retained.same?(first).should be_true
  end

  it "rejects forged invocations and charges the same provenance budget on warm queries" do
    project = File.realpath(File.expand_path("fixtures/instance-bridge-field-flow", __DIR__))
    _, program = build_instance_program(project, "native-reference-field-budget")
    call = program.invocations[3]
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    complete = flow.origin_of_result(call, max_transfers: 64)
    complete.unknown_reason.should be_nil
    complete.transfers.size.should be > 0
    budget = complete.transfers.size
    short = flow.origin_of_result(call, max_transfers: budget - 1)
    short.unknown_reason.should eq(AdamasV2::ProjectNativeInstanceReferenceUnknown::BudgetExhausted)
    cold = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    cold.origin_of_result(call, max_transfers: budget - 1).should eq(short)
    cold.origin_of_result(call, max_transfers: budget).should eq(complete)
    forged = AdamasV2::ProjectNativeInstanceInvocation.copy_for_spec(call)
    flow.origin_of_result(forged, max_transfers: 64).unknown_reason.should eq(AdamasV2::ProjectNativeInstanceReferenceUnknown::UnresolvedReference)
    flow.origin_of_receiver(forged, max_transfers: 64).unknown_reason.should eq(AdamasV2::ProjectNativeInstanceReferenceUnknown::UnresolvedReference)
    expect_raises(ArgumentError) { flow.origin_of_result(call, max_transfers: -1) }
  end
end

class AdamasV2::ProjectNativeInstancePutsInstruction
  def with_kind_for_spec(program : AdamasV2::ProjectNativeInstanceProgram, kind : AdamasV2::ProjectNativeInstanceTypeKind) : self
    binding = AdamasV2::ProjectNativeRootPutsCallSiteResolver.resolve(program.inventory, program.core_bindings, @source, @argument_source, kind)
    self.class.issue(@argument_value_id, @argument_source, binding || raise(ArgumentError.new("unsupported kind")), @source)
  end
end

class AdamasV2::ProjectNativeInstanceProgram
  def with_instructions_for_spec(instructions : Array(ProjectNativeInstanceProgramInstruction))
    self.class.issue(@inventory, @core_bindings, instructions, @require_order, @method_irs.select(&.reference_tail))
  end

  # Reissue an argument with a chosen value and source position.
  def with_factory_operand_for_spec(call : ProjectNativeInstanceInvocation, *, value_index : Int32, source_index : Int32, target_index : Int32? = nil, replacement : ProjectNativeInstanceOperand? = nil)
    target = target_index || call.argument_count - 1
    trailing = (1...call.argument_count).map do |index|
      if index == target
        ProjectNativeInstanceArgument.new(replacement || call.argument_at(value_index), call.argument_source_at(source_index))
      else
        ProjectNativeInstanceArgument.new(call.argument_at(index), call.argument_source_at(index))
      end
    end
    first_value = target == 0 ? (replacement || call.argument_at(value_index)) : call.argument
    first_source = target == 0 ? call.argument_source_at(source_index) : call.argument_source
    forged = ProjectNativeInstanceInvocation.issue(call.result_id, call.receiver, call.method_ir,
      first_value, first_source, call.source, call.counter, trailing)
    instructions = @instructions.map { |instruction| instruction.same?(call) ? forged : instruction }
    self.class.issue(@inventory, @core_bindings, instructions, @require_order, @method_irs.select(&.reference_tail))
  end

  def with_construction_for_spec(
    object_id : Int32,
    values : Array(Int32 | ProjectNativeInstanceRootRef),
    sources : Array(ProjectHirNodeHandle),
  ) : ProjectNativeInstanceProgram
    instructions = @instructions.map do |instruction|
      if instruction.is_a?(ProjectNativeInstanceConstructInstruction) && instruction.logical_object_id == object_id
        ProjectNativeInstanceConstructInstruction.issue(
          instruction.logical_object_id, instruction.local_name, instruction.klass,
          instruction.initializer, values, sources, instruction.call_source, instruction.source,
        )
      else
        instruction
      end
    end
    self.class.issue(@inventory, @core_bindings, instructions, @require_order, @method_irs.select(&.reference_tail))
  end
end

private def computed_factory_program
  source = File.read(File.join(__DIR__, "fixtures", "instance-bridge-factory-computed-arguments", "main.cr"))
    .sub("  def read", "  def fresh(number : ::Int32) : ::Payload\n    made = ::Payload.new(number)\n    made\n  end\n\n  def read")
    .sub("left = made.left(0)", "later = Payload.new(4)\nsolo = original.fresh(state.mark(3))\nleft = made.left(0)")
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("computed-factory") do |scratch|
    File.write(File.join(scratch, "main.cr"), source)
    build_instance_program(scratch, "computed-factory").last
  end
end

describe "computed scalar fresh factory arguments" do
  it "keeps scalar SSA values distinct from references and binds each to its source" do
    program = computed_factory_program
    calls = program.invocations
    marks = calls.select { |call| call.method_ir.method.name == "mark" }
    marks.size.should eq(4)
    fresh = program.returned_allocations.find { |allocation| allocation.invocation.method_ir.method.name == "fresh" && allocation.invocation.argument_count == 5 }.not_nil!.invocation
    solo = program.returned_allocations.find { |allocation| allocation.invocation.argument_count == 1 }.not_nil!.invocation
    adds = program.additions
    adds.size.should eq(3)
    fresh.argument_at(1).should be_a(AdamasV2::ProjectNativeInstanceResultRef)
    fresh.argument_at(3).should be_a(AdamasV2::ProjectNativeInstanceResultRef)
    [0, 2, 4].each_with_index do |index, i|
      scalar = fresh.argument_at(index).as(AdamasV2::ProjectNativeInstanceScalarRef)
      scalar.value_id.should eq(adds[i].result_id)
      adds[i].left_value_id.should eq(marks[i].result_id)
      source = program.inventory.bridge.hir_snapshot.resolve(fresh.argument_source_at(index))
      source.span.start_byte.should be <= program.inventory.bridge.hir_snapshot.resolve(adds[i].source).span.start_byte
      source.span.end_byte.should be >= program.inventory.bridge.hir_snapshot.resolve(adds[i].source).span.end_byte
    end
    fresh.argument_source_at(0).source_ref.should eq(adds[0].source.source_ref)
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    allocation = program.returned_allocations.find { |item| item.invocation.same?(fresh) }.not_nil!
    retained = flow.field_retentions(allocation, max_operations: 1).map(&.witness.not_nil!)
    retained.map(&.argument_source).should eq([fresh.argument_source_at(3), fresh.argument_source_at(1)])
    taint = AdamasV2::ProjectNativeInstanceTaintAnalysis.query(fresh.method_ir, max_operations: 64)
    taint.coverage_gap.should be_nil
    taint.field_accesses.count(&.kind.initialize_field?).should eq(5)
    solo.argument_at(0).as(AdamasV2::ProjectNativeInstanceScalarRef).value_id.should eq(marks[3].result_id)
    instructions = program.instructions
    [marks[0], adds[0], marks[1], adds[1], marks[2], adds[2], fresh, marks[3], solo].each_cons_pair do |a, b|
      instructions.index!(a).should be < instructions.index!(b)
    end
    # Ordinary receiver calls retain their literal argument form.
    marks.each { |mark| mark.argument_at(0).should be_a(Int32) }
  end

  it "rejects substituted scalar results, sources and reordered effects" do
    program = computed_factory_program
    fresh = program.returned_allocations.find { |allocation| allocation.invocation.argument_count == 5 }.not_nil!.invocation
    program.with_factory_operand_for_spec(fresh, value_index: 2, source_index: 2, target_index: 2)
    expect_raises(ArgumentError) do
      program.with_factory_operand_for_spec(fresh, value_index: 4, source_index: 2, target_index: 2)
    end
    expect_raises(ArgumentError) do
      program.with_factory_operand_for_spec(fresh, value_index: 2, source_index: 4, target_index: 2)
    end
    expect_raises(ArgumentError) do
      program.with_factory_operand_for_spec(fresh, value_index: 2, source_index: 2, target_index: 2,
        replacement: AdamasV2::ProjectNativeInstanceScalarRef.new(999_999))
    end
    instructions = program.instructions
    marks = program.invocations.select { |call| call.method_ir.method.name == "mark" }
    # Keep result IDs dense and all consumers unchanged while exchanging the
    # two effectful calls. Source provenance must still reject the program.
    instructions[instructions.index!(marks[0])] = AdamasV2::ProjectNativeInstanceInvocation.reidentify_for_spec(marks[1], marks[0].result_id)
    instructions[instructions.index!(marks[1])] = AdamasV2::ProjectNativeInstanceInvocation.reidentify_for_spec(marks[0], marks[1].result_id)
    expect_raises(ArgumentError) { program.with_instructions_for_spec(instructions) }

    # A later independent allocation still has a dense object ID if moved
    # before the first argument. Only the source order distinguishes it.
    instructions = program.instructions
    program.with_instructions_for_spec(instructions)
    later = program.constructions.last
    instructions.delete_at(instructions.index!(later))
    instructions.insert(instructions.index!(marks[0]), later)
    expect_raises(ArgumentError, /evaluated in source order/) { program.with_instructions_for_spec(instructions) }
  end
end

private FOREIGN_CYCLE_PROJECT = File.realpath(File.join(__DIR__, "fixtures/instance-bridge-foreign-cycle"))

describe "cyclic foreign escape" do
  it "retains a self cycle once and excludes a disconnected mutual cycle" do
    source = File.read(File.join(FOREIGN_CYCLE_PROJECT, "main.cr")).gsub("a.as(::Void*)", "c.as(::Void*)")
    program = build_foreign_graph_variant(source)
    first, second, payload, borrowed, a, b, c = program.constructions
    analysis = AdamasV2::ProjectNativeInstanceEscapeAnalysis
    complete = analysis.foreign_retention(program, max_operations: 2)
    [a, b, first, second, borrowed].each { |outside| complete.query(outside).escape.no_escape?.should be_true }
    complete.query(c).escape.escapes_to_foreign_slot?.should be_true
    complete.query(c).path.should be_empty
    complete.query(payload).path.map(&.holder).should eq([c])
    partial = analysis.foreign_retention(program, max_operations: 1)
    partial.query(c).escape.escapes_to_foreign_slot?.should be_true
    [payload, a].each do |allocation|
      partial.query(allocation).unknown_reason.try(&.budget_exhausted?).should be_true
    end

    # No caller argument supplied this edge. Preserve the RHS, even for a
    # constructor that also takes an ordinary reference argument.
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    edge = flow.field_retentions(c, max_operations: 1).last.witness.not_nil!
    edge.retained.same?(c).should be_true
    edge.write.value_id.should eq(0)
    tree = program.inventory.bridge.hir_snapshot
    assignment = tree.resolve(edge.write.source)
    assignment.kind.assign?.should be_true
    assignment.children.last.should eq(edge.argument_source.source_ref.node_ref)
    tree.resolve(edge.argument_source).name.should eq("self")
  end

  it "keeps the first path into a non-root cycle and freezes the graph at publication" do
    source = File.read(File.join(FOREIGN_CYCLE_PROJECT, "main.cr"))
      .sub("puts(a.replace(b, 0))", "selected = c\nputs(selected.replace(a, 0))\nputs(a.replace(b, 0))")
      .gsub("a.as(::Void*)", "c.as(::Void*)")
    program = build_foreign_graph_variant(source + "\nputs(selected.replace(c, 0))\n")
    first, second, payload, borrowed, a, b, c = program.constructions
    order = [c, payload, a, first, b, second]
    (0..order.size).each do |budget|
      index = AdamasV2::ProjectNativeInstanceEscapeAnalysis.foreign_retention(program, max_operations: budget)
      index.query(borrowed).escape.no_escape?.should eq(budget == order.size)
      order.reverse_each do |allocation|
        fact = index.query(allocation)
        if order.index!(allocation) < budget
          fact.escape.escapes_to_foreign_slot?.should be_true
          fact.path.map(&.holder).uniq.size.should eq(fact.path.size)
        else
          fact.unknown_reason.try(&.budget_exhausted?).should be_true
          fact.path.should be_empty
        end
      end
    end
    complete = AdamasV2::ProjectNativeInstanceEscapeAnalysis.foreign_retention(program, max_operations: order.size)
    complete.query(second).path.map(&.holder).should eq([c, a, b])
    complete.query(a).path.map(&.holder).should eq([c])
    edges, unresolved = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program).foreign_strong_edges(b)
    unresolved.should be_false
    targets = edges.map(&.retained)
    targets.should eq([second, a]), "expected b to retain [second, a], got #{targets.map(&.logical_object_id)}"
  end

  it "initializes a self edge without consuming a constructor argument" do
    project = File.realpath(File.join(__DIR__, "fixtures/instance-bridge-foreign-self"))
    _, program = build_instance_program(project, "foreign-self")
    source = File.read(File.join(project, "main.cr"))
    explicit = build_foreign_graph_variant(source.gsub("Node.new", "Node.new()"))
    explicit.constructions.map(&.initial_values.size).should eq([0, 0, 0])
    expect_raises(Exception, /InvalidConstructorArity/) do
      build_foreign_graph_variant(source.sub("Node.new", "Node.new(1)"))
    end
    borrowed, a, b = program.constructions
    a.initial_values.should be_empty
    a.initializer.field_writes.map(&.value_id).should eq([0])
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    [a, b].each do |holder|
      targets = flow.foreign_strong_edges(holder).first.map(&.retained)
      targets.should eq([b]), "expected #{holder.local_name} to retain [b], got #{targets.map(&.logical_object_id)}"
    end
    complete = AdamasV2::ProjectNativeInstanceEscapeAnalysis.foreign_retention(program, max_operations: 2)
    complete.query(borrowed).escape.no_escape?.should be_true
    complete.query(b).path.map(&.holder).should eq([a])
  end

  it "rejects forged receiver writes, extra constructor operands and broader initializer bodies" do
    source = File.read(File.join(FOREIGN_CYCLE_PROJECT, "main.cr"))
    program = build_foreign_graph_variant(source)
    a = program.constructions[4]
    initializer = a.initializer
    item, link = initializer.field_writes
    [
      AdamasV2::ProjectNativeInstanceFieldWrite.issue_for_spec(0, 1, link.field, link.source),
      AdamasV2::ProjectNativeInstanceFieldWrite.issue_for_spec(1, 0, link.field, link.source),
      AdamasV2::ProjectNativeInstanceFieldWrite.issue_for_spec(0, 0, item.field, link.source),
      AdamasV2::ProjectNativeInstanceFieldWrite.issue_for_spec(0, 0, link.field, item.source),
    ].each do |forged|
      expect_raises(ArgumentError, /initializer self write/) do
        AdamasV2::ProjectNativeInstanceInitializerIR.issue_for_spec(initializer, [item, forged])
      end
    end
    expect_raises(ArgumentError, /constructor operands/) do
      program.with_construction_for_spec(a.logical_object_id, a.initial_values * 2, a.argument_sources * 2)
    end
    expect_raises(Exception, /EmptyInitializerRequired/) do
      build_foreign_graph_variant(source.sub("@link = self", "@link = @item"))
    end
    expect_raises(Exception, /DuplicateInstanceField/) do
      build_foreign_graph_variant(source.sub("@link = self", "@item = self"))
    end
    expect_raises(Exception, /EmptyInitializerRequired/) do
      build_foreign_graph_variant(source.sub("@link = self", "@link = self\n    @next_link = self"))
    end
    expect_raises(Exception, /NonInt32Literal/) do
      build_foreign_graph_variant(source.sub("@item : ::Payload", "@item : ::Int32").sub(") : ::Payload", ") : ::Int32"))
    end
  end
end

private FOREIGN_BRANCH_PROJECT = File.realpath(File.join(__DIR__, "fixtures/instance-bridge-foreign-branch"))

describe "branching foreign escape" do
  it "binds each argument to its own field even when both have the same nominal type" do
    _, program = build_instance_program(FOREIGN_BRANCH_PROJECT, "branch-construction")
    _, _, _, left, right, _, pair, _ = program.constructions
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    writes = pair.initializer.field_writes
    facts = flow.field_retentions(pair, max_operations: 1)
    facts.size.should eq(2)
    facts.each_with_index do |fact, index|
      fact.state.known_present?.should be_true
      witness = fact.witness.not_nil!
      witness.holder.same?(pair).should be_true
      witness.retained.same?([left, right][index]).should be_true
      witness.write.should eq(writes[index])
      witness.argument_source.should eq(pair.argument_sources[index])
    end
    flow.field_retention(pair, max_operations: 1).state.unknown?.should be_true
    flow.field_retentions(pair, max_operations: 0).first.unknown_reason.try(&.budget_exhausted?).should be_true
    expect_raises(ArgumentError) do
      program.with_construction_for_spec(pair.logical_object_id, pair.initial_values.reverse, pair.argument_sources)
    end
    expect_raises(ArgumentError) do
      program.with_construction_for_spec(pair.logical_object_id, pair.initial_values, pair.argument_sources.reverse)
    end
  end

  it "charges a diamond once and breaks equal-length path ties by field order" do
    source = File.read(File.join(FOREIGN_BRANCH_PROJECT, "main.cr"))
      .sub("right = Holder.new(second)", "right = Holder.new(first)")
    analysis = AdamasV2::ProjectNativeInstanceEscapeAnalysis
    {"left, right" => 4, "right, left" => 4, "right, right" => 3}.each do |args, budget|
      program = build_foreign_graph_variant(source.sub("Pair.new(left, right)", "Pair.new(#{args})"))
      shared, unrelated, _, left, right, _, pair, _ = program.constructions
      chosen = args.starts_with?("left") ? left : right
      complete = analysis.foreign_retention(program, max_operations: budget)
      complete.query(unrelated).escape.no_escape?.should be_true
      complete.query(unrelated).retained_at.should be_nil
      path = complete.query(shared).path
      path.map(&.holder).should eq([pair, chosen])
      path.first.source.should eq(pair.initializer.field_writes.first.source)
      path.first.argument_source.should eq(pair.argument_sources.first)
      complete.query(right).escape.escapes_to_foreign_slot?.should be_true
      complete.query(left).escape.no_escape?.should eq(budget == 3)
      partial = analysis.foreign_retention(program, max_operations: budget - 1)
      partial.query(chosen).escape.escapes_to_foreign_slot?.should be_true
      [shared, unrelated].each do |allocation|
        fact = partial.query(allocation)
        fact.escape.unknown?.should be_true
        fact.unknown_reason.try(&.budget_exhausted?).should be_true
        fact.retained_at.should be_nil
        fact.path.should be_empty
      end
    end
  end

  it "prefers a direct third field to an earlier longer route and checks each nominal type" do
    source = File.read(File.join(FOREIGN_BRANCH_PROJECT, "main.cr"))
      .sub("@right : ::Holder)", "@right : ::Holder, @direct : ::Payload)")
      .sub("Pair.new(left, right)", "Pair.new(left, right, first)")
    program = build_foreign_graph_variant(source)
    first, second, _, _, right, _, pair, _ = program.constructions
    closure = AdamasV2::ProjectNativeInstanceEscapeAnalysis.foreign_retention(program, max_operations: 5)
    path = closure.query(first).path
    path.map(&.holder).should eq([pair])
    path.first.argument_source.should eq(pair.argument_sources[2])
    path.first.source.should eq(pair.initializer.field_writes[2].source)
    closure.query(second).path.map(&.holder).should eq([pair, right])
    expect_raises(Exception, /InvalidConstructorReferenceArgument/) do
      build_foreign_graph_variant(source.sub("right, first)", "right, left)"))
    end
    mixed = build_foreign_graph_variant(source.sub("@direct : ::Payload", "@direct : ::Int32").sub("right, first)", "right, 1)"))
    payload, _, _, left_holder, _, _, mixed_pair, _ = mixed.constructions
    # A scalar in the third slot cannot provide a shortcut to the payload.
    mixed_closure = AdamasV2::ProjectNativeInstanceEscapeAnalysis.foreign_retention(mixed, max_operations: 5)
    mixed_closure.query(payload).path.map(&.holder).should eq([mixed_pair, left_holder])
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(mixed)
    flow.field_retentions(mixed_pair, max_operations: 1).map(&.witness.not_nil!.write.field.index).should eq([0, 1])
  end

  it "updates only the written field and preserves a proven sibling across a guarded store" do
    methods = <<-CRYSTAL
      def replace_left(next_holder : ::Holder, unused : ::Int32) : ::Int32
        @left = next_holder
        23
      end

      def maybe(next_holder : ::Holder, depth : ::Int32) : ::Int32
        if depth > 0
          self.replace_left(next_holder, depth &- 1)
        else
          0
        end
      end
    CRYSTAL
    source = File.read(File.join(FOREIGN_BRANCH_PROJECT, "main.cr"))
      .sub("class Pair\n", "class Pair\n#{methods}\n")
    {"maybe" => false, "replace_left" => true}.each do |method, definite|
      call = "pair_alias = pair\nputs(pair_alias.#{method}(unused_holder, 1))"
      program = build_foreign_graph_variant(source.sub("replacement = Payload", "#{call}\nreplacement = Payload"))
      first, second, borrowed, left, right, other, pair, _ = program.constructions
      analysis = AdamasV2::ProjectNativeInstanceEscapeAnalysis
      closure = analysis.foreign_retention(program, max_operations: 5)
      right_path = closure.query(second).path
      right_path.map(&.holder).should eq([pair, right])
      right_path.first.source.should eq(pair.initializer.field_writes[1].source)
      right_path.first.argument_source.should eq(pair.argument_sources[1])
      if definite
        closure.query(first).escape.no_escape?.should be_true
        closure.query(left).escape.no_escape?.should be_true
        path = closure.query(borrowed).path
        path.map(&.holder).should eq([pair, other])
        store = program.invocations.first
        path.first.call_source.should eq(store.source)
        path.first.source.should eq(store.method_ir.reference_tail.not_nil!.store.not_nil!.source)
        path.first.argument_source.should eq(store.argument_source)
      else
        [first, left, other, borrowed].each do |allocation|
          unknown = closure.query(allocation)
          unknown.escape.unknown?.should be_true
          unknown.unknown_reason.try(&.uncovered_use?).should be_true
          unknown.path.should be_empty
        end
        # Losing the left field is the first gap, even if the right branch later runs out of budget.
        partial = analysis.foreign_retention(program, max_operations: 1)
        partial.query(right).unknown_reason.try(&.uncovered_use?).should be_true
      end
    end
  end
end

describe "native instance multi-field construction" do
  it "preserves ordered source operands and rejects forged values, arity and equal-literal source swaps" do
    root = File.realpath(File.expand_path("fixtures/instance-bridge-multi-construction", __DIR__))
    _, program = build_instance_program(root, "multi-construction")
    first, second = program.constructions
    first.initial_values.should eq([7, 7])
    second.initial_values.should eq([7, 29])
    expect_raises(ArgumentError) { first.initial_value }
    expect_raises(ArgumentError) { second.argument_source }
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    flow.field_retention(first, max_operations: 1).state.known_absent?.should be_true
    first.initializer.field_writes.map(&.field.name).should eq(["left", "right"])
    values = first.initial_values
    sources = first.argument_sources
    values[0] = 99
    sources.reverse!
    first.initial_values.should eq([7, 7])
    first.argument_sources.should_not eq(sources)

    expect_raises(ArgumentError) do
      program.with_construction_for_spec(first.logical_object_id, first.initial_values, first.argument_sources.reverse)
    end
    expect_raises(ArgumentError) do
      program.with_construction_for_spec(first.logical_object_id, [7] of Int32 | AdamasV2::ProjectNativeInstanceRootRef, first.argument_sources)
    end
    expect_raises(ArgumentError) do
      program.with_construction_for_spec(first.logical_object_id, first.initial_values, first.argument_sources[0, 1])
    end
    expect_raises(ArgumentError) do
      program.with_construction_for_spec(second.logical_object_id, [7, 28] of Int32 | AdamasV2::ProjectNativeInstanceRootRef, second.argument_sources)
    end
    expect_raises(ArgumentError) do
      program.with_construction_for_spec(second.logical_object_id, second.initial_values.reverse, second.argument_sources)
    end
  end
end

describe "whole-source native instance program IR" do
  it "lowers the original two-object Cell source into source-owned receiver and checked-add operations" do
    origins, program = build_instance_program(INSTANCE_PROGRAM_PROJECT, "native-instance-program")
    origins.origin_count.should eq(2)
    origins.require_edge_count.should eq(1)
    program.root_slot_count.should eq(2)
    program.field_carriers_for(program.instance_classes.first).should eq([AdamasV2::ProjectNativeInstanceTypeKind::Int32])
    program.constructions.map(&.logical_object_id).should eq([0, 1])
    program.constructions.map(&.local_name).should eq(["first", "second"])
    program.constructions.map(&.initial_value).should eq([7, 19])
    program.invocations.map(&.result_id).should eq([0, 1])
    program.invocations.map(&.receiver.as(AdamasV2::ProjectNativeInstanceRootRef).slot).should eq([0, 1])
    program.invocations.map(&.argument).should eq([3, 5])
    program.invocations.map(&.method_ir.method.name).should eq(["add", "add"])
    program.additions.map(&.binding.operation).should eq([AdamasV2::ProjectNativeCoreBindingOperation::Int32CheckedAdd])
    program.outputs.size.should eq(1)
    program.outputs.first.binding.effect.should eq(AdamasV2::ProjectNativeCoreEffect::WritesStdout)
    program.outputs.first.binding.selected_signature.should eq("pinned free ::puts(*objects) : ::Nil with one source-proven ::Int32 argument")
    program.require_order.last.should eq(origins.root_origin.unit_key)
  end

  it "binds each output to the type of its value" do
    source = <<-CRYSTAL
      class Cell
        def initialize(@on : ::Bool, @n : ::Int32)
        end

        def on? : ::Bool
          @on
        end

        def value : ::Int32
          @n
        end
      end

      cell = Cell.new(true, 5)
      puts(cell.on?)
      puts(cell.value)
      CRYSTAL
    AdamasV2::SpecSupport::NativeInstanceBuildMatrix.with_project(source) do |_, project|
      _, program = build_instance_program(project, "native-instance-output-kind")
      kinds = {AdamasV2::ProjectNativeInstanceTypeKind::Bool, AdamasV2::ProjectNativeInstanceTypeKind::Int32}
      program.outputs.map(&.binding.argument_kind).should eq(kinds.to_a)
      kinds.each do |kind|
        instructions = program.instructions.map do |item|
          item.is_a?(AdamasV2::ProjectNativeInstancePutsInstruction) ? item.with_kind_for_spec(program, kind) : item
        end
        expect_raises(ArgumentError, "computed value of its own type") { program.with_instructions_for_spec(instructions) }
      end
      expect_raises(ArgumentError, "unsupported kind") do
        program.outputs.first.with_kind_for_spec(program, AdamasV2::ProjectNativeInstanceTypeKind::Reference)
      end
    end
  end

  it "uses inventory identity and source order for renamed owners, three objects, aliases, reordered calls, and repeated puts" do
    project = File.realpath(File.expand_path("fixtures/instance-bridge-generic", __DIR__))
    origins, program = build_instance_program(project, "native-instance-generic")
    origins.origin_count.should eq(3)
    origins.require_edge_count.should eq(2)
    program.root_slot_count.should eq(3)
    program.constructions.map(&.logical_object_id).should eq([0, 1, 2])
    program.constructions.map(&.local_name).should eq(["first_item", "second_item", "third_item"])
    program.constructions.map(&.initial_value).should eq([7, 19, 29])
    program.constructions.map(&.initializer.klass.type_key.qualified_name).should eq(["Left::Cell", "Right::Cell", "Right::Cell"])
    program.aliases.map(&.local_name).should eq(["alias_item"])
    program.aliases.map(&.reference.as(AdamasV2::ProjectNativeInstanceRootRef).slot).should eq([0])
    program.instance_classes.map(&.type_key.qualified_name).should eq(["Left::Cell", "Right::Cell"])
    program.instance_classes.map(&.fields.first.name).should eq(["value", "value"])
    program.instance_classes.map(&.methods.last.name).should eq(["shift", "shift"])
    program.instance_classes.first.type_key.same_type?(program.instance_classes.last.type_key).should be_false
    program.invocations.map(&.receiver.as(AdamasV2::ProjectNativeInstanceRootRef).slot).should eq([2, 0, 0, 1])
    program.invocations.map(&.argument).should eq([11, 4, 2, 5])
    program.invocations.map(&.method_ir.method.name).should eq(["shift", "shift", "shift", "shift"])
    program.additions.size.should eq(2)
    program.outputs.size.should eq(2)
    program.outputs.all? { |output| output.binding.effect.writes_stdout? }.should be_true
    program.require_order.last.should eq(origins.root_origin.unit_key)
  end
end

describe "whole-source native instance emission" do
  it "separates allocation and field initialization in method IR" do
    project = File.realpath(File.expand_path("fixtures/instance-bridge-stack-trial", __DIR__))
    _, program = build_instance_program(project, "native-instance-field-effects")
    local = program.invocations.find! { |call| call.method_ir.method.name == "local" }.method_ir
    fresh = program.invocations.find! { |call| call.method_ir.method.name == "fresh" }.method_ir
    local.operations.map(&.kind.to_s).should eq(["Allocate", "InitializeField", "CallInt32", "ReturnValue"])
    fresh.operations.map(&.kind.to_s).should eq(["Allocate", "InitializeField", "ReturnValue"])
    local.operations.map(&.result_id).should eq([2, nil, 3, nil])
    local.operations.last.left_id.should eq(3)
    fresh.operations.map(&.result_id).should eq([2, nil, nil])
    fresh.operations.last.left_id.should eq(2)
  end

  it "rejects forged allocation, initialization, and return contracts" do
    project = File.realpath(File.expand_path("fixtures/instance-bridge-interleaved-locals", __DIR__))
    _, program = build_instance_program(project, "native-instance-forged-effects")
    alpha = program.invocations.find! { |call| call.method_ir.method.owner.qualified_name == "Alpha" && call.method_ir.method.name == "local" }.method_ir
    beta = program.invocations.find! { |call| call.method_ir.method.owner.qualified_name == "Beta" && call.method_ir.method.name == "local" }.method_ir
    allocation, initialization, call, returned = alpha.operations
    initializer = initialization.initializer.not_nil!
    write = initializer.field_writes.first
    other = beta.field_initialization.not_nil!
    other_initializer = other.initializer.not_nil!
    other_write = other_initializer.field_writes.first
    allocation.result_id.should eq(2)
    initialization.receiver_id.should eq(2)
    initialization.left_id.should eq(1)
    call.result_id.should eq(3)
    call.receiver_id.should eq(2)
    returned.left_id.should eq(3)

    # Every operation is required in its original position.
    operations = alpha.operations
    [operations[1..], operations[0, 1] + operations[2..],
     [initialization, allocation, call, returned], [allocation, call, initialization, returned],
     [allocation, allocation, call, returned], [allocation, initialization, call],
     [allocation, initialization, call, returned, returned]].each do |forged|
      expect_raises(ArgumentError) { AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(alpha, forged) }
    end

    op = AdamasV2::ProjectNativeInstanceIROperation
    # An allocation cannot absorb any initializer operands or effects.
    [
      op.forge_for_spec(SpecInstanceOpKind::Allocate, 9, nil, nil, nil, nil, nil, allocation.source),
      op.forge_for_spec(SpecInstanceOpKind::Allocate, 2, 0, nil, nil, nil, nil, allocation.source),
      op.forge_for_spec(SpecInstanceOpKind::Allocate, 2, nil, 1, nil, nil, nil, allocation.source),
      op.forge_for_spec(SpecInstanceOpKind::Allocate, 2, nil, nil, 1, nil, nil, allocation.source),
      op.forge_for_spec(SpecInstanceOpKind::Allocate, 2, nil, nil, nil, write.field, nil, allocation.source),
      op.forge_for_spec(SpecInstanceOpKind::Allocate, 2, nil, nil, nil, nil, nil, allocation.source, initializer),
      op.forge_for_spec(SpecInstanceOpKind::Allocate, 2, nil, nil, nil, nil, nil, write.source),
    ].each do |forged|
      error = expect_raises(ArgumentError) do
        AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(alpha, [forged, initialization, call, returned])
      end
      error.message.should eq("allocation must use its exact source constructor call")
    end

    # Same-named fields from another owner and unrelated source handles cannot
    # authorize a write, even when the receiver and operand IDs look valid.
    [
      op.forge_for_spec(SpecInstanceOpKind::InitializeField, nil, 0, 1, nil, write.field, nil, write.source, initializer),
      op.forge_for_spec(SpecInstanceOpKind::InitializeField, nil, 2, 0, nil, write.field, nil, write.source, initializer),
      op.forge_for_spec(SpecInstanceOpKind::InitializeField, 3, 2, 1, nil, write.field, nil, write.source, initializer),
      op.forge_for_spec(SpecInstanceOpKind::InitializeField, nil, 2, 1, nil, other_write.field, nil, write.source, initializer),
      op.forge_for_spec(SpecInstanceOpKind::InitializeField, nil, 2, 1, nil, write.field, nil, other_write.source, initializer),
      op.forge_for_spec(SpecInstanceOpKind::InitializeField, nil, 2, 1, nil, other_write.field, nil, other_write.source, other_initializer),
    ].each do |forged|
      error = expect_raises(ArgumentError) do
        AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(alpha, [allocation, forged, call, returned])
      end
      error.message.should eq("field initialization must write the exact sealed initializer field to the allocated receiver using the source argument")
    end

    [
      AdamasV2::ProjectNativeInstanceFieldWrite.issue_for_spec(2, 1, write.field, write.source),
      AdamasV2::ProjectNativeInstanceFieldWrite.issue_for_spec(0, 0, write.field, write.source),
      AdamasV2::ProjectNativeInstanceFieldWrite.issue_for_spec(0, 1, other_write.field, write.source),
      AdamasV2::ProjectNativeInstanceFieldWrite.issue_for_spec(0, 1, write.field, other_write.source),
    ].each do |forged|
      error = expect_raises(ArgumentError) do
        AdamasV2::ProjectNativeInstanceInitializerIR.issue_for_spec(initializer, [forged])
      end
      error.message.should eq("initializer write does not bind the exact field, receiver, parameter, and source")
    end

    wrong_return = op.forge_for_spec(SpecInstanceOpKind::ReturnValue, nil, nil, 2, nil, nil, nil, returned.source)
    expect_raises(ArgumentError) do
      AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(alpha, [allocation, initialization, call, wrong_return])
    end
    scalar_call = call.scalar_call.not_nil!
    [
      op.forge_for_spec(SpecInstanceOpKind::CallInt32, 3, 0, nil, nil, nil, nil, call.source, call: scalar_call),
      op.forge_for_spec(SpecInstanceOpKind::CallInt32, 2, 2, nil, nil, nil, nil, call.source, call: scalar_call),
      op.forge_for_spec(SpecInstanceOpKind::CallInt32, 3, 2, nil, nil, nil, nil, call.source,
        call: AdamasV2::ProjectNativeInstanceIRCall.new(scalar_call.target, scalar_call.argument.as(Int32) + 1)),
    ].each do |forged|
      expect_raises(ArgumentError) do
        AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(alpha, [allocation, initialization, forged, returned])
      end
    end
  end

  it "projects same-named allocating methods by owner and preserves interleaved roots" do
    project = File.realpath(File.expand_path("fixtures/instance-bridge-interleaved-locals", __DIR__))
    _, program = build_instance_program(project, "native-instance-interleaved-locals")
    facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
    plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
    plan.root_slot_count.should eq(7)
    program.invocations.map { |call| {call.method_ir.method.owner.qualified_name, call.method_ir.method.name, plan.invocation_root_slot(call.result_id)} }.should eq([
      {"Alpha", "local", 2}, {"Alpha", "fresh", 3}, {"Beta", "local", 4},
      {"Alpha", "local", 5}, {"Beta", "local", 6}, {"Alpha", "bump", nil},
    ])

    assessments = AdamasV2::ProjectNativeInstancePlacementAnalysis.query(plan, max_escape_operations: 7, max_field_operations: 7)
    projections = assessments.compact_map(&.root_projection)
    projections.size.should eq(2)
    alpha, beta = projections
    alpha.method_ir.method.owner.qualified_name.should eq("Alpha")
    beta.method_ir.method.owner.qualified_name.should eq("Beta")
    alpha.method_ir.method.name.should eq(beta.method_ir.method.name)
    {alpha, beta}.each do |projection|
      projection.plan.same?(plan).should be_true
      projection.retired_calls.all? { |call| call.method_ir.same?(projection.method_ir) }.should be_true
    end
    alpha.retired_calls.map(&.result_id).should eq([0, 3])
    beta.retired_calls.map(&.result_id).should eq([2, 4])
    (0...plan.root_slot_count).map { |slot| alpha.projected_slot(slot) }.should eq([0, 1, nil, 2, 3, nil, 4])
    (0...plan.root_slot_count).map { |slot| beta.projected_slot(slot) }.should eq([0, 1, 2, 3, nil, 4, nil])
  end

  it "rejects root tables that no longer match instruction ownership and order" do
    project = File.realpath(File.expand_path("fixtures/instance-bridge-stack-trial", __DIR__))
    _, program = build_instance_program(project, "native-instance-root-ownership")
    facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
    plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
    constructors, invocations = plan.root_tables_for_spec
    constructors.should eq({0 => 0, 1 => 3})
    invocations.should eq({0 => {1, nil}, 1 => {2, 2}, 2 => {4, nil}, 3 => {5, 5}})
    plan.validate!

    # Same cardinality, but the local and escaping call exchange slots.
    invocations[0], invocations[1] = invocations[1], invocations[0]
    error = expect_raises(AdamasV2::ProjectNativeInstanceEmissionPlanError) { plan.validate! }
    error.code.should eq("InvalidRootSlots")
    emission_error = expect_raises(AdamasV2::NativeInstanceEmissionError) { AdamasV2::LLVMNativeInstanceEmitter.emit(plan) }
    emission_error.code.should eq("InvalidRootSlots")
    error = expect_raises(AdamasV2::ProjectNativeInstanceEmissionPlanError) do
      AdamasV2::ProjectNativeInstancePlacementAnalysis.query(plan, max_escape_operations: 64, max_field_operations: 64)
    end
    error.code.should eq("InvalidRootSlots")
    invocations[0], invocations[1] = invocations[1], invocations[0]

    constructors[0], invocations[0] = invocations[0][0], {constructors[0], nil}
    error = expect_raises(AdamasV2::ProjectNativeInstanceEmissionPlanError) { plan.validate! }
    error.code.should eq("InvalidRootSlots")
    constructors[0], invocations[0] = invocations[0][0], {constructors[0], nil}

    nonallocating = program.invocations.find! { |call| call.method_ir.allocation.nil? }
    original = invocations.dup
    {
      "duplicate"     => original.merge({0 => original[1]}),
      "missing"       => original.reject(0).merge({99 => original[0]}),
      "extra"         => original.merge({99 => {6, nil}}),
      "nonallocating" => original.merge({nonallocating.result_id => {6, nil}}),
    }.each do |label, forged|
      invocations.clear.merge!(forged)
      error = expect_raises(AdamasV2::ProjectNativeInstanceEmissionPlanError) { plan.validate! }
      error.code.should eq("InvalidRootSlots"), label
    end
    invocations.clear.merge!(original)
    plan.validate!
  end

  it "builds and runs generic source-derived operations at O2 and O3" do
    project = File.realpath(File.expand_path("fixtures/instance-bridge-generic", __DIR__))
    pinned = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
    pinned[:success].should be_true
    pinned[:stdout].should_not be_empty

    _, program = build_instance_program(project, "native-instance-emission")
    runtime_facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
    plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, runtime_facts)
    backend = AdamasV2::LLVMNativeInstanceBackend.new(AdamasV2::SpecSupport.toolchain_manifest_path)

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-program") do |run_root|
      {"release" => "release", "release-o3" => "release-o3"}.each do |label, mode|
        artifact = backend.compile(plan, File.join(run_root, label), mode)
        [artifact.executable_path, artifact.collector_path.not_nil!].each do |path|
          signature = AdamasV2::SpecSupport::NativeInstanceBridge.verify_strict_signature(path)
          unless signature[:success]
            raise "strict codesign verification failed for #{File.basename(path)} (#{signature[:exit_code]}): #{signature[:stdout]}#{signature[:stderr]}"
          end
        end
        stdout = IO::Memory.new
        stderr = IO::Memory.new
        status = Process.run(artifact.executable_path, [] of String, output: stdout, error: stderr, chdir: run_root)
        status.success?.should be_true
        stderr.to_s.should eq("")
        stdout.to_s.should eq(pinned[:stdout])
        File.file?(artifact.collector_path.not_nil!).should be_true
        File.file?(artifact.llvm_ir_path).should be_true
        File.file?(artifact.optimized_bitcode_path).should be_true
      end
    end
  end
end

describe "field sequence IR seal" do
  it "rejects reordered, substituted, and malformed receiver effects and arithmetic" do
    project = File.realpath(File.expand_path("fixtures/instance-bridge-field-sequence", __DIR__))
    _, program = build_instance_program(project, "native-instance-sequence-seal")
    ir = program.invocations.find! { |call| call.method_ir.method.name == "bump" }.method_ir
    ops = ir.operations
    ops.map(&.kind.to_s).should eq(["FieldRead", "CheckedAddInt32", "FieldRead", "WrappingAddInt32", "FieldWrite", "FieldRead", "CheckedAddInt32", "FieldWrite", "FieldRead", "WrappingSubtractInt32", "ReturnValue"])
    write = ops[4]
    read = ops[5]
    arithmetic = ops[6]
    op = AdamasV2::ProjectNativeInstanceIROperation
    [
      op.forge_for_spec(SpecInstanceOpKind::FieldWrite, nil, 1, write.left_id, nil, write.field, nil, write.source),
      op.forge_for_spec(SpecInstanceOpKind::FieldWrite, nil, 0, 1, nil, write.field, nil, write.source),
      op.forge_for_spec(SpecInstanceOpKind::FieldWrite, 9, 0, write.left_id, nil, write.field, nil, write.source),
      op.forge_for_spec(SpecInstanceOpKind::FieldWrite, nil, 0, write.left_id, nil, write.field, nil, read.source),
    ].each do |forged|
      changed = ops.dup
      changed[4] = forged
      expect_raises(ArgumentError) { AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, changed) }
    end
    [
      op.forge_for_spec(SpecInstanceOpKind::FieldRead, read.result_id, 0, nil, nil, read.field, nil, ops[0].source),
      op.forge_for_spec(SpecInstanceOpKind::FieldRead, 2, 0, nil, nil, read.field, nil, read.source),
    ].each do |forged|
      changed = ops.dup
      changed[5] = forged
      expect_raises(ArgumentError) { AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, changed) }
    end
    changed = ops.dup
    changed[6] = op.forge_for_spec(SpecInstanceOpKind::CheckedAddInt32, arithmetic.result_id, nil, 2, 1, nil, arithmetic.core_binding, arithmetic.source)
    expect_raises(ArgumentError) { AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, changed) }
    changed = ops.dup
    changed.delete_at(1)
    changed.delete_at(0)
    expect_raises(ArgumentError) { AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, changed) }
    changed = ops.dup
    changed.swap(4, 5)
    expect_raises(ArgumentError) { AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, changed) }
  end
end

describe "Int32 body IR seal" do
  {
    {"instance-method-loops", ["fibonacci", "gcd", "rows", "walk", "down"], 4},
    {"instance-array-fields", ["get", "mark", "last", "back", "follow", "order", "fill", "total", "primes"], 6},
  }.each do |fixture, names, binding_count|
    it "rejects every changed, missing, repeated or reordered operation of #{fixture}" do
      project = File.realpath(File.expand_path("fixtures/#{fixture}", __DIR__))
      _, program = build_instance_program(project, "native-instance-loop-seal")
      irs = program.invocations.map(&.method_ir).select { |ir| ir.int32_body? }.uniq!
      irs.map(&.method.name).should eq(names)
      seal = AdamasV2::ProjectNativeInstanceMethodIR
      bindings = irs.flat_map(&.operations).compact_map(&.core_binding).uniq!(&.operation)
      bindings.size.should eq(binding_count)
      irs.each do |ir|
        ops = ir.operations
        fields = ir.inventory.class_for_path(ir.method.owner.qualified_path).not_nil!.fields
        seal.issue_for_spec(ir, ops.dup).operations.should eq(ops)
        ops.each_with_index do |op, index|
          variants = [] of AdamasV2::ProjectNativeInstanceIROperation
          forge = ->(kind : SpecInstanceOpKind, ids : Array(Int32?), field : AdamasV2::ProjectNativeInstanceField?, binding : AdamasV2::ProjectNativeCoreBinding?, source : AdamasV2::ProjectHirNodeHandle) do
            variants << AdamasV2::ProjectNativeInstanceIROperation.forge_for_spec(kind, ids[0], ids[1], ids[2], ids[3], field, binding, source, slot: ids[4], constant: ids[5])
          end
          ids = [op.result_id, op.receiver_id, op.left_id, op.right_id, op.local_slot, op.literal]
          SpecInstanceOpKind.each { |kind| forge.call(kind, ids, op.field, op.core_binding, op.source) unless kind == op.kind }
          ids.each_with_index do |id, position|
            [nil, 0, 1, 2, id.try(&.+(1))].uniq!.each do |other|
              forge.call(op.kind, ids.dup.tap { |changed| changed[position] = other }, op.field, op.core_binding, op.source) unless other == id
            end
          end
          ([nil] + fields).each { |field| forge.call(op.kind, ids, field, op.core_binding, op.source) unless field.same?(op.field) }
          ([nil] + bindings).each { |binding| forge.call(op.kind, ids, op.field, binding, op.source) unless binding.try(&.operation) == op.core_binding.try(&.operation) }
          ops.map(&.source).uniq!(&.source_ref).each { |source| forge.call(op.kind, ids, op.field, op.core_binding, source) unless source.source_ref == op.source.source_ref }
          variants.size.should be > 25
          changed = variants.map { |variant| ops.dup.tap { |list| list[index] = variant } }
          changed << ops.dup.tap(&.delete_at(index))
          changed << ops.dup.tap(&.insert(index, op))
          changed << ops.dup.tap(&.swap(index, index + 1)) if index + 1 < ops.size
          accepted = changed.reject do |list|
            seal.issue_for_spec(ir, list)
            false
          rescue ArgumentError
            true
          end
          accepted.map { |list| {ir.method.name, index, list[index]?.try(&.kind)} }.should be_empty
        end
      end
    end
  end

  it "rejects array operations in a body without an array access" do
    project = File.realpath(File.expand_path("fixtures/instance-array-fields", __DIR__))
    _, program = build_instance_program(project, "native-instance-array-foreign")
    irs = program.invocations.map(&.method_ir).uniq!
    kinds = irs.flat_map(&.operations).select { |op| op.kind.array_read? || op.kind.array_write? }.uniq!(&.kind)
    kinds.size.should eq(2)
    others = irs.select(&.method.name.in?("table", "fresh"))
    others.size.should eq(2)
    others.each do |ir|
      kinds.each do |op|
        forged = AdamasV2::ProjectNativeInstanceIROperation.forge_for_spec(op.kind, op.result_id, op.receiver_id, op.left_id, op.right_id, op.field, op.core_binding, ir.operations.first.source)
        (0..ir.operations.size).each do |index|
          expect_raises(ArgumentError) { AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, ir.operations.dup.insert(index, forged)) }
        end
      end
    end
  end

  it "rejects these operations in another body" do
    project = File.realpath(File.expand_path("fixtures/instance-method-loops", __DIR__))
    _, program = build_instance_program(project, "native-instance-loop-foreign")
    loops = program.invocations.find!(&.method_ir.int32_body?).method_ir.operations
    kinds = loops.uniq(&.kind)
    _, other = build_instance_program(File.realpath(File.expand_path("fixtures/instance-bridge-field-sequence", __DIR__)), "native-instance-loop-none")
    irs = [program.invocations.find!(&.method_ir.method.name.==("read")).method_ir, other.invocations.find!(&.method_ir.method.name.==("bump")).method_ir]
    irs.each do |ir|
      ir.int32_body?.should be_false
      kinds.each do |op|
        forged = AdamasV2::ProjectNativeInstanceIROperation.forge_for_spec(op.kind, op.result_id, op.receiver_id, op.left_id, op.right_id, op.field, op.core_binding,
          ir.operations.first.source, slot: op.local_slot, constant: op.literal)
        (0..ir.operations.size).each do |index|
          expect_raises(ArgumentError) { AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, ir.operations.dup.insert(index, forged)) }
        end
      end
    end
  end
end

describe AdamasV2::NativeInstanceOptimizationSchedule do
  it "tracks three independent fields through cross-field reads and writes" do
    source = <<-CRYSTAL
      class Triple
        def initialize(@a : ::Int32, @b : ::Int32, @c : ::Int32)
        end

        def local(value : ::Int32) : ::Int32
          obj = ::Triple.new(31, value, 47)
          obj.mix(3)
        end

        def mix(delta : ::Int32) : ::Int32
          @c = @b &+ delta
          @b = @a + delta
          @a = @c &- delta
          @b &+ delta
        end
      end

      owner = Triple.new(5, 11, 17)
      puts(owner.local(13))
      puts(owner.mix(2))
      CRYSTAL
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-triple") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      _, program = build_instance_program(File.realpath(scratch), "native-instance-triple")
      facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
      plan.root_slot_count.should eq(2)
      layout = plan.planned_classes.first.layout
      layout.field_offsets_bytes.should eq([4_u64, 8_u64, 12_u64])
      layout.size_bytes.should eq(16_u64)
      caller = plan.method_irs.find!(&.method.name.==("local"))
      leaf = plan.method_irs.find!(&.method.name.==("mix"))
      ops = caller.operations
      _, a, b, c, call, _ = ops
      [a, b, c].map(&.initializer_scalar).should eq([31, nil, 47])
      [a, b, c].map(&.left_id).should eq([nil, 1, nil])
      schedule = AdamasV2::NativeInstanceOptimizationSchedule
      mode = AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields
      forward = schedule.run(plan, mode).forwards[call]
      reads = leaf.operations.select(&.kind.field_read?)
      writes = leaf.operations.select(&.kind.field_write?)
      reads.first(2).map { |read| forward.source_for(read) }.should eq([b, a])
      assert_native_field_write(forward.source_for(reads[2]), call, writes[0])
      assert_native_field_write(forward.source_for(reads[3]), call, writes[1])
      budget = ops.size + leaf.operations.size
      effects = AdamasV2::ProjectNativeInstanceTaintAnalysis.query(caller, max_operations: budget)
      effects.coverage_gap.should be_nil
      effects.dependencies.should eq([a.initializer.not_nil!.method.declaration, leaf.method.declaration])
      declarations = [a, b, c].map(&.field.not_nil!.declaration)
      effects.field_accesses.map(&.witness.field_declaration).should eq(
        [0, 1, 2, 1, 2, 0, 1, 2, 0, 1].map { |index| declarations[index] }
      )
      schedule.run(plan, mode, max_field_operations: budget - 1).forwards.should be_empty
      schedule.run(plan, mode, max_escape_operations: budget - 1).forwards.should be_empty
      schedule.run(plan, mode, max_escape_operations: budget, max_field_operations: budget).forwards.size.should eq(1)

      # Matching receiver IDs and Int32 types cannot authorize a different
      # initialization, field declaration or stored operand.
      seal = AdamasV2::ProjectNativeInstanceMethodIR
      forge = AdamasV2::ProjectNativeInstanceIROperation
      expect_raises(ArgumentError) { seal.issue_for_spec(caller, ops.dup.swap(1, 3)) }
      expect_raises(ArgumentError) { seal.issue_for_spec(caller, ops.reject(&.same?(c))) }
      [
        forge.forge_for_spec(a.kind, nil, 2, nil, nil, a.field, nil, a.source, a.initializer, literal: 47),
        forge.forge_for_spec(a.kind, nil, 2, 1, nil, a.field, nil, a.source, a.initializer, literal: 31),
        forge.forge_for_spec(a.kind, nil, 2, nil, nil, b.field, nil, a.source, a.initializer, literal: 31),
        forge.forge_for_spec(a.kind, nil, 2, nil, nil, a.field, nil, c.source, a.initializer, literal: 31),
      ].each do |forged|
        changed = ops.dup
        changed[1] = forged
        expect_raises(ArgumentError) { seal.issue_for_spec(caller, changed) }
      end
      [reads.first, writes.first].each do |op|
        changed = leaf.operations
        changed[changed.index!(op)] = forge.forge_for_spec(op.kind, op.result_id, 0, op.left_id, nil, a.field, nil, op.source)
        expect_raises(ArgumentError) { seal.issue_for_spec(leaf, changed) }
      end
      op = reads.first
      hidden = forge.forge_for_spec(op.kind, op.result_id, 0, nil, nil, op.field, nil, op.source, literal: 0)
      expect_raises(ArgumentError) { seal.issue_for_spec(leaf, [hidden] + leaf.operations[1..]) }
    end
  end

  it "joins only live field definitions and rejects forged branch operations" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-joins") do |scratch|
      File.write(File.join(scratch, "main.cr"), <<-CRYSTAL)
        class Triple
          def initialize(@a : ::Int32, @b : ::Int32, @c : ::Int32)
          end

          def local(value : ::Int32) : ::Int32
            obj = ::Triple.new(31, value, 47)
            obj.mix(3)
          end

          def mix(delta : ::Int32) : ::Int32
            @b = @b &+ delta
            if @a > delta
              if delta > 0
                @b = @b + delta
              else
                @c = @b &- delta
              end
            else
              @b = delta
            end
            @c = delta
            @a &+ delta
            @b + delta
            @b
          end
        end

        owner = Triple.new(5, 11, 17)
        puts(owner.local(13))
        puts(owner.mix(2))
        CRYSTAL
      _, program = build_instance_program(File.realpath(scratch), "native-instance-joins")
      facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
      caller = plan.method_irs.find!(&.method.name.==("local"))
      leaf = plan.method_irs.find!(&.method.name.==("mix"))
      ops = leaf.operations
      reads = ops.select(&.kind.field_read?)
      writes = ops.select(&.kind.field_write?)
      outer_if, inner_if = ops.select(&.kind.field_if?)
      inner_end, outer_end = ops.select(&.kind.field_end?)
      schedule = AdamasV2::NativeInstanceOptimizationSchedule
      mode = AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields
      budget = caller.operations.size + ops.size
      call = caller.operations[-2]
      forward = schedule.run(plan, mode, max_escape_operations: budget, max_field_operations: budget).forwards[call]
      schedule.run(plan, mode, max_escape_operations: budget - 1).forwards.should be_empty
      schedule.run(plan, mode, max_field_operations: budget - 1).forwards.should be_empty

      # The inner else reads the pre-branch write, never the then value.
      # No phi is needed for untouched a or overwritten c.
      outer = forward.source_for(reads.last).as(AdamasV2::NativeInstanceFieldMerge)
      inner = outer.then_source.as(AdamasV2::NativeInstanceFieldMerge)
      assert_native_field_write(outer.else_source, call, writes[3])
      assert_native_field_write(inner.then_source, call, writes[1])
      assert_native_field_write(inner.else_source, call, writes[0])
      assert_native_field_write(forward.source_for(reads[3]), call, writes[0])
      forward.source_for(reads[-3]).should eq(caller.operations[1])
      forward.source_for(reads[-2]).should eq(outer)
      forward.merges_at(inner_end).should eq([inner])
      forward.merges_at(outer_end).should eq([outer])

      # The first b store still reaches the exit through the inner else.
      # Only the inner c store is unconditionally overwritten after the join.
      elide = AdamasV2::NativeInstanceOptimizationMode::ElideLocalStores
      reduced = schedule.run(plan, elide).forwards[call]
      writes.map { |op| reduced.store_required?(op) }.should eq([true, true, false, true, true])
      writes.all? { |op| forward.store_required?(op) }.should be_true
      emitter = AdamasV2::LLVMNativeInstanceEmitter
      original = emitter.emit(plan, mode)
      dead = /  store i32 %forward_\d+, ptr %constructor_field_method_\d+_2, align 4\n/
      original.scan(dead).size.should eq(1)
      emitter.emit(plan, elide).should eq(original.sub(dead, ""))

      forge = AdamasV2::ProjectNativeInstanceIROperation
      seal = AdamasV2::ProjectNativeInstanceMethodIR
      marker = ops.find!(&.kind.field_else?)
      store = writes[3]
      [
        {outer_if, forge.forge_for_spec(outer_if.kind, nil, nil, 1, 1, nil, outer_if.core_binding, outer_if.source)},
        {outer_if, forge.forge_for_spec(outer_if.kind, nil, nil, outer_if.left_id, nil, nil, outer_if.core_binding, outer_if.source)},
        {inner_if, forge.forge_for_spec(inner_if.kind, nil, nil, 1, nil, nil, nil, inner_if.source)},
        {marker, forge.forge_for_spec(marker.kind, nil, nil, 1, nil, nil, nil, marker.source)},
        {marker, forge.forge_for_spec(marker.kind, nil, nil, nil, nil, nil, nil, inner_end.source)},
        {store, forge.forge_for_spec(store.kind, nil, 0, writes[1].left_id, nil, store.field, nil, store.source)},
      ].each do |original, forged|
        changed = ops.dup
        changed[ops.index!(original)] = forged
        expect_raises(ArgumentError) { seal.issue_for_spec(leaf, changed) }
      end
      expect_raises(ArgumentError) { seal.issue_for_spec(leaf, ops.reject(&.same?(marker))) }
      expect_raises(ArgumentError) { seal.issue_for_spec(leaf, ops.dup.swap(ops.index!(inner_end), ops.index!(outer_end))) }
    end
  end

  it "forwards only the initialized field of each exact local receiver" do
    project = File.realpath(File.expand_path("fixtures/instance-bridge-interleaved-locals", __DIR__))
    _, program = build_instance_program(project, "native-instance-field-forwarding")
    facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
    plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
    schedule = AdamasV2::NativeInstanceOptimizationSchedule
    schedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::Direct).forwards.should be_empty
    schedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::EmptySchedule).forwards.should be_empty
    forwards = schedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields).forwards
    forwards.size.should eq(2)
    plan.method_irs.select { |ir| ir.method.name == "local" }.each do |ir|
      _, initialization, call, _ = ir.operations
      leaf = plan.method_irs.find! { |candidate| candidate.method.same?(call.scalar_call.not_nil!.target.method) }
      forwards[call].leaf.same?(leaf).should be_true
      leaf.operations[1].kind.checked_add_int32?.should be_true
      forwards[call].source_for(leaf.operations.first).same?(initialization).should be_true
      initialization.left_id.should eq(1)
      call.scalar_call.not_nil!.target.method.owner.same_type?(ir.method.owner).should be_true
    end
    plan.method_irs.select { |ir| ir.method.name == "fresh" }.each do |ir|
      ir.operations.each { |op| forwards.has_key?(op).should be_false }
    end
    schedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields, max_escape_operations: 6).forwards.should be_empty
    schedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields, max_field_operations: 6).forwards.should be_empty
    schedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields, max_escape_operations: 0, max_field_operations: 0).forwards.should be_empty
    plan.root_slot_count.should eq(7)
  end

  it "maps each read to the last store and rejects an incomplete caller or leaf proof" do
    project = File.realpath(File.expand_path("fixtures/instance-bridge-field-sequence", __DIR__))
    _, program = build_instance_program(project, "native-instance-reaching-stores")
    facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
    plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
    caller = plan.method_irs.find!(&.method.name.==("local"))
    _, initializer, call, _ = caller.operations
    leaf = plan.method_irs.find!(&.method.name.==("bump"))
    reads = leaf.operations.select(&.kind.field_read?)
    writes = leaf.operations.select(&.kind.field_write?)
    cost = caller.operations.size + leaf.operations.size
    schedule = AdamasV2::NativeInstanceOptimizationSchedule
    mode = AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields
    schedule.run(plan, mode, max_escape_operations: cost - 1).forwards.should be_empty
    schedule.run(plan, mode, max_field_operations: cost - 1).forwards.should be_empty
    forwards = schedule.run(plan, mode, max_escape_operations: cost, max_field_operations: cost).forwards
    forwards.keys.should eq([call])
    reads.first(2).map { |read| forwards[call].source_for(read) }.should eq([initializer, initializer])
    assert_native_field_write(forwards[call].source_for(reads[2]), call, writes[0])
    assert_native_field_write(forwards[call].source_for(reads[3]), call, writes[1])
  end

  it "tracks independent live groups through one ordered access trace and a shared budget" do
    project = File.realpath(File.expand_path("fixtures/instance-bridge-live-groups", __DIR__))
    _, program = build_instance_program(project, "native-live-groups")
    facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
    plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
    caller = plan.method_irs.find!(&.method.name.==("local"))
    ops = caller.operations
    ops.size.should eq(12)
    a, value_a, other_a, step_a, b, value_b, other_b, step_b, shift_a, shift_b, read, returned = ops
    caller.allocations.should eq([a, b])
    caller.allocations.map(&.result_id).should eq([2, 4])
    calls = ops.select(&.kind.call_int32?)
    calls.map(&.receiver_id).should eq([2, 4, 2, 4, 2])
    calls.map(&.result_id).should eq([3, 5, 6, 7, 8])
    returned.left_id.should eq(8)
    budget = ops.size + calls.sum { |call| call.scalar_call.not_nil!.target.operations.size }
    escape = AdamasV2::ProjectNativeInstanceEscapeAnalysis
    escape.query(caller, budget).escape.unknown?.should be_true
    assessment = AdamasV2::ProjectNativeInstancePlacementAnalysis.query(plan,
      max_escape_operations: budget, max_field_operations: budget).first
    assessment.escapes.map(&.allocation).should eq([a.source, b.source])
    assessment.escapes.all?(&.escape.no_escape?).should be_true
    assessment.stack_proof_gaps.multiple_allocations?.should be_true
    assessment.root_projection.should be_nil
    trace = assessment.field_effects.field_accesses.map(&.witness.receiver_origin)
    # Each step touches six fields, each shift three and the final read one.
    trace.should eq([a.source] * 8 + [b.source] * 8 + [a.source] * 3 + [b.source] * 3 + [a.source])

    schedule = AdamasV2::NativeInstanceOptimizationSchedule
    mode = AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields
    elide = AdamasV2::NativeInstanceOptimizationMode::ElideLocalStores
    {budget - 1, 4}.each do |limit|
      short = escape.query_all(caller, limit)
      short.size.should eq(2)
      short.all? { |fact| fact.escape.unknown? && fact.unknown_reason.try(&.budget_exhausted?) }.should be_true
      {mode, elide}.each do |variant|
        schedule.run(plan, variant, max_escape_operations: limit).forwards.should be_empty
        schedule.run(plan, variant, max_field_operations: limit).forwards.should be_empty
      end
    end
    sroa = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
    {schedule.run(plan, sroa, max_escape_operations: budget - 1),
     schedule.run(plan, sroa, max_field_operations: budget - 1)}.each do |incomplete|
      incomplete.scalarized?(caller).should be_false
      incomplete.forwards.should be_empty
      incomplete.materializations_before(b).should be_empty
      incomplete.materializations_before(returned).should be_empty
    end
    scalar = schedule.run(plan, sroa, max_escape_operations: budget, max_field_operations: budget)
    scalar.scalarized?(caller).should be_true
    scalar.forwards.keys.should eq(calls)
    scalar.materializations_before(a).should be_empty
    first = scalar.materializations_before(b)
    first.map { |entry| {entry.receiver_id, entry.field.index} }.should eq([{2, 0}, {2, 1}])
    first[0].source.as(AdamasV2::NativeInstanceFieldMerge).call.should eq(step_a)
    first[1].source.should eq(other_a)
    # Only a.value changes again. The two shift calls share a leaf but their
    # definitions and destination objects must remain distinct.
    final = scalar.materializations_before(returned)
    final.map { |entry| {entry.receiver_id, entry.field.index} }.should eq([{2, 0}, {4, 0}, {4, 1}])
    {shift_a, shift_b}.each_with_index do |shift, index|
      assert_native_field_write(final[index].source, shift, scalar.forwards[shift].leaf.operations.find!(&.kind.field_write?))
    end
    final[2].source.should eq(other_b)

    # Both calls use the same leaf and both values feed later reads. Only
    # the first object's branch stores must survive the intervening allocation.
    reduced = schedule.run(plan, elide, max_escape_operations: budget, max_field_operations: budget).forwards
    reduced.keys.should eq(calls)
    writes = reduced[step_a].leaf.operations.select(&.kind.field_write?)
    writes.size.should eq(2)
    writes.map { |op| reduced[step_a].store_required?(op) }.should eq([true, true])
    writes.map { |op| reduced[step_b].store_required?(op) }.should eq([false, false])
    forwards = schedule.run(plan, mode, max_escape_operations: budget, max_field_operations: budget).forwards
    forwards.keys.should eq(calls)
    { {step_a, value_a, other_a, shift_a}, {step_b, value_b, other_b, shift_b} }.each do |step, value, other, shift|
      operations = forwards[step].leaf.operations
      reads = operations.select(&.kind.field_read?)
      forwards[step].source_for(reads.first).same?(value).should be_true
      forwards[step].source_for(reads.last).same?(other).should be_true
      merges = forwards[step].merges_at(operations.find!(&.kind.field_end?))
      merges.size.should eq(1)
      merge = merges.first
      merge.call.same?(step).should be_true
      shift_read = forwards[shift].leaf.operations.find!(&.kind.field_read?)
      forwards[shift].source_for(shift_read).same?(merge).should be_true
    end
    final_read = forwards[read].leaf.operations.find!(&.kind.field_read?)
    assert_native_field_write(forwards[read].source_for(final_read), shift_a, forwards[shift_a].leaf.operations.find!(&.kind.field_write?))
  end

  it "rejects cross-wired live groups even when both receivers and root slots exist" do
    project = File.realpath(File.expand_path("fixtures/instance-bridge-live-groups", __DIR__))
    _, program = build_instance_program(project, "native-live-groups-ownership")
    facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
    plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
    caller = plan.method_irs.find!(&.method.name.==("local"))
    ops = caller.operations
    seal = AdamasV2::ProjectNativeInstanceMethodIR
    forge = AdamasV2::ProjectNativeInstanceIROperation
    {5, 6, 7, 8, 9, 10}.each do |index|
      op = ops[index]
      wrong = op.receiver_id == 2 ? 4 : 2
      changed = ops.dup
      changed[index] = forge.forge_for_spec(op.kind, op.result_id, wrong, op.left_id, op.right_id,
        op.field, op.core_binding, op.source, op.initializer, op.scalar_call, op.initializer_scalar)
      expect_raises(ArgumentError) { seal.issue_for_spec(caller, changed) }
    end
    reused = ops.dup
    reused[4] = forge.forge_for_spec(ops[4].kind, 2, nil, nil, nil, nil, nil, ops[4].source)
    expect_raises(ArgumentError) { seal.issue_for_spec(caller, reused) }
    plan.root_slot_count.should eq(6)
    constructors, invocations = plan.root_tables_for_spec
    constructors.should eq({0 => 0, 1 => 5})
    invocations.should eq({0 => {1, nil}, 1 => {3, nil}})
    # The second call would overlap the last root of the first call.
    invocations[1] = {2, nil}
    error = expect_raises(AdamasV2::ProjectNativeInstanceEmissionPlanError) { plan.validate_root_slots! }
    error.code.should eq("InvalidRootSlots")
  end

  %w(calls alias).each do |variant|
    it "tracks reaching writes and live joins by invocation through the local #{variant} chain" do
      project = File.realpath(File.expand_path("fixtures/instance-bridge-field-#{variant}", __DIR__))
      _, program = build_instance_program(project, "native-instance-field-#{variant}")
      facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
      caller = plan.method_irs.find!(&.method.name.==("local"))
      ops = caller.operations
      ops.size.should eq(8)
      _, value, other, first, second, shift, read, returned = ops
      calls = ops.select(&.kind.call_int32?)
      calls.map(&.receiver_id).should eq([2, 2, 2, 2])
      calls.map(&.result_id).should eq([3, 4, 5, 6])
      calls.map(&.scalar_call.not_nil!.argument).should eq([3, -2, 4, 1])
      returned.left_id.should eq(6)
      targets = calls.map(&.scalar_call.not_nil!.target)
      targets[0].same?(targets[1]).should be_true
      budget = ops.size + targets.sum(&.operations.size)
      declarations = targets.map(&.method.declaration)
      escape = AdamasV2::ProjectNativeInstanceEscapeAnalysis.query(caller, max_operations: budget)
      escape.dependencies.should eq(declarations)
      effects = AdamasV2::ProjectNativeInstanceTaintAnalysis.query(caller, max_operations: budget)
      effects.dependencies.should eq([value.initializer.not_nil!.method.declaration] + declarations)
      schedule = AdamasV2::NativeInstanceOptimizationSchedule
      mode = AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields
      {budget - 1, budget - targets.last.operations.size - 1}.each do |limit|
        schedule.run(plan, mode, max_escape_operations: limit).forwards.should be_empty
        schedule.run(plan, mode, max_field_operations: limit).forwards.should be_empty
      end
      forwards = schedule.run(plan, mode, max_escape_operations: budget, max_field_operations: budget).forwards
      forwards.keys.should eq(calls)
      step = forwards[first].leaf
      forwards[second].leaf.same?(step).should be_true
      join = step.operations.find!(&.kind.field_end?)
      reads = step.operations.select(&.kind.field_read?)
      writes = step.operations.select(&.kind.field_write?)
      # Neither step returns @value. Only a later invocation needs its phi.
      previous = value
      {first, second}.each do |call|
        forward = forwards[call]
        forward.source_for(reads.first).same?(previous).should be_true
        forward.source_for(reads.last).same?(other).should be_true
        merges = forward.merges_at(join)
        merges.size.should eq(1)
        merged = merges.first
        merged.call.same?(call).should be_true
        assert_native_field_write(merged.then_source, call, writes[0])
        assert_native_field_write(merged.else_source, call, writes[1])
        previous = merged
      end
      shift_ops = forwards[shift].leaf.operations
      forwards[shift].source_for(shift_ops.find!(&.kind.field_read?)).same?(previous).should be_true
      last_read = forwards[read].leaf.operations.find!(&.kind.field_read?)
      assert_native_field_write(forwards[read].source_for(last_read), shift, shift_ops.find!(&.kind.field_write?))

      seal = AdamasV2::ProjectNativeInstanceMethodIR
      forge = AdamasV2::ProjectNativeInstanceIROperation
      missing = ops.dup
      missing.delete_at(4)
      expect_raises(ArgumentError) { seal.issue_for_spec(caller, missing) }
      expect_raises(ArgumentError) { seal.issue_for_spec(caller, ops.dup.swap(3, 4)) }
      {
        forge.forge_for_spec(second.kind, 3, 2, nil, nil, nil, nil, second.source, call: second.scalar_call),
        forge.forge_for_spec(second.kind, 4, 0, nil, nil, nil, nil, second.source, call: second.scalar_call),
        forge.forge_for_spec(second.kind, 4, 2, nil, nil, nil, nil, second.source, call: first.scalar_call),
        forge.forge_for_spec(second.kind, 4, 2, nil, nil, nil, nil, first.source, call: second.scalar_call),
      }.each do |forged|
        changed = ops.dup
        changed[4] = forged
        expect_raises(ArgumentError) { seal.issue_for_spec(caller, changed) }
      end
      stale = forge.forge_for_spec(returned.kind, nil, nil, 3, nil, nil, nil, returned.source)
      expect_raises(ArgumentError) { seal.issue_for_spec(caller, ops[0...-1] + [stale]) }
    end
  end

  it "keeps the whole local call chain direct when repeated calls exhaust the default budget" do
    template = File.read(File.expand_path("fixtures/instance-bridge-field-calls/main.cr", __DIR__))
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-call-budget") do |scratch|
      File.write(File.join(scratch, "main.cr"), template.sub("    obj.step(3)\n", "    obj.step(3)\n" * 8))
      _, program = build_instance_program(File.realpath(scratch), "native-instance-call-budget")
      facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
      mode = AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields
      schedule = AdamasV2::NativeInstanceOptimizationSchedule
      schedule.run(plan, mode).forwards.should be_empty
      schedule.run(plan, mode, max_escape_operations: 256, max_field_operations: 256).forwards.size.should eq(11)
      emitter = AdamasV2::LLVMNativeInstanceEmitter
      emitter.emit(plan, mode).should eq(emitter.emit(plan))
    end
  end

  it "checks every mixed edge but materializes only the corresponding scalar definitions" do
    project = File.realpath(File.join(__DIR__, "fixtures/instance-bridge-mixed-locals"))
    _, program = build_instance_program(project, "native-mixed-local-proof")
    facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
    plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
    schedule = AdamasV2::NativeInstanceOptimizationSchedule
    mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
    emitter = AdamasV2::LLVMNativeInstanceEmitter
    direct = emitter.emit(plan)
    {AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields,
     AdamasV2::NativeInstanceOptimizationMode::ElideLocalStores}.each do |prior|
      emitter.emit(plan, prior).should eq(direct)
    end

    locals = plan.method_irs.select(&.method.name.==("local"))
    locals.size.should eq(2)
    locals.each do |ir|
      ops = ir.operations
      a, b = ir.allocations
      calls = ops.select(&.kind.call_int32?)
      cost = ops.size + calls.sum { |call| call.scalar_call.not_nil!.target.operations.size }
      report = AdamasV2::ProjectNativeInstancePlacementAnalysis.query(plan,
        max_escape_operations: cost, max_field_operations: cost).find! { |entry| entry.escape.scope == ir.method.declaration }
      report.escapes.all?(&.escape.no_escape?).should be_true
      report.stack_proof_gaps.pointer_edges?.should be_true
      report.root_projection.should be_nil
      edges = ops.select { |op| op.kind.initialize_field? && op.field.not_nil!.value_type.kind.reference? }
      edges.size.should eq(2)
      edges.each do |edge|
        # The field either points back at the fresh allocation or at the
        # exact first argument. The allocating method's receiver is neither.
        edge.left_id.should eq(ir.formals.size == 2 ? edge.receiver_id : 1)
        forged = ops.dup
        forged[ops.index!(edge)] = AdamasV2::ProjectNativeInstanceIROperation.forge_for_spec(
          edge.kind, nil, edge.receiver_id, 0, nil, edge.field, nil, edge.source, edge.initializer)
        expect_raises(ArgumentError, /exact sealed initializer field/) do
          AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, forged)
        end
      end

      proof = schedule.run(plan, mode, max_escape_operations: cost, max_field_operations: cost)
      proof.scalarized?(ir).should be_true
      calls.all? { |op| proof.forwards.has_key?(op) }.should be_true
      { {b, a}, {ops.last, b} }.each do |boundary, object|
        writes = proof.materializations_before(boundary)
        writes.map { |w| {w.receiver_id, w.field.index} }.should eq([{object.result_id, 0}])
      end
      {schedule.run(plan, mode, max_escape_operations: cost - 1),
       schedule.run(plan, mode, max_field_operations: cost - 1)}.each do |short|
        short.scalarized?(ir).should be_false
        calls.any? { |op| short.forwards.has_key?(op) }.should be_false
        short.materializations_before(b).should be_empty
        short.materializations_before(ops.last).should be_empty
      end
    end
  end

  it "matches each projected read to its holder and either the self definition or the reference parameter" do
    project = File.realpath(File.join(__DIR__, "fixtures/instance-bridge-local-links"))
    _, program = build_instance_program(project, "native-local-link-proof")
    facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
    plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
    schedule = AdamasV2::NativeInstanceOptimizationSchedule
    mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
    locals = plan.method_irs.select(&.method.name.==("local"))
    locals.size.should eq(2)
    locals.each do |ir|
      ops = ir.operations
      calls = ops.select(&.kind.call_int32?)
      projected = calls.select(&.scalar_call.not_nil!.projection)
      external = ir.formals[1].value_type.kind.reference?
      projected.size.should eq(external ? 2 : 1)
      cost = ops.size + calls.sum do |op|
        call = op.scalar_call.not_nil!
        call.target.operations.size + 2 * (call.projection.try(&.size) || 0)
      end
      report = AdamasV2::ProjectNativeInstancePlacementAnalysis.query(plan,
        max_escape_operations: cost, max_field_operations: cost).find! { |entry| entry.escape.scope == ir.method.declaration }
      report.escapes.size.should eq(2)
      report.escapes.all?(&.escape.no_escape?).should be_true
      report.stack_proof_gaps.pointer_edges?.should be_true
      report.root_projection.should be_nil
      effects = report.field_effects
      effects.coverage_gap.should be_nil
      proof = schedule.run(plan, mode, max_escape_operations: cost, max_field_operations: cost)
      proof.scalarized?(ir).should be_true
      holder = ir.allocations.first
      origin = external ? ir.formals[1].parameter.not_nil!.syntax : holder.source
      reads = effects.field_accesses.last(2 * projected.size)
      projected.each_with_index do |op, index|
        call = op.scalar_call.not_nil!
        getter = call.projection.not_nil!.first.target
        op.receiver_id.should eq(holder.result_id)
        { {getter, holder.source}, {call.target, origin} }.each_with_index do |(target, receiver), step|
          read = target.operations.first
          access = reads[2 * index + step]
          access.kind.should eq(SpecInstanceOpKind::FieldRead)
          access.witness.should eq(AdamasV2::ProjectNativeInstanceFieldWitness.new(
            receiver, read.field.not_nil!.declaration, read.source))
        end
        proof.forwards.has_key?(op).should eq(!external)
        proof.external_receiver(op).should eq(external ? 1 : nil)
      end
      dependencies = projected.flat_map do |op|
        call = op.scalar_call.not_nil!
        [call.projection.not_nil!.first.target.method.declaration, call.target.method.declaration]
      end
      effects.dependencies.last(dependencies.size).should eq(dependencies)
      report.escape.dependencies.last(dependencies.size).should eq(dependencies)

      {schedule.run(plan, mode, max_escape_operations: cost - 1),
       schedule.run(plan, mode, max_field_operations: cost - 1)}.each do |short|
        short.scalarized?(ir).should be_false
        calls.each do |op|
          short.forwards.has_key?(op).should be_false
          short.external_receiver(op).should be_nil
        end
        short.materializations_before(ir.allocations.last).should be_empty
        short.materializations_before(ops.last).should be_empty
      end
    end
  end

  it "seals the exact intermediate getter and rejects forged receiver paths" do
    project = File.realpath(File.join(__DIR__, "fixtures/instance-bridge-local-links"))
    _, program = build_instance_program(project, "native-local-link-seal")
    locals = program.method_irs.select(&.method.name.==("local"))
    callers = locals.map { |ir| ir.operations[-2].scalar_call.not_nil! }
    locals.each_with_index do |ir, index|
      ops = ir.operations
      op = ops[-2]
      call = callers[index]
      getter = call.projection.not_nil!.first
      other = callers[1 - index]
      altered = [
        nil,
        getter.copy_with(argument: getter.argument.not_nil! + 1),
        getter.copy_with(argument: nil),
        getter.copy_with(source: op.source),
        getter.copy_with(target: other.projection.not_nil!.first.target),
      ]
      altered.each do |step|
        projection = step && AdamasV2::ProjectNativeInstanceIRProjectionPath.new([step])
        changed = ops.dup
        changed[-2] = AdamasV2::ProjectNativeInstanceIROperation.forge_for_spec(
          op.kind, op.result_id, op.receiver_id, nil, nil, nil, nil, op.source, call: call.copy_with(projection: projection))
        expect_raises(ArgumentError, /projection/) do
          AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, changed)
        end
      end
      { {ir.allocations.last.result_id, call}, {op.receiver_id, call.copy_with(target: other.target)} }.each do |(id, edge)|
        changed = ops.dup
        changed[-2] = AdamasV2::ProjectNativeInstanceIROperation.forge_for_spec(
          op.kind, op.result_id, id, nil, nil, nil, nil, op.source, call: edge)
        expect_raises(ArgumentError, /exact constructed receiver/) do
          AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, changed)
        end
      end
    end
  end

  it "refuses local getter chains with an unproven hop, a computed argument or a mutating leaf" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-links/main.cr"))
    {
      {"item.link(0).unknown(0).read(1)", /UnsupportedLocalAllocationCall/},
      {"item.link(0).link(value).read(1)", /NonInt32Literal/},
      {"item.link(0).link(1_u8).read(1)", /NonInt32Literal/},
      {"item.link(0).link(0b1).read(1)", /NonInt32Literal/},
      {"item.link(0).link(1).step(1)", /UnsupportedLocalAllocationCall/},
      {"item.link(value).read(1)", /NonInt32Literal/},
      {"item.link(0).step(1)", /UnsupportedLocalAllocationCall/},
    }.each do |replacement, reason|
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-local-link-refusal") do |scratch|
        File.write(File.join(scratch, "main.cr"), source.sub("alias_item.link(0).read(1)", replacement))
        expect_raises(Exception, reason) { build_instance_program(File.realpath(scratch), "native-local-link-refusal") }
      end
    end
  end

  it "requires each getter of a path in the declared class of an external object" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-links/main.cr"))
      .sub("    item.link(0).read(1)", "    item.link(0).link(1).read(1)")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-local-path-external") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      expect_raises(Exception, /getter must return an exact nominal reference field/) do
        build_instance_program(File.realpath(scratch), "native-local-path-external")
      end
    end
  end

  it "forwards the same reads in every caller of one leaf, not only in the first" do
    body = <<-CRYSTAL
        a = ::Node.new(value, other)
        b = ::Node.new(5, other)
        c = ::Node.new(6, other)
        a.item(0).read(1)
        if value > 3
          a.link(b, 0)
        else
          a.link(c, 0)
        end
        a.peer(0).read(2)
      end
      CRYSTAL
    source = <<-CRYSTAL
      class Cell
        def initialize(@n : ::Int32)
        end

        def read(delta : ::Int32) : ::Int32
          @n + delta
        end
      end

      class Node
        def initialize(@n : ::Int32, @item : ::Cell)
          @peer = self
        end

        def read(delta : ::Int32) : ::Int32
          @n + delta
        end

        def item(unused : ::Int32) : ::Cell
          @item
        end

        def peer(unused : ::Int32) : ::Node
          @peer
        end

        def link(other : ::Node, unused : ::Int32) : ::Int32
          @peer = other
          3
        end

        def first(other : ::Cell, value : ::Int32) : ::Int32
      #{body}

        def second(other : ::Cell, value : ::Int32) : ::Int32
      #{body}
      end

      cell = Cell.new(1)
      node = Node.new(2, cell)
      puts(node.first(cell, 4))
      puts(node.second(cell, 3))
      CRYSTAL
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-leaf-callers") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      _, program = build_instance_program(File.realpath(scratch), "native-leaf-callers")
      facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
      proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
      %w(first second).each do |name|
        ir = plan.method_irs.find! { |entry| entry.method.name == name }
        external, chosen = ir.operations.select { |op| op.scalar_call.try(&.projection) }
        proof.scalarized?(ir).should be_true, name
        proof.external_receiver(external).should eq(1), name
        proof.forwards.has_key?(chosen).should be_true, name
      end
    end
  end

  it "tracks each local graph hop at its use, including repeated visits and relinked edges" do
    project = File.realpath(File.join(__DIR__, "fixtures/instance-bridge-local-paths"))
    _, program = build_instance_program(project, "native-local-path-proof")
    facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
    plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
    ir = plan.method_irs.find! { |entry| entry.method.name == "local" }
    a, b, c, d = ir.allocations.first(4)
    projected = ir.operations.select { |op| op.scalar_call.try(&.projection) }
    projected.map { |op| op.scalar_call.not_nil!.projection.not_nil!.map(&.argument) }.should eq([[1, 2, 3], [4, 5]])

    # Five constructors, six relinks, two updates, two checked reads,
    # five getter invocations and the final return.
    cost = 5 * 3 + 6 * 3 + 2 * 6 + 2 * 4 + 5 * 2 + 1
    report = AdamasV2::ProjectNativeInstancePlacementAnalysis.query(plan,
      max_escape_operations: cost, max_field_operations: cost).first
    report.escapes.size.should eq(5)
    report.escapes.all?(&.escape.no_escape?).should be_true
    report.root_projection.should be_nil
    report.stack_proof_gaps.pointer_edges?.should be_true
    effects = report.field_effects
    effects.evidence.size.should eq(cost)
    effects.coverage_gap.should be_nil
    report.escape.evidence.should eq(effects.evidence)
    call = projected.first.scalar_call.not_nil!
    getter = call.projection.not_nil!.first.target
    effects.dependencies.count(getter.method.declaration).should eq(5)
    report.escape.dependencies.count(getter.method.declaration).should eq(5)
    link = getter.reference_getter_read.not_nil!
    read = call.target.projected_scalar_read.not_nil!
    accesses = effects.field_accesses.select { |access| [link.source, read.source].includes?(access.witness.source) }
    expected = [{c, link}, {b, link}, {a, link}, {b, read}, {a, link}, {c, link}, {d, read}]
    accesses.should eq(expected.map do |(holder, op)|
      AdamasV2::ProjectNativeInstanceFieldAccess.new(SpecInstanceOpKind::FieldRead,
        AdamasV2::ProjectNativeInstanceFieldWitness.new(holder.source, op.field.not_nil!.declaration, op.source))
    end)

    schedule = AdamasV2::NativeInstanceOptimizationSchedule
    mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
    proof = schedule.run(plan, mode)
    proof.scalarized?(ir).should be_true
    projected.map { |op| proof.forwards[op].receiver_id }.should eq([b.result_id, d.result_id])
    {22, cost - 1}.each do |limit|
      {schedule.run(plan, mode, max_escape_operations: limit),
       schedule.run(plan, mode, max_field_operations: limit)}.each do |short|
        short.scalarized?(ir).should be_false
        short.forwards.should be_empty
        ir.operations.each { |op| short.materializations_before(op).should be_empty }
      end
    end
  end

  it "accepts a separately issued getter but rejects another same-typed field of the same owner" do
    project = File.realpath(File.join(__DIR__, "fixtures/instance-bridge-foreign-branch"))
    _, program = build_instance_program(project, "native-getter-binding")
    left = program.method_irs.find! { |ir| ir.method.name == "left" }
    right = program.method_irs.find! { |ir| ir.method.name == "right" }
    ops = left.operations
    read = ops.first
    other = right.operations.first.field.not_nil!
    field = read.field.not_nil!
    other.owner.same_type?(field.owner).should be_true
    other.value_type.same_type?(field.value_type).should be_true
    other.same?(field).should be_false

    # Main and a local call may lower a declaration separately.
    reissued = AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(left, ops)
    reissued.same?(left).should be_false
    reissued.method.same?(left.method).should be_true
    ops[0] = AdamasV2::ProjectNativeInstanceIROperation.forge_for_spec(
      read.kind, read.result_id, read.receiver_id, read.left_id, read.right_id, other, read.core_binding, read.source)
    expect_raises(ArgumentError, /not the exact source read/) do
      AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(left, ops)
    end
  end

  it "seals each intermediate local graph getter against the exact source occurrence" do
    project = File.realpath(File.join(__DIR__, "fixtures/instance-bridge-local-paths"))
    _, program = build_instance_program(project, "native-local-path-seal")
    ir = program.method_irs.find! { |entry| entry.method.name == "local" }
    ops = ir.operations
    op = ops.find! { |operation| operation.scalar_call.try(&.projection) }
    call = op.scalar_call.not_nil!
    path = call.projection.not_nil!
    first, middle, last = path.to_a
    buffer = path.to_a
    copy = AdamasV2::ProjectNativeInstanceIRProjectionPath.new(buffer)
    buffer.clear
    copy.to_a.should eq([first, middle, last])
    expect_raises(ArgumentError, /empty/) { AdamasV2::ProjectNativeInstanceIRProjectionPath.new(buffer) }
    {
      [first, last],
      [first, middle, middle, last],
      [first, last, middle],
      [first, middle.copy_with(argument: last.argument), last],
      [first, middle.copy_with(source: first.source), last],
    }.each do |steps|
      changed = ops.dup
      edge = call.copy_with(projection: AdamasV2::ProjectNativeInstanceIRProjectionPath.new(steps))
      changed[ops.index(op).not_nil!] = AdamasV2::ProjectNativeInstanceIROperation.forge_for_spec(
        op.kind, op.result_id, op.receiver_id, nil, nil, nil, nil, op.source, call: edge)
      expect_raises(ArgumentError, /projection/) { AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, changed) }
    end
    # The final scalar argument belongs to the leaf, not its last getter.
    changed = ops.dup
    changed[ops.index(op).not_nil!] = AdamasV2::ProjectNativeInstanceIROperation.forge_for_spec(
      op.kind, op.result_id, op.receiver_id, nil, nil, nil, nil, op.source, call: call.copy_with(argument: last.argument))
    expect_raises(ArgumentError, /source argument/) { AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, changed) }
  end

  it "falls back for a long local graph cycle and follows every hop with a larger budget" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-paths/main.cr"))
    hops = 17
    source = source.sub("a.link(4).link(5).read(1)", "a" + ".link(0)" * hops + ".read(1)")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-local-path-budget") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      _, program = build_instance_program(File.realpath(scratch), "native-local-path-budget")
      facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
      ir = plan.method_irs.find! { |entry| entry.method.name == "local" }
      mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
      emitter = AdamasV2::LLVMNativeInstanceEmitter
      emitter.emit(plan, mode).should eq(emitter.emit(plan))
      cost = 64 + 2 * (hops - 2)
      proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, mode,
        max_escape_operations: cost, max_field_operations: cost)
      proof.scalarized?(ir).should be_true
      forwarded = proof.forwards[ir.operations[-2]]
      forwarded.receiver_id.should eq(ir.allocations[2].result_id)
      step = ir.operations.select { |op| op.scalar_call.try(&.target.method.name.==("step")) }.last
      write = proof.forwards[step].leaf.operations.find!(&.kind.field_write?)
      assert_native_field_write(forwarded.source_for(forwarded.leaf.operations.first), step, write)
    end
  end

  it "follows current allocation identities through cycles, shared children and relinking at the exact proof budget" do
    project = File.realpath(File.join(__DIR__, "fixtures/instance-bridge-local-graphs"))
    _, program = build_instance_program(project, "native-local-graph")
    facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
    plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
    ir = plan.method_irs.find! { |entry| entry.method.name == "local" }
    allocations = ir.allocations
    allocations.size.should eq(5)
    a, b, c, d = allocations.first(4).map(&.result_id.not_nil!)
    calls = ir.operations.select(&.kind.call_int32?)
    setters = calls.select(&.scalar_call.not_nil!.reference_id)
    setters.map { |op| {op.receiver_id, op.scalar_call.not_nil!.reference_id} }.should eq([
      {a, b}, {b, a}, {c, b}, {d, c}, {a, c}, {c, d},
    ])
    # Five constructors, six setter calls, three checked projections, two
    # updates and the return. Both analyses must charge the entire chain.
    cost = 5 * 3 + 6 * 3 + 3 * 6 + 2 * 6 + 1
    report = AdamasV2::ProjectNativeInstancePlacementAnalysis.query(plan,
      max_escape_operations: cost, max_field_operations: cost).first
    report.escapes.map(&.allocation).should eq(allocations.map(&.source))
    report.escapes.all?(&.escape.no_escape?).should be_true
    report.root_projection.should be_nil
    report.stack_proof_gaps.pointer_edges?.should be_true
    effects = report.field_effects
    effects.coverage_gap.should be_nil
    effects.evidence.size.should eq(cost)
    report.escape.evidence.should eq(effects.evidence)
    calls.each do |op|
      call = op.scalar_call.not_nil!
      next unless tail = call.target.reference_tail
      store = tail.store.not_nil!
      index = effects.evidence.index(op.source).not_nil!
      effects.evidence[index + 1, 2].should eq([store.source, tail.base_source])
      holder = allocations.find! { |alloc| alloc.result_id == op.receiver_id }
      effects.field_accesses.should contain(AdamasV2::ProjectNativeInstanceFieldAccess.new(
        SpecInstanceOpKind::FieldWrite, AdamasV2::ProjectNativeInstanceFieldWitness.new(
        holder.source, store.field.declaration, store.source)))
    end
    setter = setters.first.scalar_call.not_nil!.target.method.declaration
    effects.dependencies.count(setter).should eq(6)
    report.escape.dependencies.count(setter).should eq(6)

    schedule = AdamasV2::NativeInstanceOptimizationSchedule
    mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
    proof = schedule.run(plan, mode)
    proof.scalarized?(ir).should be_true
    setters.each { |op| proof.forwards.has_key?(op).should be_false }
    projected = calls.select(&.scalar_call.not_nil!.projection)
    projected.map { |op| proof.forwards[op].receiver_id }.should eq([b, b, c])
    definitions = projected.map do |op|
      forwarded = proof.forwards[op]
      forwarded.source_for(forwarded.leaf.operations.first)
    end
    definitions.first.same?(ir.operations.find! { |op| op.kind.initialize_field? && op.receiver_id == b }).should be_true
    steps = calls.select { |op| op.scalar_call.not_nil!.target.method.name == "step" }
    steps.each_with_index do |step, index|
      write = proof.forwards[step].leaf.operations.find!(&.kind.field_write?)
      assert_native_field_write(definitions[index + 1], step, write)
    end
    {schedule.run(plan, mode, max_escape_operations: cost - 1),
     schedule.run(plan, mode, max_field_operations: cost - 1)}.each do |short|
      short.scalarized?(ir).should be_false
      short.forwards.should be_empty
      ir.operations.each { |op| short.materializations_before(op).should be_empty }
    end
  end

  it "rejects a substituted strong edge, even when both objects have the right type" do
    project = File.realpath(File.join(__DIR__, "fixtures/instance-bridge-local-graphs"))
    _, program = build_instance_program(project, "native-local-graph-forgery")
    ir = program.method_irs.find! { |entry| entry.method.name == "local" }
    ops = ir.operations
    setter = ops.find! { |op| op.scalar_call.try(&.reference_id) }
    call = setter.scalar_call.not_nil!
    last = ops[-2]
    read = last.scalar_call.not_nil!
    other = ir.allocations[2].result_id
    {
      {setter, other, call},
      {setter, setter.receiver_id, call.copy_with(reference_id: other)},
      {setter, setter.receiver_id, call.copy_with(reference_id: nil)},
      {setter, setter.receiver_id, call.copy_with(argument: 1)},
      {setter, setter.receiver_id, call.copy_with(projection: read.projection)},
      {setter, setter.receiver_id, call.copy_with(target: read.target)},
      {last, last.receiver_id, read.copy_with(reference_id: other)},
    }.each do |(op, holder, edge)|
      changed = ops.dup
      changed[ops.index(op).not_nil!] = AdamasV2::ProjectNativeInstanceIROperation.forge_for_spec(
        op.kind, op.result_id, holder, nil, nil, nil, nil, op.source, call: edge)
      expect_raises(ArgumentError, /local reference store|exact constructed receiver/) do
        AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, changed)
      end
    end
  end

  it "refuses outside receivers, nonlocal references and unproven local setters" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-graphs/main.cr"))
    {
      {"a.replace(b_alias, 0)", "self.replace(b_alias, 0)", /reference store requires a fresh local receiver/},
      {"a.replace(b_alias, 0)", "a.replace(self, 0)", /reference store requires a fresh local receiver/},
      {"a.replace(b_alias, 0)", "a.replace(b, value)", /NonInt32Literal/},
      {"a.replace(b_alias, 0)", "a.link(0).replace(b, 0)", /reference store requires a fresh local receiver/},
      {"a.link(0).read(1)", "a.replace(c, 0)", /end the local allocation method/},
      {"@link = other\n    17", "17", /reference setter/},
      {"    17", "    if unused > 0\n      self.replace(other, unused &- 1)\n    else\n      17\n    end", /reference setter/},
    }.each do |original, replacement, reason|
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-local-graph-refusal") do |scratch|
        File.write(File.join(scratch, "main.cr"), source.sub(original, replacement))
        expect_raises(Exception, reason) { build_instance_program(File.realpath(scratch), "native-local-graph-refusal") }
      end
    end
  end

  it "shares a sealed setter across local graphs and an ordinary call without sharing their edges" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-graphs/main.cr"))
    extra = <<-CRYSTAL
      def second(value : ::Int32) : ::Int32
        a = ::Node.new(71)
        b = ::Node.new(value)
        alias_a = a
        alias_a.replace(b, 5)
        a.link(0).read(7)
      end
    CRYSTAL
    source = source.sub("  def local", extra + "\n  def local")
      .sub("puts(owner.local(10))", "puts(owner.replace(owner, 1))\nputs(owner.second(19))\nputs(owner.local(10))")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-local-shared-setter") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      _, program = build_instance_program(File.realpath(scratch), "native-local-shared-setter")
      facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
      plan.method_irs.count { |ir| ir.method.name == "replace" }.should eq(1)
      locals = plan.method_irs.select(&.allocation)
      locals.size.should eq(2)
      mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
      proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, mode)
      locals.each do |ir|
        proof.scalarized?(ir).should be_true
        target = ir.method.name == "second" ? 1 : 2
        proof.forwards[ir.operations[-2]].receiver_id.should eq(ir.allocations[target].result_id)
      end
    end
  end

  it "rejects mismatched mixed call operands and unproven local reference edges" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-mixed-locals/main.cr"))
    {
      {"other.local(payload, 13)", "other.local(owner, 13)", /InvalidInstanceReferenceArgument/},
      {"other.local(payload, 13)", "other.local(payload, payload)", /NonInt32Literal/},
      {"::Mixed.new(99, link)", "::Mixed.new(99, item)", /UnsupportedMethodConstruction/},
    }.each do |original, replacement, reason|
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-mixed-refusal") do |scratch|
        File.write(File.join(scratch, "main.cr"), source.sub(original, replacement))
        expect_raises(Exception, reason) { build_instance_program(File.realpath(scratch), "native-mixed-refusal") }
      end
    end
  end

  it "materializes initializer-only objects and nested joins with no later scalar read" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-sroa-joins") do |scratch|
      File.write(File.join(scratch, "main.cr"), <<-CRYSTAL)
        class Triple
          def initialize(@a : ::Int32, @b : ::Int32, @c : ::Int32)
          end

          def local(value : ::Int32) : ::Int32
            unused = ::Triple.new(71, value, 89)
            obj = ::Triple.new(31, value, 47)
            obj.mix(3)
          end

          def mix(delta : ::Int32) : ::Int32
            if @a > delta
              if delta > 0
                @b = @b + delta
              else
                @c = @b &- delta
              end
            else
              @b = delta
            end
            @a
          end
        end

        owner = Triple.new(5, 11, 17)
        puts(owner.local(13))
        puts(owner.mix(2))
        CRYSTAL
      _, program = build_instance_program(File.realpath(scratch), "native-sroa-joins")
      facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
      caller = plan.method_irs.find!(&.method.name.==("local"))
      ops = caller.operations
      call, returned = ops[-2], ops[-1]
      mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
      scalar = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, mode)
      scalar.scalarized?(caller).should be_true
      initial = scalar.materializations_before(caller.allocations.last)
      initial.map(&.source).should eq(ops[1..3])
      final = scalar.materializations_before(returned)
      final.map(&.field.index).should eq([0, 1, 2])
      final[0].source.should eq(ops[5])
      forward = scalar.forwards[call]
      inner_end, outer_end = forward.leaf.operations.select(&.kind.field_end?)
      writes = forward.leaf.operations.select(&.kind.field_write?)
      writes.any? { |op| forward.store_required?(op) }.should be_false
      outer_b = final[1].source.as(AdamasV2::NativeInstanceFieldMerge)
      outer_c = final[2].source.as(AdamasV2::NativeInstanceFieldMerge)
      inner_b = outer_b.then_source.as(AdamasV2::NativeInstanceFieldMerge)
      inner_c = outer_c.then_source.as(AdamasV2::NativeInstanceFieldMerge)
      forward.merges_at(inner_end).should eq([inner_b, inner_c])
      forward.merges_at(outer_end).should eq([outer_b, outer_c])
      assert_native_field_write(inner_b.then_source, call, writes[0])
      inner_b.else_source.should eq(ops[6])
      assert_native_field_write(outer_b.else_source, call, writes[2])
      inner_c.then_source.should eq(ops[7])
      assert_native_field_write(inner_c.else_source, call, writes[1])
      outer_c.else_source.should eq(ops[7])

      emitter = AdamasV2::LLVMNativeInstanceEmitter
      emitter.emit(plan, AdamasV2::NativeInstanceOptimizationMode::ElideLocalStores).should_not contain("phi i32")
      ir = emitter.emit(plan, mode)
      ir.scan("phi i32").size.should eq(4)
      ir.scan(/store i32 .*ptr %constructor_field_method_/).size.should eq(6)
      ir.split(" = call ptr @GC_malloc(")[1].should contain("store i32 89, ptr %constructor_field_method_")
      ir.rindex("phi i32").not_nil!.should be < ir.index("store i32 31, ptr %constructor_field_method_").not_nil!
    end
  end

  it "keeps ordinary calls beyond the forwarding budget even when every store repeats" do
    facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
    template = File.read(File.expand_path("fixtures/instance-bridge-field-sequence/main.cr", __DIR__))
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-field-budget") do |scratch|
      # Four caller operations plus the writes, final read and return.
      {58, 59}.each do |count|
        body = "    @value = delta\n" * count + "    @value\n"
        source = template.sub(/    @value \+ delta\n.*?    @value &- delta\n/m, body)
        # Discover the shared leaf before lowering the allocating caller.
        source = source.sub("puts(owner.local(13))", "puts(owner.bump(2))")
        File.write(File.join(scratch, "main.cr"), source)
        _, program = build_instance_program(File.realpath(scratch), "native-instance-store-limit-#{count}")
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
        leaf = plan.method_irs.find!(&.method.name.==("bump"))
        leaf.operations.count(&.kind.field_write?).should eq(count)
        emitter = AdamasV2::LLVMNativeInstanceEmitter
        direct = emitter.emit(plan)
        optimized = emitter.emit(plan, AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields)
        reduced = emitter.emit(plan, AdamasV2::NativeInstanceOptimizationMode::ElideLocalStores)
        scalar = emitter.emit(plan, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
        if count == 58
          optimized.should_not eq(direct)
          store = /  store i32 3, ptr %constructor_field_method_\d+_0, align 4\n/
          optimized.scan(store).size.should eq(count)
          line = optimized.match(store).not_nil![0]
          reduced.should eq(optimized.sub(line * count, line))
          reduced.scan(store).size.should eq(1)
          scalar.scan(store).size.should eq(1)
          scalar.scan(/store i32 .*ptr %constructor_field_method_/).size.should eq(1)
        else
          optimized.should eq(direct)
          reduced.should eq(direct)
          scalar.should eq(direct)
        end
      end
    end
  end

  it "records ordered field accesses and preserves budget boundaries for scalar leaf writes" do
    project = File.realpath(File.expand_path("fixtures/instance-bridge-field-sequence", __DIR__))
    _, program = build_instance_program(project, "native-instance-field-sequence-effects")
    caller = program.invocations.find! { |call| call.method_ir.method.name == "local" }.method_ir
    call = caller.operations.find!(&.kind.call_int32?)
    leaf = call.scalar_call.not_nil!.target
    accesses = leaf.operations.select { |op| op.kind.field_read? || op.kind.field_write? }
    accesses.map(&.kind).should eq([
      SpecInstanceOpKind::FieldRead, SpecInstanceOpKind::FieldRead, SpecInstanceOpKind::FieldWrite,
      SpecInstanceOpKind::FieldRead, SpecInstanceOpKind::FieldWrite,
      SpecInstanceOpKind::FieldRead,
    ])
    analysis = AdamasV2::ProjectNativeInstanceTaintAnalysis
    full = analysis.query(caller, max_operations: 64)
    full.coverage_gap.should be_nil
    full.field_accesses.map(&.kind).should eq([SpecInstanceOpKind::InitializeField] + accesses.map(&.kind))
    full.field_accesses.map(&.witness.source).should eq([caller.field_initialization.not_nil!.source] + accesses.map(&.source))
    full.field_accesses.map(&.witness.receiver_origin).uniq.should eq([caller.allocation.not_nil!.source])
    full.field_accesses.clear
    full.field_accesses.size.should eq(7)
    last_read = accesses.last
    cutoff = full.evidence.index!(last_read.source) + 1
    partial = analysis.query(caller, max_operations: cutoff)
    partial.coverage_gap.should eq(AdamasV2::ProjectNativeInstanceTaintGap::BudgetExhausted)
    partial.field_accesses.should eq(full.field_accesses)
    partial.field_read_state.should eq(AdamasV2::ProjectNativeInstanceEffectState::KnownPresent)
    escape = AdamasV2::ProjectNativeInstanceEscapeAnalysis
    fact = escape.query(caller, max_operations: 64)
    fact.escape.should eq(AdamasV2::ProjectNativeInstanceEscape::NoEscape)
    short = escape.query(caller, max_operations: fact.evidence.size - 1)
    short.unknown_reason.should eq(AdamasV2::ProjectNativeInstanceEscapeUnknown::BudgetExhausted)
    short.evidence.should eq(fact.evidence.first(fact.evidence.size - 1))
  end
end

describe "local receiver alias IR seal" do
  it "replays alias bindings instead of trusting a normalized receiver id" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-alias-seal") do |scratch|
      File.write(File.join(scratch, "main.cr"), <<-CRYSTAL)
        class Counter
          def initialize(@value : ::Int32, @other : ::Int32)
          end

          def good(value : ::Int32) : ::Int32
            obj = ::Counter.new(value, 40)
            copy = obj
            copy.step(3)
          end

          def bad(value : ::Int32) : ::Int32
            obj = ::Counter.new(value, 40)
            copy = self
            copy.step(3)
          end

          def step(delta : ::Int32) : ::Int32
            @value = @value &+ delta
            @other
          end
        end

        owner = Counter.new(7, 40)
        puts(owner.good(7))
        CRYSTAL
      origins = AdamasV2::SpecSupport::NativeInstanceProgram.capture_instance_program_origins(File.realpath(scratch), "native-instance-alias-seal")
      built = AdamasV2::ProjectNativeInstanceInventory.build(origins, AdamasV2::SpecSupport::NativeInstanceProgram.instance_program_budget)
      inventory = built.as(AdamasV2::ProjectNativeInstanceInventoryBuilt).inventory
      bindings = AdamasV2::ProjectNativeCoreBindingSet.build(
        AdamasV2::SpecSupport::NativeInstanceBridge.pinned_environment, inventory
      ).as(AdamasV2::ProjectNativeCoreBindingsBuilt).bindings
      owner = inventory.class_for_path(["Counter"]).not_nil!.type_key
      good = inventory.resolve_method(owner, "good", 1).not_nil!
      bad = inventory.resolve_method(owner, "bad", 1).not_nil!
      lowerer = AdamasV2::ProjectNativeInstanceMethodLowerer
      ir = lowerer.lower(inventory, good, bindings).as(AdamasV2::ProjectNativeInstanceIRBuilt).ir
      lowerer.lower(inventory, bad, bindings).should be_a(AdamasV2::ProjectNativeInstanceIRRejected)
      ops = ir.operations
      ops.map(&.kind.to_s).should eq(["Allocate", "InitializeField", "InitializeField", "CallInt32", "ReturnValue"])
      ops[3].receiver_id.should eq(2)
      seal = AdamasV2::ProjectNativeInstanceMethodIR
      seal.issue_for_spec(inventory, good, ops).operations.should eq(ops)

      # Rebind every source-bearing operation to the sibling method. The
      # normalized operands are plausible, but its copy names self, not obj.
      bridge = inventory.bridge
      origin = bridge.source_origins.origin_for(bad.body.source_ref.unit_key).not_nil!
      body = bridge.hir_snapshot.resolve(bad.body)
      expression = origin.tree.resolve(body.children.first)
      expression = origin.tree.resolve(expression.children.first) if expression.kind.expressions? && expression.children.size == 1
      statements = expression.children.map { |ref| origin.tree.resolve(ref) }
      statements.size.should eq(3)
      constructor = origin.tree.resolve(statements.first.children.last)
      call = statements.last
      constructor_source = bridge.to_hir(origin.ref(constructor.ref))
      call_source = bridge.to_hir(origin.ref(call.ref))
      forge = AdamasV2::ProjectNativeInstanceIROperation
      forged = ops.dup
      forged[0] = forge.forge_for_spec(ops[0].kind, 2, nil, nil, nil, nil, nil, constructor_source)
      forged[3] = forge.forge_for_spec(ops[3].kind, 3, 2, nil, nil, nil, nil, call_source, call: ops[3].scalar_call)
      forged[4] = forge.forge_for_spec(ops[4].kind, nil, nil, 3, nil, nil, nil, call_source)
      expect_raises(ArgumentError, "invalid local allocation alias") { seal.issue_for_spec(inventory, bad, forged) }
    end
  end
end

private def invocation_identity_source : String
  File.read(File.join(__DIR__, "fixtures", "instance-bridge-invocation-identity", "main.cr"))
end

describe "invocation-specific returned allocations" do
  it "preserves a stored result across an intervening factory call" do
    source = invocation_identity_source
      .sub("got = holder.item(0)", "extra = factory.fresh(99)\ngot = holder.item(0)")
    program = build_foreign_graph_variant(source)
    first, second, extra = program.returned_allocations
    pick = program.invocations.find! { |call| call.method_ir.method.name == "pick" }
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    flow.origin_of_result(pick, max_transfers: 64).allocation.not_nil!.same?(second).should be_true
    flow.thread_publication(second, max_operations: 5).state.known_present?.should be_true
    [first, extra].each { |outside| flow.thread_publication(outside, max_operations: 5).state.known_absent?.should be_true }
  end

  it "keeps a direct fresh capture distinct after another call to the same factory" do
    source = invocation_identity_source
      .sub("saved = got.pick(first)", "saved = second")
      .sub("factory.fresh(71)", "factory.fresh(11)")
    program = build_foreign_graph_variant(source)
    first, second = program.returned_allocations
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    origin = flow.thread_capture_origin(max_transfers: 1)
    origin.allocation.not_nil!.same?(second).should be_true
    origin.transfers.size.should eq(1)
    origin.transfers.first.call_source.should eq(second.invocation.source)
    flow.thread_publication(second, max_operations: 2).state.known_present?.should be_true
    flow.thread_publication(first, max_operations: 2).state.known_absent?.should be_true
    flow.thread_publication(second, max_operations: 1).unknown_reason.try(&.budget_exhausted?).should be_true
  end

  it "keeps repeated fresh results distinct through getters, forwarding and publication" do
    program = build_foreign_graph_variant(invocation_identity_source)
    factory, holder = program.constructions
    first, second = program.returned_allocations
    first.same?(second).should be_false
    first.logical_object_id.should_not eq(second.logical_object_id)
    program.reference_allocations.should eq([factory, holder, first, second])
    fresh = program.invocations.select(&.method_ir.method.name.==("fresh"))
    fresh.size.should eq(2)
    [first, second].zip(fresh).each do |allocation, call|
      allocation.invocation.same?(call).should be_true
      allocation.operation.same?(call.method_ir.allocation.not_nil!).should be_true
      allocation.klass.should eq(factory.klass)
    end
    item = program.invocations.find! { |call| call.method_ir.method.name == "item" }
    pick = program.invocations.find! { |call| call.method_ir.method.name == "pick" }
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    origin = flow.origin_of_result(pick, max_transfers: 64)
    origin.allocation.not_nil!.same?(second).should be_true
    store = program.invocations.find! { |call| call.method_ir.method.name == "replace" }
    origin.transfers.map(&.call_source).should eq([pick.source, item.source, store.source, fresh.last.source])
    terminal = origin.transfers.last
    terminal.result_id.should eq(fresh.last.result_id)
    terminal.return_source.should eq(fresh.last.method_ir.operations.last.source)
    terminal.argument_source.should eq(fresh.last.argument_source)
    flow.origin_of_result(fresh.first, max_transfers: 1).allocation.not_nil!.same?(first).should be_true
    (0...origin.transfers.size).each do |budget|
      partial = flow.origin_of_result(pick, max_transfers: budget)
      partial.allocation.should be_nil
      partial.unknown_reason.try(&.budget_exhausted?).should be_true
      partial.transfers.should eq(origin.transfers.first(budget))
    end
    cost = origin.transfers.size + 1
    flow.thread_publication(second, max_operations: cost).state.known_present?.should be_true
    flow.thread_publication(first, max_operations: cost).state.known_absent?.should be_true
    flow.thread_publication(second, max_operations: cost - 1).state.unknown?.should be_true
    closure = AdamasV2::ProjectNativeInstanceEscapeAnalysis.thread_publication(program, max_operations: cost)
    closure.query(second).transfers.should eq(origin.transfers)
    closure.query(first).escape.no_escape?.should be_true
    other = build_foreign_graph_variant(invocation_identity_source)
    foreign = AdamasV2::ProjectNativeInstanceEscapeAnalysis.thread_publication(other, max_operations: cost).query(second)
    foreign.escape.unknown?.should be_true
    foreign.transfers.should be_empty
    AdamasV2::ProjectNativeInstanceReferenceFlow.new(other).thread_publication(second, max_operations: cost).state.unknown?.should be_true
  end

  it "follows a fresh object stored in a foreign-published holder by identity" do
    source = File.read(File.join(FOREIGN_GRAPH_PROJECT, "main.cr"))
    method = <<-CRYSTAL
      def fresh(value : ::Int32) : ::Payload
        child = ::Payload.new(value)
        child
      end
    CRYSTAL
    source = source.sub("class Payload\n", "class Payload\n#{method}\n")
      .sub("second = Payload.new(37)", "second = first.fresh(37)")
    program = build_foreign_graph_variant(source)
    first, third, holder, other_holder, envelope, _ = program.constructions
    second = program.returned_allocations.first
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    edges, unresolved = flow.foreign_strong_edges(holder)
    unresolved.should be_false
    edges.first.retained.same?(second).should be_true
    closure = AdamasV2::ProjectNativeInstanceEscapeAnalysis.foreign_retention(program, max_operations: 3)
    fact = closure.query(second)
    fact.escape.escapes_to_foreign_slot?.should be_true
    fact.path.map(&.holder).should eq([envelope, holder])
    fact.path.last.retained.same?(second).should be_true
    [first, third, other_holder].each { |outside| closure.query(outside).escape.no_escape?.should be_true }
    partial = AdamasV2::ProjectNativeInstanceEscapeAnalysis.foreign_retention(program, max_operations: 2)
    partial.query(second).unknown_reason.try(&.budget_exhausted?).should be_true
  end
end

describe "multi-field returned factory IR seal" do
  it "uses the selected constructor's fields and call arguments for each returned identity" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-selected-factory")
    _, program = build_instance_program(fixture, "selected-factory")
    first_payload, second_payload = program.constructions
    first, second = program.returned_allocations
    ir = first.invocation.method_ir
    ir.returned_allocation_index.should eq(1)
    ir.returned_allocation.should be_nil
    ir.returned_local_allocation.should be(ir.allocations[1])
    selected_init = ir.allocation_initialization(ir.allocations[1]).not_nil!
    first.initializer.should be(selected_init.initializer.not_nil!)
    first.operation.should be(ir.allocations[1])
    second.operation.should be(ir.allocations[1])
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    {first, second}.each_with_index do |object, index|
      item, link = flow.field_retentions(object, max_operations: 1).map(&.witness.not_nil!)
      item.retained.should be(index == 0 ? first_payload : second_payload)
      item.argument_source.should eq(object.invocation.argument_source_at(1))
      link.retained.should be(object)
    end
    getters = program.invocations.select(&.direct_reference_getter?)
    origins = getters.map { |call| flow.origin_of_result(call, max_transfers: 64).allocation }
    origins.should eq([second_payload, first, second, first_payload, second_payload, first_payload])
    effects = AdamasV2::ProjectNativeInstanceTaintAnalysis.query(ir, max_operations: 9)
    effects.coverage_gap.should be_nil
    effects.field_accesses.last(3).map(&.witness.receiver_origin).uniq.should eq([ir.allocations[1].source])
  end

  it "tracks a saved getter argument through the factory and the published self cycle" do
    fixture = File.read(File.join(__DIR__, "fixtures/instance-bridge-factory-fields/main.cr"))
    program = build_foreign_graph_variant(fixture.split("first = factory.fresh", 2).first + <<-CRYSTAL)
      saved = factory.item(0)
      puts(factory.replace(second_payload, 0))
      made = factory.fresh(saved)
      snapshot = made.item(0)
      result = 0
      ::Thread.new { result = made.item(0).bump(1) }.join
      puts(result)
      CRYSTAL
    first, second, factory = program.constructions
    made = program.returned_allocations.first
    saved, _, fresh, snapshot = program.invocations
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    origin = flow.origin_of_result(snapshot, max_transfers: 3)
    origin.allocation.try(&.same?(first)).should be_true
    origin.transfers.map(&.call_source).should eq([snapshot.source, fresh.source, saved.source])
    flow.origin_of_result(snapshot, max_transfers: 2).unknown_reason.try(&.budget_exhausted?).should be_true

    item, link = flow.field_retentions(made, max_operations: 1).map(&.witness.not_nil!)
    item.retained.same?(first).should be_true
    item.argument_source.should eq(fresh.argument_source)
    link.retained.same?(made).should be_true
    link.argument_source.should_not eq(fresh.argument_source)
    flow.field_retention(made, max_operations: 1).witness.should be_nil
    flow.field_retentions(made, max_operations: 0).first.witness.should be_nil
    edges, unresolved = flow.thread_strong_edges(made)
    unresolved.should be_false
    edges.map(&.retained.logical_object_id).should eq([first.logical_object_id, made.logical_object_id])
    closure = AdamasV2::ProjectNativeInstanceEscapeAnalysis.thread_publication(program, max_operations: 3)
    closure.query(made).escape.escapes_to_thread?.should be_true
    closure.query(first).path.map(&.holder.logical_object_id).should eq([made.logical_object_id])
    [second, factory].each { |other| closure.query(other).escape.no_escape?.should be_true }
    partial = AdamasV2::ProjectNativeInstanceEscapeAnalysis.thread_publication(program, max_operations: 2)
    partial.query(first).escape.unknown?.should be_true
  end

  it "rejects receiver substitution, literal changes, and reordered or forged writes" do
    project = File.realpath(File.expand_path("fixtures/instance-bridge-factory-fields", __DIR__))
    _, program = build_instance_program(project, "native-instance-factory-fields-seal")
    ir = program.invocations.find! { |call| call.method_ir.method.name == "fresh" }.method_ir
    ops = ir.operations
    ops.map(&.kind.to_s).should eq(["Allocate", "InitializeField", "InitializeField", "InitializeField", "ReturnValue"])
    allocation, item, tag, link, returned = ops
    item.left_id.should eq(1)
    tag.initializer_scalar.should eq(17)
    link.left_id.should eq(2)
    link.receiver_id.should eq(2)
    returned.left_id.should eq(2)
    ir.returned_allocation.not_nil!.same?(allocation).should be_true
    initializer = link.initializer.not_nil!
    writes = initializer.field_writes
    effects = AdamasV2::ProjectNativeInstanceTaintAnalysis.query(ir, max_operations: 5)
    effects.coverage_gap.should be_nil
    effects.dependencies.should eq([initializer.method.declaration])
    effects.field_accesses.map(&.witness.source).should eq(writes.map(&.source))
    effects.field_accesses.map(&.witness.receiver_origin).uniq.should eq([allocation.source])
    escape = AdamasV2::ProjectNativeInstanceEscapeAnalysis
    escape.query(ir, max_operations: 5).escape.escapes_to_caller?.should be_true
    escape.query(ir, max_operations: 4).escape.unknown?.should be_true

    op = AdamasV2::ProjectNativeInstanceIROperation
    [
      op.forge_for_spec(SpecInstanceOpKind::InitializeField, nil, 2, 0, nil, link.field, nil, link.source, initializer),
      op.forge_for_spec(SpecInstanceOpKind::InitializeField, nil, 2, 1, nil, link.field, nil, link.source, initializer),
      op.forge_for_spec(SpecInstanceOpKind::InitializeField, nil, 0, 2, nil, link.field, nil, link.source, initializer),
      op.forge_for_spec(SpecInstanceOpKind::InitializeField, nil, 2, 2, nil, item.field, nil, link.source, initializer),
      op.forge_for_spec(SpecInstanceOpKind::InitializeField, nil, 2, 2, nil, link.field, nil, item.source, initializer),
      op.forge_for_spec(SpecInstanceOpKind::InitializeField, nil, 2, 2, nil, link.field, nil, link.source, initializer, literal: 17),
    ].each do |forged|
      changed = ops.dup
      changed[3] = forged
      expect_raises(ArgumentError) { AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, changed) }
    end
    [
      op.forge_for_spec(SpecInstanceOpKind::InitializeField, nil, 2, nil, nil, tag.field, nil, tag.source, initializer, literal: 18),
      op.forge_for_spec(SpecInstanceOpKind::InitializeField, nil, 2, 1, nil, tag.field, nil, tag.source, initializer),
      op.forge_for_spec(SpecInstanceOpKind::InitializeField, nil, 2, nil, nil, tag.field, nil, tag.source, initializer),
    ].each do |forged|
      changed = ops.dup
      changed[2] = forged
      expect_raises(ArgumentError) { AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, changed) }
    end
    [ops.dup.swap(1, 2), ops.dup.swap(2, 3), ops[0...3] + [returned],
     ops[0...-1] + [link, returned]].each do |changed|
      expect_raises(ArgumentError) { AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, changed) }
    end
    self_write = writes.last
    [
      AdamasV2::ProjectNativeInstanceFieldWrite.issue_for_spec(0, 1, self_write.field, self_write.source),
      AdamasV2::ProjectNativeInstanceFieldWrite.issue_for_spec(1, 0, self_write.field, self_write.source),
      AdamasV2::ProjectNativeInstanceFieldWrite.issue_for_spec(0, 0, writes.first.field, self_write.source),
      AdamasV2::ProjectNativeInstanceFieldWrite.issue_for_spec(0, 0, self_write.field, writes.first.source),
    ].each do |forged|
      changed = writes.dup
      changed[-1] = forged
      expect_raises(ArgumentError) { AdamasV2::ProjectNativeInstanceInitializerIR.issue_for_spec(initializer, changed) }
    end
  end
end

describe "multi-reference factory IR seal" do
  it "binds later operands to both the correct local and the exact argument position" do
    program = factory_arguments_program
    call = program.returned_allocations[1].invocation
    program.with_factory_operand_for_spec(call, value_index: 2, source_index: 2)
    expect_raises(ArgumentError, "receiver call differs from exact source argument") do
      program.with_factory_operand_for_spec(call, value_index: 0, source_index: 2)
    end
    expect_raises(ArgumentError, "receiver call differs from exact source call") do
      program.with_factory_operand_for_spec(call, value_index: 0, source_index: 0)
    end
  end

  it "rejects swapped same-type source arguments and wrong receivers" do
    program = factory_arguments_program
    ir = program.invocations.find! { |call| call.method_ir.method.name == "fresh" }.method_ir
    ops = ir.operations
    ops.map(&.kind.to_s).should eq(["Allocate", "InitializeField", "InitializeField", "InitializeField", "InitializeField", "InitializeField", "ReturnValue"])
    allocation, right, token, left, tag, link, returned = ops
    allocation.result_id.should eq(4)
    [right.left_id, token.left_id, left.left_id].should eq([3, 2, 1])
    tag.initializer_scalar.should eq(17)
    link.left_id.should eq(4)
    returned.left_id.should eq(4)
    initializer = right.initializer.not_nil!
    op = AdamasV2::ProjectNativeInstanceIROperation
    [
      op.forge_for_spec(SpecInstanceOpKind::InitializeField, nil, 4, 1, nil, right.field, nil, right.source, initializer),
      op.forge_for_spec(SpecInstanceOpKind::InitializeField, nil, 1, 3, nil, right.field, nil, right.source, initializer),
      op.forge_for_spec(SpecInstanceOpKind::InitializeField, nil, 4, 3, nil, left.field, nil, right.source, initializer),
      op.forge_for_spec(SpecInstanceOpKind::InitializeField, nil, 4, 3, nil, right.field, nil, left.source, initializer),
    ].each do |forged|
      changed = ops.dup
      changed[1] = forged
      expect_raises(ArgumentError) { AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, changed) }
    end
    expect_raises(ArgumentError) { AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, ops.dup.swap(1, 3)) }
  end
end

describe "repeated reference factory IR" do
  it "seals each repeated constructor argument to its source formal" do
    project = File.realpath(File.expand_path("fixtures/instance-bridge-factory-arguments", __DIR__))
    source = File.read(File.join(project, "main.cr"))
      .sub("::Holder.new(right, token, left, 17)", "::Holder.new(right, token, right, 17)")
    program = build_foreign_graph_variant(source)
    ir = program.invocations.find! { |call| call.method_ir.method.name == "fresh" }.method_ir
    ops = ir.operations
    [ops[1].left_id, ops[2].left_id, ops[3].left_id].should eq([3, 2, 3])
    right = ops[3]
    forged = AdamasV2::ProjectNativeInstanceIROperation.forge_for_spec(
      SpecInstanceOpKind::InitializeField, nil, 4, 1, nil, right.field, nil, right.source, right.initializer)
    changed = ops.dup
    changed[3] = forged
    expect_raises(ArgumentError) { AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, changed) }
  end
end

private def factory_arguments_program
  root = File.realpath(File.join(__DIR__, "fixtures", "instance-bridge-factory-arguments"))
  build_instance_program(root, "factory-arguments").last
end

describe "multi-argument fresh factory reference flow" do
  it "maps permuted constructor writes and repeated arguments to their actual origins" do
    program = factory_arguments_program
    first, token, factory, replacement = program.constructions
    child, made, duplicate = program.returned_allocations
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    calls = program.invocations.select { |call| ["left", "right", "token", "link"].includes?(call.method_ir.method.name) }
    expected = [token, first, first, replacement, child, token, made, first, first]
    calls.size.should eq(expected.size)
    calls.zip(expected).each do |call, allocation|
      flow.origin_of_result(call, max_transfers: 64).allocation.not_nil!.same?(allocation).should be_true
      flow.origin_of_result(call, max_transfers: 0).unknown_reason.try(&.budget_exhausted?).should be_true
    end
    fresh = made.invocation
    saved_left = calls[2]
    saved_right = calls[1]
    origin = flow.origin_of_result(saved_left, max_transfers: 64)
    origin.transfers.map(&.call_source).should eq([saved_left.source, fresh.source, saved_right.source])
    origin.transfers.first.field_retention.not_nil!.argument_source.should eq(fresh.argument_source_at(0))
    child_origin = flow.origin_of_result(calls[4], max_transfers: 64)
    child_origin.transfers.map(&.call_source).should eq([calls[4].source, fresh.source, child.invocation.source])
    child_origin.transfers.first.field_retention.not_nil!.argument_source.should eq(fresh.argument_source_at(2))
    (0...child_origin.transfers.size).each do |budget|
      partial = flow.origin_of_result(calls[4], max_transfers: budget)
      partial.allocation.should be_nil
      partial.unknown_reason.try(&.budget_exhausted?).should be_true
      partial.transfers.should eq(child_origin.transfers.first(budget))
    end
    made_fields = flow.field_retentions(made, max_operations: 1)
    made_fields.map { |fact| fact.witness.not_nil!.retained.logical_object_id }.should eq([child, token, first, made].map(&.logical_object_id))
    sources = made_fields.first(3).map { |fact| fact.witness.not_nil!.argument_source }
    sources.should eq([made.invocation.argument_source_at(2), made.invocation.argument_source_at(1), made.invocation.argument_source_at(0)])
    repeated = flow.field_retentions(duplicate, max_operations: 1).map(&.witness.not_nil!)
    repeated.map(&.retained.logical_object_id).should eq([first, token, first, duplicate].map(&.logical_object_id))
    # Identical objects still have two distinct argument occurrences.
    repeated[0].argument_source.should eq(duplicate.invocation.argument_source_at(2))
    repeated[2].argument_source.should eq(duplicate.invocation.argument_source_at(0))
  end

  it "keeps initializer witnesses separate from later replacements" do
    program = factory_arguments_program
    first = program.constructions.first
    replacement = program.constructions.last
    made = program.returned_allocations[1]
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    reads = program.invocations.select { |call| call.method_ir.method.name == "left" }
    made_fields = flow.field_retentions(made, max_operations: 1)
    made_fields[2].witness.not_nil!.retained.same?(first).should be_true
    flow.origin_of_result(reads[1], max_transfers: 64).allocation.not_nil!.same?(replacement).should be_true
    flow.field_retentions(made, max_operations: 0).first.unknown_reason.try(&.budget_exhausted?).should be_true
    flow.origin_of_result(made.invocation, max_transfers: 1).allocation.not_nil!.same?(made).should be_true
  end

  it "covers every initialized field in the factory's shadow analyses" do
    program = factory_arguments_program
    made = program.returned_allocations[1]
    ir = made.invocation.method_ir
    escape = AdamasV2::ProjectNativeInstanceEscapeAnalysis.query_all(ir, max_operations: 64)
    escape.size.should eq(1)
    escape.first.escape.escapes_to_caller?.should be_true
    taint = AdamasV2::ProjectNativeInstanceTaintAnalysis.query(ir, max_operations: 64)
    taint.coverage_gap.should be_nil
    taint.field_accesses.count(&.kind.initialize_field?).should eq(5)
    AdamasV2::ProjectNativeInstanceTaintAnalysis.query(ir, max_operations: 1)
      .coverage_gap.try(&.budget_exhausted?).should be_true
  end

  it "publishes only the current transitive fields of a permuted factory result" do
    source = File.read(File.join(__DIR__, "fixtures", "instance-bridge-factory-arguments", "main.cr"))
      .split("puts(saved_left.bump").first
    source += <<-CRYSTAL
    selected = made
    result = 0
    ::Thread.new { result = selected.left(0).bump(1) }.join
    puts(result)
    CRYSTAL
    program = AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("factory-arguments-thread") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      build_instance_program(scratch, "factory-arguments-thread").last
    end
    first, token, factory, replacement = program.constructions
    child, made, duplicate = program.returned_allocations
    analysis = AdamasV2::ProjectNativeInstanceEscapeAnalysis.thread_publication(program, max_operations: 64)
    [made, child, token, replacement].each { |allocation| analysis.query(allocation).escape.escapes_to_thread?.should be_true }
    [first, factory, duplicate].each { |allocation| analysis.query(allocation).escape.no_escape?.should be_true }
    short = AdamasV2::ProjectNativeInstanceEscapeAnalysis.thread_publication(program, max_operations: 0)
    short.query(child).escape.unknown?.should be_true
    short.query(child).unknown_reason.try(&.budget_exhausted?).should be_true
  end
end

private def mixed_factory_program
  root = File.realpath(File.join(__DIR__, "fixtures", "instance-bridge-factory-mixed-arguments"))
  build_instance_program(root, "factory-mixed-arguments").last
end

describe "mixed scalar and reference fresh factories" do
  it "preserves typed operand order and exact reference provenance" do
    program = mixed_factory_program
    first, second, replacement = program.constructions
    made, duplicate, ref_first, number_first = program.returned_allocations
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    call = made.invocation
    call.argument_at(1).should eq(13)
    call.argument_at(3).should eq(17)
    ops = call.method_ir.operations
    ops.map(&.kind.to_s).should eq(["Allocate", "InitializeField", "InitializeField", "InitializeField", "InitializeField", "InitializeField", "ReturnValue"])
    # Constructor self denotes the new result, not the method receiver (formal 0).
    ops.first.result_id.should eq(5)
    ops[1...6].map(&.left_id).should eq([4, 3, 2, 1, 5])
    ops[1...6].map { |op| op.field.not_nil!.name }.should eq(["tag", "right", "count", "left", "link"])
    fields = flow.field_retentions(made, max_operations: 1).map(&.witness.not_nil!)
    fields.map(&.retained.logical_object_id).should eq([second, first, made].map(&.logical_object_id))
    fields[0].argument_source.should eq(call.argument_source_at(2))
    fields[1].argument_source.should eq(call.argument_source_at(0))
    duplicate_fields = flow.field_retentions(duplicate, max_operations: 1).map(&.witness.not_nil!)
    duplicate_fields.map(&.retained.logical_object_id).should eq([first, second, duplicate].map(&.logical_object_id))
    [ref_first, number_first].each_with_index do |allocation, index|
      witnesses = flow.field_retentions(allocation, max_operations: 1).map(&.witness.not_nil!)
      expected = index == 0 ? first : second
      witnesses.first(2).map(&.retained.logical_object_id).should eq([expected, expected].map(&.logical_object_id))
      source = allocation.invocation.argument_source_at(index)
      witnesses.first(2).map(&.argument_source).should eq([source, source])
    end
    reads = program.invocations.select { |invocation| ["left", "right", "link"].includes?(invocation.method_ir.method.name) }
    expected = [first, replacement, second, made, second, first, first, second]
    reads.zip(expected).each do |read, allocation|
      flow.origin_of_result(read, max_transfers: 64).allocation.not_nil!.same?(allocation).should be_true
    end
  end

  it "rejects forged scalar sources, values, nominal receivers and typed initializer operands" do
    program = mixed_factory_program
    factory = program.constructions.last
    call = program.returned_allocations.first.invocation
    program.with_factory_operand_for_spec(call, value_index: 3, source_index: 3)
    expect_raises(ArgumentError) { program.with_factory_operand_for_spec(call, value_index: 1, source_index: 3) }
    expect_raises(ArgumentError) { program.with_factory_operand_for_spec(call, value_index: 3, source_index: 1) }
    expect_raises(ArgumentError) { program.with_factory_operand_for_spec(call, value_index: 0, source_index: 2, target_index: 2) }
    expect_raises(ArgumentError) do
      program.with_factory_operand_for_spec(call, value_index: 2, source_index: 2, target_index: 2,
        replacement: AdamasV2::ProjectNativeInstanceRootRef.new(factory.logical_object_id))
    end
    ir = call.method_ir
    ops = ir.operations
    [1, 2, 3, 4].each do |index|
      op = ops[index]
      wrong = index == 1 ? 1 : 4
      forged = AdamasV2::ProjectNativeInstanceIROperation.forge_for_spec(
        SpecInstanceOpKind::InitializeField, nil, op.receiver_id, wrong, nil, op.field, nil, op.source, op.initializer)
      changed = ops.dup
      changed[index] = forged
      expect_raises(ArgumentError) { AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, changed) }
    end
    expect_raises(ArgumentError) { AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, ops.dup.swap(1, 2)) }
  end

  it "covers scalar and reference writes in shadow analyses" do
    program = mixed_factory_program
    program.returned_allocations.each do |made|
      ir = made.invocation.method_ir
      escape = AdamasV2::ProjectNativeInstanceEscapeAnalysis.query_all(ir, max_operations: 64)
      escape.size.should eq(1)
      escape.first.escape.escapes_to_caller?.should be_true
      taint = AdamasV2::ProjectNativeInstanceTaintAnalysis.query(ir, max_operations: 64)
      taint.coverage_gap.should be_nil
      taint.field_accesses.count(&.kind.initialize_field?).should eq(5)
    end
  end

  it "publishes current reference fields after replacement without retaining scalar values" do
    source = File.read(File.join(__DIR__, "fixtures", "instance-bridge-factory-mixed-arguments", "main.cr"))
      .split("saved = made.left", 2).first
    source += <<-CRYSTAL
    puts(made.replace(replacement, 0))
    result = 0
    ::Thread.new { result = made.left(0).bump(1) }.join
    puts(result)
    CRYSTAL
    program = AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("factory-mixed-thread") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      build_instance_program(scratch, "factory-mixed-thread").last
    end
    first, second, replacement, factory = program.constructions
    made, duplicate, ref_first, number_first = program.returned_allocations
    analysis = AdamasV2::ProjectNativeInstanceEscapeAnalysis.thread_publication(program, max_operations: 64)
    [made, second, replacement].each { |allocation| analysis.query(allocation).escape.escapes_to_thread?.should be_true }
    [first, factory, duplicate, ref_first, number_first].each { |allocation| analysis.query(allocation).escape.no_escape?.should be_true }
  end
end

private def inline_reference_factory_program
  root = File.realpath(File.join(__DIR__, "fixtures", "instance-bridge-factory-inline-references"))
  build_instance_program(root, "factory-inline-references").last
end

describe "inline reference fresh factory arguments" do
  it "captures each reference at its evaluation point with distinct transfer and field witnesses" do
    program = inline_reference_factory_program
    first, second, replacement, factory = program.constructions
    created, made, sibling_left, sibling_right, siblings = program.returned_allocations
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    call = made.invocation
    left_read = program.invocations.find { |inv| inv.method_ir.method.name == "left" }.not_nil!
    mutation = program.invocations.find { |inv| inv.method_ir.method.name == "replace" }.not_nil!
    current = program.invocations.select { |inv| inv.method_ir.method.name == "left" }.last
    instructions = program.instructions
    [left_read, mutation, created.invocation, call, sibling_left.invocation, sibling_right.invocation, siblings.invocation]
      .each_cons_pair { |a, b| instructions.index!(a).should be < instructions.index!(b) }
    call.argument_at(0).should eq(AdamasV2::ProjectNativeInstanceResultRef.new(left_read.result_id))
    call.argument_at(1).should eq(AdamasV2::ProjectNativeInstanceScalarRef.new(mutation.result_id))
    call.argument_at(2).should eq(AdamasV2::ProjectNativeInstanceResultRef.new(created.invocation.result_id))
    flow.origin_of_result(left_read, max_transfers: 64).allocation.not_nil!.same?(first).should be_true
    flow.origin_of_result(current, max_transfers: 64).allocation.not_nil!.same?(replacement).should be_true
    fields = flow.field_retentions(made, max_operations: 1).map(&.witness.not_nil!)
    fields.map(&.retained.logical_object_id).should eq([first, created].map(&.logical_object_id))
    fields.map(&.argument_source).should eq([call.argument_source_at(0), call.argument_source_at(2)])
    sibling_fields = flow.field_retentions(siblings, max_operations: 1).map(&.witness.not_nil!)
    sibling_fields.map(&.retained.logical_object_id).should eq([sibling_left, sibling_right].map(&.logical_object_id))
    sibling_fields.map(&.argument_source).should eq([siblings.invocation.argument_source_at(0), siblings.invocation.argument_source_at(2)])
    reads = program.invocations.select { |inv| ["left", "right"].includes?(inv.method_ir.method.name) }
    saved_left, saved_right = reads[1], reads[2]
    left_origin = flow.origin_of_result(saved_left, max_transfers: 64)
    right_origin = flow.origin_of_result(saved_right, max_transfers: 64)
    left_origin.allocation.not_nil!.same?(first).should be_true
    right_origin.allocation.not_nil!.same?(created).should be_true
    left_origin.transfers.map(&.call_source).should eq([saved_left.source, call.source, left_read.source])
    right_origin.transfers.map(&.call_source).should eq([saved_right.source, call.source, created.invocation.source])
    [left_origin, right_origin].each_with_index do |origin, index|
      read = index == 0 ? saved_left : saved_right
      (0...origin.transfers.size).each do |budget|
        partial = flow.origin_of_result(read, max_transfers: budget)
        partial.allocation.should be_nil
        partial.unknown_reason.try(&.budget_exhausted?).should be_true
        partial.transfers.should eq(origin.transfers.first(budget))
      end
    end
    flow.field_retentions(factory, max_operations: 1).map { |fact| fact.witness.not_nil!.retained.logical_object_id }
      .should eq([first, second].map(&.logical_object_id))
  end

  it "rejects stale and forged reference operands even for same-typed results" do
    program = inline_reference_factory_program
    created, made, sibling_left, sibling_right, siblings = program.returned_allocations
    call = made.invocation
    program.with_factory_operand_for_spec(call, value_index: 0, source_index: 0, target_index: 0)
    expect_raises(ArgumentError) { program.with_factory_operand_for_spec(call, value_index: 2, source_index: 0, target_index: 0) }
    expect_raises(ArgumentError) { program.with_factory_operand_for_spec(call, value_index: 0, source_index: 2, target_index: 0) }
    expect_raises(ArgumentError) do
      program.with_factory_operand_for_spec(call, value_index: 0, source_index: 0, target_index: 0,
        replacement: AdamasV2::ProjectNativeInstanceResultRef.new(sibling_left.invocation.result_id))
    end
    sibling_call = siblings.invocation
    # This older create result satisfies both type and SSA order. Only the
    # exact argument occurrence distinguishes it from the first sibling.
    expect_raises(ArgumentError, "receiver call differs from exact source argument") do
      program.with_factory_operand_for_spec(sibling_call, value_index: 0, source_index: 0, target_index: 0,
        replacement: AdamasV2::ProjectNativeInstanceResultRef.new(created.invocation.result_id))
    end
    expect_raises(ArgumentError) { program.with_factory_operand_for_spec(sibling_call, value_index: 2, source_index: 0, target_index: 0) }
  end

  it "publishes the captured field values through the returned holder across the thread boundary" do
    source = File.read(File.join(__DIR__, "fixtures", "instance-bridge-factory-inline-references", "main.cr"))
      .split("saved = made.left", 2).first
    source += <<-CRYSTAL
    result = 0
    ::Thread.new { result = made.left(0).bump(1) }.join
    puts(result)
    CRYSTAL
    program = AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("inline-reference-thread") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      build_instance_program(scratch, "inline-reference-thread").last
    end
    first, second, replacement, factory = program.constructions
    created, made, sibling_left, sibling_right, siblings = program.returned_allocations
    analysis = AdamasV2::ProjectNativeInstanceEscapeAnalysis.thread_publication(program, max_operations: 64)
    [first, created, made].each { |allocation| analysis.query(allocation).escape.escapes_to_thread?.should be_true }
    [second, replacement, factory, sibling_left, sibling_right, siblings].each do |allocation|
      analysis.query(allocation).escape.no_escape?.should be_true
    end
    short = AdamasV2::ProjectNativeInstanceEscapeAnalysis.thread_publication(program, max_operations: 0)
    short.query(created).escape.unknown?.should be_true
    short.query(created).unknown_reason.try(&.budget_exhausted?).should be_true
  end
end

private def chained_receiver_program
  root = File.realpath(File.join(__DIR__, "fixtures", "instance-bridge-chained-receivers"))
  build_instance_program(root, "chained-receivers").last
end

describe "chained local receiver provenance" do
  it "links each receiver to its exact earlier source occurrence in evaluation order" do
    program = chained_receiver_program
    calls = program.invocations
    calls.map(&.method_ir.method.name).should eq(%w(item replace fresh item item mark create fresh mark create fresh item value value value fresh tag fresh item value value))
    {3 => 2, 6 => 4, 10 => 7, 16 => 15, 18 => 17, 19 => 18}.each do |consumer, producer|
      calls[consumer].receiver.should eq(AdamasV2::ProjectNativeInstanceResultRef.new(calls[producer].result_id))
      program.instructions.index!(calls[producer]).should be < program.instructions.index!(calls[consumer])
    end
    # The receiver of fresh is evaluated before the nested argument's effects.
    [7, 8, 9, 10].each_cons_pair do |a, b|
      program.instructions.index!(calls[a]).should be < program.instructions.index!(calls[b])
    end
    calls[10].argument.should eq(AdamasV2::ProjectNativeInstanceResultRef.new(calls[9].result_id))

    first, second, _, _ = program.constructions
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    flow.origin_of_receiver(calls[6], max_transfers: 64).allocation.not_nil!.same?(second).should be_true
    flow.origin_of_result(calls[3], max_transfers: 64).allocation.not_nil!.same?(first).should be_true
    created = program.returned_allocations.find! { |allocation| allocation.invocation.same?(calls[9]) }
    origin = flow.origin_of_result(calls[11], max_transfers: 64)
    origin.allocation.not_nil!.same?(created).should be_true
    origin.transfers.map(&.call_source).should contain(calls[9].source)
    origin.transfers.map(&.call_source).should contain(calls[10].source)
    (0...origin.transfers.size).each do |budget|
      partial = flow.origin_of_result(calls[11], max_transfers: budget)
      partial.allocation.should be_nil
      partial.unknown_reason.try(&.budget_exhausted?).should be_true
      partial.transfers.should eq(origin.transfers.first(budget))
    end
    flow.origin_of_result(calls[4], max_transfers: 64).allocation.not_nil!.same?(second).should be_true
  end

  it "rejects a stale same-typed receiver even when its producer precedes the call" do
    program = chained_receiver_program
    calls = program.invocations
    # Both fresh calls return Holder. The earlier result is a valid SSA value
    # and has the right type, but it belongs to a different source expression.
    forged = AdamasV2::ProjectNativeInstanceInvocation.with_receiver_for_spec(
      calls[10], AdamasV2::ProjectNativeInstanceResultRef.new(calls[2].result_id))
    instructions = program.instructions.map { |instruction| instruction.same?(calls[10]) ? forged : instruction }
    expect_raises(ArgumentError, "chained receiver differs from its exact source call") do
      program.with_instructions_for_spec(instructions)
    end
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    flow.origin_of_result(forged, max_transfers: 64).unknown_reason.should eq(AdamasV2::ProjectNativeInstanceReferenceUnknown::UnresolvedReference)
  end

  it "publishes a saved chained result without publishing its former receivers" do
    source = File.read(File.join(__DIR__, "fixtures", "instance-bridge-chained-receivers", "main.cr"))
    source += <<-CRYSTAL

    result = 0
    ::Thread.new { result = last.value(1) }.join
    puts(result)
    CRYSTAL
    program = AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("chained-publication") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      build_instance_program(scratch, "chained-publication").last
    end
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    origin = flow.thread_capture_origin(max_transfers: 64)
    captured = origin.allocation.not_nil!
    captured.as(AdamasV2::ProjectNativeInstanceReturnedAllocation).invocation.method_ir.method.name.should eq("create")
    cost = origin.transfers.size + 1
    flow.thread_publication(captured, max_operations: cost).state.known_present?.should be_true
    flow.thread_publication(captured, max_operations: cost - 1).unknown_reason.try(&.budget_exhausted?).should be_true
    program.reference_allocations.reject { |allocation| allocation.same?(captured) }.each do |outside|
      flow.thread_publication(outside, max_operations: cost).state.known_absent?.should be_true
    end
  end
end

private def forwarded_receiver_program(main = "saved = a.keep(b).pick(c.fresh(83))\nputs(saved.value(1))")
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

    def fresh(value : ::Int32) : ::Node
      made = ::Node.new(value)
      made
    end

    def value(delta : ::Int32) : ::Int32
      @value &+ delta
    end
  end

  a = Node.new(11)
  b = Node.new(37)
  c = Node.new(71)
  #{main}
  CRYSTAL
  build_foreign_graph_variant(source)
end

describe "forwarded receiver provenance" do
  it "tracks self and computed arguments through mixed receiver chains" do
    program = forwarded_receiver_program
    a, b, c = program.constructions
    keep, fresh, pick, value = program.invocations
    keep.method_ir.method.name.should eq("keep")
    fresh.method_ir.method.name.should eq("fresh")
    pick.method_ir.method.name.should eq("pick")
    value.receiver.should eq(AdamasV2::ProjectNativeInstanceResultRef.new(pick.result_id))
    pick.receiver.should eq(AdamasV2::ProjectNativeInstanceResultRef.new(keep.result_id))
    pick.argument.should eq(AdamasV2::ProjectNativeInstanceResultRef.new(fresh.result_id))
    created = program.returned_allocations.first
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    kept = flow.origin_of_result(keep, max_transfers: 8)
    kept.allocation.not_nil!.same?(a).should be_true
    kept.transfers.size.should eq(1)
    # The argument b is evaluated but is discarded by keep.
    kept.transfers.first.argument_source.should be_nil
    picked = flow.origin_of_result(pick, max_transfers: 8)
    picked.allocation.not_nil!.same?(created).should be_true
    picked.transfers.map(&.call_source).should eq([pick.source, fresh.source])
    picked.transfers.first.argument_source.should eq(pick.argument_source)
    picked.transfers.first.return_source.should eq(pick.method_ir.operations.last.source)
    flow.origin_of_receiver(value, max_transfers: 8).allocation.not_nil!.same?(created).should be_true
    [b, c].each { |decoy| picked.allocation.not_nil!.same?(decoy).should be_false }
    (0...picked.transfers.size).each do |budget|
      partial = flow.origin_of_result(pick, max_transfers: budget)
      partial.unknown_reason.try(&.budget_exhausted?).should be_true
      partial.transfers.should eq(picked.transfers.first(budget))
    end
  end

  {"keep" => 0, "pick" => 1}.each do |method, index|
    it "publishes only the fresh object selected by #{method} from two inline factories" do
      program = forwarded_receiver_program(<<-CRYSTAL)
        saved = a.fresh(11).#{method}(b.fresh(37))
        result = 0
        ::Thread.new { result = saved.value(1) }.join
        puts(result)
        CRYSTAL
      flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
      selected = program.returned_allocations[index]
      origin = flow.thread_capture_origin(max_transfers: 2)
      origin.allocation.not_nil!.same?(selected).should be_true
      origin.transfers.map(&.call_source).should eq([program.invocations.last.source, selected.invocation.source])
      flow.thread_publication(selected, max_operations: 2).unknown_reason.try(&.budget_exhausted?).should be_true
      program.reference_allocations.each do |allocation|
        fact = flow.thread_publication(allocation, max_operations: 3)
        if allocation.same?(selected)
          fact.state.known_present?.should be_true
        else
          fact.state.known_absent?.should be_true
        end
      end
    end
  end

  it "rejects a prior same-typed receiver substituted for a computed argument" do
    program = forwarded_receiver_program
    keep, fresh, pick, _ = program.invocations
    program.with_factory_operand_for_spec(pick, value_index: 0, source_index: 0)
    # keep is already available and has the same nominal type as fresh.
    expect_raises(ArgumentError, "receiver call differs from exact source argument") do
      program.with_factory_operand_for_spec(pick, value_index: 0, source_index: 0,
        replacement: AdamasV2::ProjectNativeInstanceResultRef.new(keep.result_id))
    end
  end
end

describe "forwarded receiver fixture provenance" do
  it "preserves getter and factory identities across self and argument returns" do
    root = File.realpath(File.join(__DIR__, "fixtures", "instance-bridge-forwarded-receivers"))
    program = build_instance_program(root, "forwarded-fixture").last
    first, second, _, holder = program.constructions
    calls = program.invocations
    keeps = calls.select { |call| call.method_ir.method.name == "keep" }
    picks = calls.select { |call| call.method_ir.method.name == "pick" }
    creates = calls.select { |call| call.method_ir.method.name == "create" }
    flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
    kept = flow.origin_of_result(keeps.first, max_transfers: 64)
    kept.allocation.not_nil!.same?(first).should be_true
    kept.transfers.first.argument_source.should be_nil
    kept.transfers.map(&.call_source).should_not contain(creates.first.source)
    selected = flow.origin_of_result(picks.first, max_transfers: 64)
    selected.allocation.not_nil!.same?(second).should be_true
    selected.transfers.first.argument_source.should eq(picks.first.argument_source)
    selected.transfers.map(&.call_source).should_not contain(keeps.first.source)

    # The second pick selects a getter on holder, whose field still contains
    # first when the expression is evaluated.
    selected = flow.origin_of_result(picks[1], max_transfers: 64)
    selected.allocation.not_nil!.same?(first).should be_true
    selected.transfers.first.argument_source.should eq(picks[1].argument_source)
    selected.transfers.last.field_retention.not_nil!.holder.same?(holder).should be_true
    creates.each do |call|
      created = program.returned_allocations.find! { |allocation| allocation.invocation.same?(call) }
      flow.origin_of_result(call, max_transfers: 1).allocation.not_nil!.same?(created).should be_true
    end
  end
end

class AdamasV2::ProjectNativeInstanceIRReferenceChoice
  def copy_with(*, parameter_id = @parameter_id, else_id = @else_id,
                comparison = @comparison, condition = @condition, then_call = @then_call,
                else_call = @else_call, threshold = @threshold, then_id = @then_id,
                then_choice = @then_choice, else_choice = @else_choice)
    self.class.new(parameter_id, else_id, comparison, condition, then_call, else_call,
      threshold, then_id, then_choice, else_choice)
  end
end

describe "conditional local reference paths" do
  it "keeps a guard shared by a folded setter and a later scalar selection" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-choice/main.cr"))
      .sub("    if value > 0", <<-CRYSTAL)
          if value > 0
            b.replace(b, 0)
          else
            b.replace(b_alias, 0)
          end
          if value > 0
        CRYSTAL
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("shared-link-guard") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      _, program = build_instance_program(File.realpath(scratch), "shared-link-guard")
      local = program.method_irs.find! { |entry| entry.method.name == "local" }
      local.operations.count { |op| op.scalar_call.try(&.choice) }.should eq(2)
      facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
      mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
      llvm = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode)
      conditions = llvm.scan(/(%link_condition_\d+) = icmp sgt i32 %argument, 0\n/)
      conditions.size.should eq(1)
      setter = plan.method_irs.find! { |entry| entry.method.name == "replace" }
      first_store = llvm.index("call i32 @#{plan.method_symbol(setter)}(").not_nil!
      conditions.first.begin.should be < first_store
      llvm.should match(/select i1 #{conditions.first[1]}, i32 /)
    end
  end

  it "covers both conditional local origins and selects their latest definitions at the exact budget" do
    project = File.realpath(File.join(__DIR__, "fixtures/instance-bridge-local-choice"))
    _, program = build_instance_program(project, "local-choice-proof")
    facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
    plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
    ir = plan.method_irs.find! { |entry| entry.method.name == "local" }
    a, b, c = ir.allocations.first(3)
    relink, update_b, update_c, projected = ir.operations.select(&.kind.call_int32?)
    call = relink.scalar_call.not_nil!
    choice = call.choice.not_nil!
    {relink.receiver_id, call.reference_id, choice.else_id}.should eq({a.result_id, b.result_id, c.result_id})
    # Four constructors, one conditional (guard and two setter bodies),
    # two updates, one call with two getter/leaf traces and the return.
    cost = 4 * 3 + (1 + 1 + 2 * 3) + 2 * 6 + (1 + 2 * (2 + 3)) + 1
    report = AdamasV2::ProjectNativeInstancePlacementAnalysis.query(plan,
      max_escape_operations: cost, max_field_operations: cost).first
    report.escapes.size.should eq(4)
    report.escapes.all?(&.escape.no_escape?).should be_true
    report.root_projection.should be_nil
    report.stack_proof_gaps.pointer_edges?.should be_true
    effects = report.field_effects
    effects.coverage_gap.should be_nil
    effects.evidence.size.should eq(cost)
    report.escape.evidence.should eq(effects.evidence)
    effects.evidence[9, 8].should eq([relink.source, choice.condition, choice.then_call,
                                      call.target.local_reference_setter.not_nil!.source, call.target.reference_tail.not_nil!.base_source,
                                      choice.else_call, call.target.local_reference_setter.not_nil!.source, call.target.reference_tail.not_nil!.base_source])
    effects.field_accesses.last(4).map(&.witness.receiver_origin).should eq([a.source, b.source, a.source, c.source])
    # A budget cut after a store must retain that witness even when the
    # rest of the setter or the opposite arm has not been visited yet.
    {12 => 0, 13 => 1, 14 => 1, 15 => 1, 16 => 2, 17 => 2}.each do |limit, writes|
      partial = AdamasV2::ProjectNativeInstanceTaintAnalysis.query(ir, max_operations: limit)
      partial.evidence.should eq(effects.evidence.first(limit))
      partial.coverage_gap.should eq(AdamasV2::ProjectNativeInstanceTaintGap::BudgetExhausted)
      partial.field_accesses.count(&.kind.field_write?).should eq(writes)
    end
    schedule = AdamasV2::NativeInstanceOptimizationSchedule
    mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
    proof = schedule.run(plan, mode, max_escape_operations: cost, max_field_operations: cost)
    proof.scalarized?(ir).should be_true
    forwarded = proof.forwards[projected]
    selection = forwarded.selections.first
    selection.guard.should eq(choice)
    selection.high.as(AdamasV2::NativeInstanceFieldDefinition).receiver_id.should eq(b.result_id)
    alternative = selection.low.as(AdamasV2::NativeInstanceFieldDefinition)
    {forwarded.receiver_id, alternative.receiver_id}.should eq({b.result_id, c.result_id})
    read = forwarded.leaf.projected_scalar_read.not_nil!
    write = proof.forwards[update_b].leaf.operations.find!(&.kind.field_write?)
    assert_native_field_write(forwarded.source_for(read), update_b, write)
    assert_native_field_write(alternative.source, update_c, write)
    {14, cost - 3, cost - 1}.each do |limit|
      {schedule.run(plan, mode, max_escape_operations: limit),
       schedule.run(plan, mode, max_field_operations: limit)}.each do |short|
        short.scalarized?(ir).should be_false
        short.forwards.should be_empty
        ir.operations.each { |op| short.materializations_before(op).should be_empty }
      end
    end
  end

  it "keeps conditional local paths correlated across cycles, rewrites and later allocations" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-choice/main.cr"))
    facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
    {
      {"b.replace(c, 0)\n    c.replace(b, 0)", "a.link(0).link(1)", 2, 1},
      {"b.replace(a, 0)\n    c.replace(a, 0)", "a.link(0).link(1).link(2)", 1, 2},
      {"a.replace(c_alias, 0)", "a.link(0)", 2, nil},
      {"b.replace(c, 0)", "barrier.link(0)", 3, nil},
    }.each do |(rewire, path, first, second)|
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("local-choice-path") do |scratch|
        File.write(File.join(scratch, "main.cr"), source.sub("    barrier =", "    #{rewire}\n    barrier =")
          .sub("a.link(0).read(1)", "#{path}.read(1)"))
        _, program = build_instance_program(File.realpath(scratch), "local-choice-path")
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
        ir = plan.method_irs.find! { |entry| entry.method.name == "local" }
        mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
        proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, mode)
        proof.scalarized?(ir).should be_true, path
        forwarded = proof.forwards[ir.operations[-2]]
        forwarded.receiver_id.should eq(ir.allocations[first].result_id)
        alternative = forwarded.selections.first?.try(&.low.as(AdamasV2::NativeInstanceFieldDefinition))
        alternative.try(&.receiver_id).should eq(second.try { |index| ir.allocations[index].result_id })
        llvm = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode)
        llvm.scan(/= select i1 %link_condition_\d+, i32 /).size.should eq(second ? 1 : 0)
      end
    end
  end

  it "retains direct emission for conditional local paths beyond the shared proof limit" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-choice/main.cr"))
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("local-choice-limit") do |scratch|
      path = "a" + ".link(0)" * 7 + ".read(1)"
      File.write(File.join(scratch, "main.cr"), source.sub("a.link(0).read(1)", path))
      _, program = build_instance_program(File.realpath(scratch), "local-choice-limit")
      facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
      ir = plan.method_irs.find! { |entry| entry.method.name == "local" }
      mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
      emitter = AdamasV2::LLVMNativeInstanceEmitter
      emitter.emit(plan, mode).should eq(emitter.emit(plan))
      proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, mode,
        max_escape_operations: 68, max_field_operations: 68)
      proof.scalarized?(ir).should be_true
    end
  end

  it "rejects forged conditional local guard, operands, arm identities and stray choices" do
    project = File.realpath(File.join(__DIR__, "fixtures/instance-bridge-local-choice"))
    _, program = build_instance_program(project, "local-choice-seal")
    ir = program.method_irs.find! { |entry| entry.method.name == "local" }
    ops = ir.operations
    relink, step = ops.select(&.kind.call_int32?).first(2)
    call = relink.scalar_call.not_nil!
    choice = call.choice.not_nil!
    {
      {relink, call.copy_with(choice: nil)},
      {relink, call.copy_with(choice: choice.copy_with(parameter_id: 0))},
      {relink, call.copy_with(choice: choice.copy_with(condition: relink.source))},
      {relink, call.copy_with(choice: choice.copy_with(then_call: choice.else_call))},
      {relink, call.copy_with(choice: choice.copy_with(else_call: choice.then_call))},
      {relink, call.copy_with(choice: choice.copy_with(else_id: call.reference_id.not_nil!))},
      {relink, call.copy_with(reference_id: choice.else_id)},
      {relink, call.copy_with(argument: 2)},
      {step, step.scalar_call.not_nil!.copy_with(choice: choice)},
    }.each do |(op, edge)|
      changed = ops.dup
      changed[ops.index(op).not_nil!] = AdamasV2::ProjectNativeInstanceIROperation.forge_for_spec(
        op.kind, op.result_id, op.receiver_id, nil, nil, nil, nil, op.source, call: edge)
      expect_raises(ArgumentError, /local choice|constructed receiver/) do
        AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, changed)
      end
    end
  end

  it "refuses conditional local arms that cannot share one exact strong setter" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-choice/main.cr"))
    {
      source.sub("value > 0", "value > value"),
      source.sub("value > 0", "value < 0"),
      source.sub("a.replace(c, 0)", "b.replace(c, 0)"),
      source.sub("a.replace(c, 0)", "a.replace(c, 1)"),
      source.sub("a.replace(c, 0)", "c.step(3)"),
      source.sub("a.replace(c, 0)", "b.step(3)\n      a.replace(c, 0)"),
      source.sub("    else\n      a.replace(c, 0)\n", ""),
      source.sub("a.replace(c, 0)", "if value > 7\n        a.replace(b, 1)\n      else\n        a.replace(c, 0)\n      end"),
    }.each do |variant|
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("local-choice-refusal") do |scratch|
        File.write(File.join(scratch, "main.cr"), variant)
        expect_raises(Exception, /MethodRejected:UnsupportedLocalAllocationCall/) do
          build_instance_program(File.realpath(scratch), "local-choice-refusal")
        end
      end
    end
  end
end

describe "sequential local reference choices" do
  {24, 32}.each do |count|
    it "bounds the link frontier and preserves each store for #{count} guards" do
      source = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-choice/main.cr"))
      thresholds = if count == 24
                     [5, -2, 8, 5, Int32::MIN, Int32::MAX] * 4
                   else
                     (0...count).map { |index| ((index * 13) % count) - 16 }
                   end
      stores = thresholds.map_with_index do |threshold, index|
        receiver = index.even? ? "a" : "b"
        yes = index.even? ? "b" : "c"
        no = index.even? ? "c" : "a"
        "    if value > #{threshold}\n      #{receiver}.replace(#{yes}, 0)\n    else\n      #{receiver}.replace(#{no}, 0)\n    end"
      end.join("\n")
      start = source.index("    if value > 0").not_nil!
      finish = source.index("    b_alias.step", start).not_nil!
      source = source[0, start] + stores + "\n" + source[finish..]
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("local-choice-stress") do |scratch|
        File.write(File.join(scratch, "main.cr"), source)
        _, program = build_instance_program(File.realpath(scratch), "local-choice-stress")
        facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
        ir = plan.method_irs.find! { |entry| entry.method.name == "local" }
        a, b, c = ir.allocations.first(3)
        choices = ir.operations.select { |op| !op.scalar_call.try(&.choice).nil? }
        choices.size.should eq(count)
        states = AdamasV2::ProjectNativeInstanceLinkStates.new
        choices.each do |op|
          call = op.scalar_call.not_nil!
          choice = call.choice.not_nil!
          field = call.target.local_reference_setter.not_nil!.field
          states.store(op.receiver_id.not_nil!, field, call.reference_id.not_nil!, choice)
          states.size.should be <= thresholds.uniq.size + 1
        end
        states.size.should eq(thresholds.reject { |threshold| threshold == Int32::MAX }.uniq.size + 1)
        field = choices.first.scalar_call.not_nil!.target.local_reference_setter.not_nil!.field
        # Each interval ends at a threshold or Int32::MAX. Evaluate the
        # generated source independently at those points.
        representatives = [Int32::MAX] + thresholds.reject { |threshold| threshold == Int32::MAX }.uniq.sort.reverse
        index = 0
        states.each do |links, _|
          value = representatives[index]
          expected = {a.result_id.not_nil! => a.result_id.not_nil!, b.result_id.not_nil! => b.result_id.not_nil!}
          thresholds.each_with_index do |threshold, store_index|
            if store_index.even?
              expected[a.result_id.not_nil!] = value > threshold ? b.result_id.not_nil! : c.result_id.not_nil!
            else
              expected[b.result_id.not_nil!] = value > threshold ? c.result_id.not_nil! : a.result_id.not_nil!
            end
          end
          expected.each { |receiver, child| links[{receiver, field}].should eq(child) }
          index += 1
        end
        index.should eq(representatives.size)
        full = AdamasV2::ProjectNativeInstanceTaintAnalysis.query(ir, max_operations: 4096)
        full.coverage_gap.should be_nil
        cost = 4 * 3 + count * 8 + 2 * 6 + (1 + representatives.size * 5) + 1
        full.evidence.size.should eq(cost)
        short = AdamasV2::ProjectNativeInstanceTaintAnalysis.query(ir, max_operations: cost - 1)
        short.coverage_gap.should eq(AdamasV2::ProjectNativeInstanceTaintGap::BudgetExhausted)
        short.evidence.should eq(full.evidence.first(cost - 1))
        mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
        schedule = AdamasV2::NativeInstanceOptimizationSchedule
        proof = schedule.run(plan, mode, max_escape_operations: cost, max_field_operations: cost)
        proof.scalarized?(ir).should be_true
        schedule.run(plan, mode).scalarized?(ir).should eq(count == 24)
        schedule.run(plan, mode, max_escape_operations: cost - 1, max_field_operations: cost).scalarized?(ir).should be_false
        llvm = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode)
        llvm.scan(/= icmp sgt i32 %argument, /).size.should eq(thresholds.reject { |cut| cut == Int32::MAX }.uniq.size)
        selects = /= select i1 %link_condition_\d+, ptr /
        AdamasV2::LLVMNativeInstanceEmitter.emit(plan).scan(selects).size.should eq(count)
        llvm.scan(selects).size.should eq(thresholds.count { |cut| cut < Int32::MAX })
        setter = plan.method_symbol(choices.first.scalar_call.not_nil!.target)
        llvm.scan(/call i32 @#{setter}\(/).size.should eq(count)
        # The MAX guards are all odd-indexed stores. Their false arm stores a in b.
        llvm.scan(/call i32 @#{setter}\(ptr %value_#{b.result_id}, ptr %value_#{a.result_id}, i32 0\)/).size.should eq(thresholds.count(Int32::MAX))
      end
    end
  end

  it "rejects changes to nested guards and unreachable source arms" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-branches/main.cr"))
      .gsub("value > 20", "value > 2147483647")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("nested-choice-seal") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      _, program = build_instance_program(File.realpath(scratch), "nested-choice-seal")
      ir = program.method_irs.find! { |entry| entry.method.name == "local" }
      op = ir.operations.find! { |entry| !entry.scalar_call.try(&.choice).nil? }
      call = op.scalar_call.not_nil!
      root = call.choice.not_nil!
      nested = root.then_choice.not_nil!
      wrong_target = program.method_irs.find! { |entry| entry.method.name == "step" }
      changed_target = ir.operations.dup
      changed_target[changed_target.index(op).not_nil!] = AdamasV2::ProjectNativeInstanceIROperation.forge_for_spec(
        op.kind, op.result_id, op.receiver_id, nil, nil, nil, nil, op.source,
        call: call.copy_with(target: wrong_target))
      expect_raises(ArgumentError) do
        AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, changed_target)
      end
      {
        root.copy_with(then_choice: nested.copy_with(threshold: 0)),
        root.copy_with(then_choice: nested.copy_with(then_call: nested.else_call)),
        root.copy_with(then_choice: nil),
        root.copy_with(then_choice: nested.copy_with(then_id: nested.else_id)),
      }.each do |forged|
        changed = ir.operations.dup
        changed[changed.index(op).not_nil!] = AdamasV2::ProjectNativeInstanceIROperation.forge_for_spec(
          op.kind, op.result_id, op.receiver_id, nil, nil, nil, nil, op.source, call: call.copy_with(choice: forged))
        expect_raises(ArgumentError) do
          AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, changed)
        end
      end
    end
  end

  it "rejects a different setter even in an unreachable nested source arm" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-branches/main.cr"))
      .gsub("value > 20", "value > 2147483647")
      .sub("c.replace(b, 0)", "c.step(0)")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("unreachable-choice-target") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      expect_raises(Exception, /MethodRejected:UnsupportedLocalAllocationCall/) do
        build_instance_program(File.realpath(scratch), "unreachable-choice-target")
      end
    end
  end
end

describe "multiple local link proofs" do
  it "tracks correlated leaf definitions and rejects incomplete nested evidence" do
    project = File.realpath(File.join(__DIR__, "fixtures/instance-bridge-local-branches"))
    _, program = build_instance_program(project, "local-branches-proof")
    facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
    plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
    ir = plan.method_irs.find! { |entry| entry.method.name == "local" }
    a, b, c, d, e = ir.allocations.first(5)
    first, _, _, update_b, update_e, projected = ir.operations.select(&.kind.call_int32?)
    # Six constructors, seven guards and ten setter leaves in three trees,
    # two updates, one two-hop read in each of four intervals, then return.
    cost = 6 * 3 + (7 * 2 + 10 * 3) + 2 * 6 + (1 + 4 * (4 + 3)) + 1
    report = AdamasV2::ProjectNativeInstancePlacementAnalysis.query(plan,
      max_escape_operations: cost, max_field_operations: cost).first
    report.escapes.size.should eq(6)
    report.escapes.all?(&.escape.no_escape?).should be_true
    report.root_projection.should be_nil
    report.stack_proof_gaps.pointer_edges?.should be_true
    effects = report.field_effects
    effects.coverage_gap.should be_nil
    effects.evidence.size.should eq(cost)
    report.escape.evidence.should eq(effects.evidence)
    # In descending intervals the two edges must come from the same map.
    reads = effects.field_accesses.last(12).map(&.witness.receiver_origin)
    reads.should eq([a, c, b, a, d, e, a, c, b, a, d, e].map(&.source))
    choice = first.scalar_call.not_nil!.choice.not_nil!
    nested = choice.then_choice.not_nil!
    effects.evidence[15, 5].should eq([first.source, choice.condition, choice.then_call,
                                       nested.condition, nested.then_call])
    {20 => 0, 21 => 1, 24 => 2, 33 => 4}.each do |limit, writes|
      partial = AdamasV2::ProjectNativeInstanceTaintAnalysis.query(ir, max_operations: limit)
      partial.evidence.should eq(effects.evidence.first(limit))
      partial.coverage_gap.should eq(AdamasV2::ProjectNativeInstanceTaintGap::BudgetExhausted)
      partial.field_accesses.count(&.kind.field_write?).should eq(writes)
    end
    mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
    schedule = AdamasV2::NativeInstanceOptimizationSchedule
    proof = schedule.run(plan, mode, max_escape_operations: cost, max_field_operations: cost)
    proof.scalarized?(ir).should be_true
    forwarded = proof.forwards[projected]
    selections = forwarded.selections
    selections.map(&.guard.threshold).should eq([20, 10, 0])
    selections[1..].map(&.high).should eq([0, 1])
    alternatives = selections.map(&.low.as(AdamasV2::NativeInstanceFieldDefinition))
    forwarded.receiver_id.should eq(b.result_id)
    alternatives.map(&.receiver_id).should eq([e.result_id, b.result_id, e.result_id])
    read = forwarded.leaf.projected_scalar_read.not_nil!
    write = proof.forwards[update_b].leaf.operations.find!(&.kind.field_write?)
    assert_native_field_write(forwarded.source_for(read), update_b, write)
    alternatives.zip([update_e, update_b, update_e]).each do |other, update|
      assert_native_field_write(other.source, update, write)
    end
    {21, 64, cost - 1}.each do |limit|
      {schedule.run(plan, mode, max_escape_operations: limit),
       schedule.run(plan, mode, max_field_operations: limit)}.each do |short|
        short.scalarized?(ir).should be_false
        short.forwards.should be_empty
        ir.operations.each { |op| short.materializations_before(op).should be_empty }
      end
    end
  end
end

describe "range-equivalent local reference guards" do
  it "rebuilds a projected proof when a setter changes only its guard axis" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-independent/main.cr"))
    start = source.index("    a.replace(d, 0)").not_nil!
    finish = source.index("  end\nend\n\nowner", start).not_nil!
    branch = <<-CODE
    a.replace(hub, 0)
    if x > 0
      hub.replace(b, 0)
    else
      hub.replace(c, 0)
    end
    a.link(0).link(0).read(1)
    if y > 0
      hub.replace(b, 0)
    else
      hub.replace(c, 0)
    end
    a.link(0).link(0).read(2)
    CODE
    program = build_foreign_graph_variant(source[0, start] + branch + "\n" + source[finish..])
    with_scalar_policy_manifest(PARTIAL_GRAPH_PROFILE) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      ir = plan.method_irs.find! { |entry| entry.method.name == "local" }
      proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan,
        AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
      proof.scalarized?(ir).should be_true
      reads = ir.operations.select { |op| op.scalar_call.try(&.projection) && op.scalar_call.not_nil!.target.method.name == "read" }
      reads.size.should eq(2)
      first, second = reads.map { |op| proof.forwards[op] }
      first.selection_origin.try(&.result_id).should be_nil
      second.selection_origin.try(&.result_id).should be_nil
      first.selections.map(&.guard.parameter_id).should eq([1])
      second.selections.map(&.guard.parameter_id).should eq([2])
      first.selections.map(&.guard.threshold).should eq([0])
      second.selections.map(&.guard.threshold).should eq([0])
    end
  end

  it "reuses a signed projection proof only until an alias write changes its graph" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-independent/main.cr"))
    start = source.index("    a.replace(d, 0)").not_nil!
    finish = source.index("  end\nend\n\nowner", start).not_nil!
    # Adjacent intervals select the same object on either side of x = 10.
    branch = <<-CODE
    a.replace(hub, 0)
    if x > 10
      if x > 20
        hub.replace(b, 0)
      else
        hub.replace(c, 0)
      end
    else
      if x > 0
        hub.replace(c, 0)
      else
        hub.replace(d, 0)
      end
    end
    a.link(0).link(0).read(1)
    a.link(0).link(0).read(2)
    hub.link(0).read(5)
    barrier = ::Node.new(99)
    hub.link(0).read(7)
    a.step(1)
    hub.link(0).read(8)
    barrier.replace(d, 0)
    hub.link(0).read(9)
    b_alias.replace(d, 0)
    hub.link(0).read(10)
    b_alias.step(3)
    a.link(0).link(0).read(3)
    hub_alias = hub
    hub_alias.replace(d, 0)
    a.link(0).link(0).read(4)
    if y > 20
      hub2.replace(b, 0)
    else
      if y > 0
        hub2.replace(c, 0)
      else
        hub2.replace(d, 0)
      end
    end
    a.replace(hub2, 0)
    a.link(0).link(0).read(6)
    CODE
    program = build_foreign_graph_variant(source[0, start] + branch + "\n" + source[finish..])
    with_scalar_policy_manifest(PARTIAL_GRAPH_PROFILE) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      ir = plan.method_irs.find! { |entry| entry.method.name == "local" }
      proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan,
        AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
      proof.scalarized?(ir).should be_true
      reads = ir.operations.select { |op| op.scalar_call.try(&.projection) && op.scalar_call.not_nil!.target.method.name == "read" }
      reads.size.should eq(10)
      first, repeated, other_path, allocation, unrelated_write, unrelated_link, target_link, scalar_write, link_write, other_axis = reads
      proof.forwards[first].selections.map(&.guard.threshold).sort.should eq([0, 20])
      proof.forwards[repeated].selection_origin.try(&.result_id).should eq(first.result_id)
      proof.forwards[repeated].selections.should eq(proof.forwards[first].selections)
      proof.forwards[other_path].selection_origin.try(&.result_id).should eq(first.result_id)
      # Allocations remain barriers. A scalar write to a different field does not.
      proof.forwards[allocation].selection_origin.try(&.result_id).should be_nil
      proof.forwards[unrelated_write].selection_origin.try(&.result_id).should eq(allocation.result_id)
      proof.forwards[unrelated_link].selection_origin.try(&.result_id).should eq(allocation.result_id)
      # The selected node's link is independent of its projected scalar value.
      proof.forwards[target_link].selection_origin.try(&.result_id).should eq(allocation.result_id)
      llvm = AdamasV2::LLVMNativeInstanceEmitter.emit(plan,
        AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
      # Each hit must consume the root of the two-cut schedule.
      {1, 2, 5}.each do |delta|
        llvm.should contain("@llvm.sadd.with.overflow.i32(i32 %linked_scalar_#{first.result_id}_1, i32 #{delta})")
      end
      proof.forwards[scalar_write].selection_origin.try(&.result_id).should be_nil
      proof.forwards[scalar_write].selections.map(&.guard.threshold).sort.should eq([0, 20])
      proof.forwards[link_write].selection_origin.try(&.result_id).should be_nil
      proof.forwards[link_write].selections.should be_empty
      proof.forwards[other_axis].selection_origin.try(&.result_id).should be_nil
      proof.forwards[other_axis].selections.map(&.guard.parameter_id).uniq.should eq([2])
      proof.forwards[other_axis].selections.map(&.guard.threshold).sort.should eq([0, 20])
    end
  end

  {"b_alias", "c_alias"}.each do |alias_name|
    it "retains independent proofs across a map reshape and refreshes a write through #{alias_name}" do
      source = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-independent/main.cr"))
      start = source.index("    a.replace(d, 0)").not_nil!
      finish = source.index("  end\nend\n\nowner", start).not_nil!
      branch = <<-CODE
    if x > 0
      hub.replace(b, 0)
    else
      hub.replace(c, 0)
    end
    if x > 0
      hub2.replace(c, 0)
    else
      hub2.replace(d, 0)
    end
    hub.link(0).read(1)
    hub2.link(0).read(2)
    if y > 0
      hub2.replace(b, 0)
    else
      hub2.replace(d, 0)
    end
    hub.link(0).read(3)
    hub2.link(0).read(4)
    hub2.link(0).read(5)
    #{alias_name}.step(1)
    hub.link(0).read(6)
    hub.link(0).read(7)
    hub2.link(0).read(8)
    CODE
      program = build_foreign_graph_variant(source[0, start] + branch + "\n" + source[finish..])
      with_scalar_policy_manifest(PARTIAL_GRAPH_PROFILE) do |path|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
        ir = plan.method_irs.find! { |entry| entry.method.name == "local" }
        proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan,
          AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
        proof.scalarized?(ir).should be_true
        reads = ir.operations.select { |op| op.scalar_call.try(&.projection) && op.scalar_call.not_nil!.target.method.name == "read" }
        reads.size.should eq(8)
        first, dependent, surviving, refreshed, repeated, alias_write, alias_repeat, last = reads
        proof.forwards[first].selection_origin.try(&.result_id).should be_nil
        proof.forwards[dependent].selection_origin.try(&.result_id).should be_nil
        proof.forwards[first].selections.map(&.guard.parameter_id).uniq.should eq([1])
        proof.forwards[dependent].selections.map(&.guard.parameter_id).uniq.should eq([1])
        proof.forwards[surviving].selection_origin.try(&.result_id).should eq(first.result_id)
        proof.forwards[refreshed].selection_origin.try(&.result_id).should be_nil
        proof.forwards[refreshed].selections.map(&.guard.parameter_id).uniq.should eq([2])
        proof.forwards[repeated].selection_origin.try(&.result_id).should eq(refreshed.result_id)
        proof.forwards[alias_write].selection_origin.try(&.result_id).should be_nil
        proof.forwards[alias_repeat].selection_origin.try(&.result_id).should eq(alias_write.result_id)
        # Both choices can reach b, only the first can still reach c.
        proof.forwards[last].selection_origin.try(&.result_id).should eq(alias_name == "c_alias" ? refreshed.result_id : nil)
      end
    end
  end

  it "distinguishes identical definition vectors after a setter reorders the maps" do
    # The first read sees b,b,c,c in x-major order. Repeating the y
    # setter makes the same vector select by y instead.
    fixture = File.join(__DIR__, "fixtures/instance-bridge-reordered-maps")
    _, program = build_instance_program(File.realpath(fixture), "reordered-maps")
    with_scalar_policy_manifest(PARTIAL_GRAPH_PROFILE) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      ir = plan.method_irs.find! { |entry| entry.method.name == "local" }
      proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan,
        AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
      proof.scalarized?(ir).should be_true
      first, shorter, second, last, again = ir.operations.select { |op| op.scalar_call.try(&.projection) }
      proof.forwards[first].selections.map(&.guard.parameter_id).should eq([1])
      proof.forwards[shorter].selection_origin.try(&.result_id).should eq(first.result_id)
      proof.forwards[second].selection_origin.try(&.result_id).should be_nil
      proof.forwards[second].selections.map(&.guard.parameter_id).should eq([2])
      # The shorter path remains valid even when the producer's first edge changes.
      proof.forwards[last].selection_origin.try(&.result_id).should eq(first.result_id)
      proof.forwards[again].selection_origin.try(&.result_id).should eq(second.result_id)
    end
  end

  it "propagates signed ranges through both nested arms of a local reference selection" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-independent/main.cr"))
    start = source.index("    a.replace(d, 0)").not_nil!
    finish = source.index("    b_alias.step", start).not_nil!
    choose = ->(test : String, high : String, low : String) { "if #{test}\n#{high}\nelse\n#{low}\nend" }
    a, b, c, d = %w(a b c d).map { |child| "hub.replace(#{child}, 0)" }
    high = choose.call("x > 30", a, choose.call("x > 20", c, b))
    low = choose.call("x > 0", choose.call("x > 10", b, d), a)
    independent = choose.call("x > 0", choose.call("y > 10", b, d), a)
    distinct = choose.call("x > 0", choose.call("x > 10", d, d), a)
    { {low, false, [0, 10, 20, 30]},
     {independent, false, [0, 10, 15, 20, 30]},
     {distinct, true, [0, 15, 20, 30]} }.each do |lower, equal_payload, expected|
      branch = choose.call("x > 15", high, lower)
      variant = source[0, start] + "    a.replace(hub, 0)\n" + branch + "\n" + source[finish..]
      # Equal payloads still denote distinct objects with distinct writes.
      if equal_payload
        variant = variant.sub("d = ::Node.new(40)", "d = ::Node.new(20)").sub("d_alias.step(5)", "d_alias.step(3)")
      end
      program = build_foreign_graph_variant(variant)
      with_scalar_policy_manifest(PARTIAL_GRAPH_PROFILE) do |path|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
        ir = plan.method_irs.find! { |entry| entry.method.name == "local" }
        proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan,
          AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
        proof.scalarized?(ir).should be_true
        selections = proof.forwards[ir.operations[-2]].selections
        selections.map(&.guard.threshold).sort.should eq(expected)
        a_id, b_id, c_id, d_id = ir.allocations.first(4).map(&.result_id)
        # Resolve the emitted schedule independently of its shape or ordering.
        {Int32::MIN, 0, 1, 10, 11, 15, 16, 20, 21, 30, 31, Int32::MAX}.each do |x|
          {10, 11}.each do |y|
            target = case x
                     when Int32::MIN..0, 31..Int32::MAX then a_id
                     when 21..30                        then c_id
                     when 16..20                        then b_id
                     else
                       axis = lower == independent ? y : x
                       axis > 10 && !equal_payload ? b_id : d_id
                     end
            results = [] of Int32
            selections.each do |choice|
              test = choice.guard.parameter_id == 1 ? x : y
              input = test > choice.guard.threshold ? choice.high : choice.low
              results << (input.is_a?(Int32) ? results[input] : input.receiver_id)
            end
            results.last.should eq(target)
          end
        end
      end
      with_scalar_policy_manifest("bdwgc-8.2.12-scanned-instance-v1") do |path|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
        ir = plan.method_irs.find! { |entry| entry.method.name == "local" }
        op = ir.operations.find! { |entry| entry.scalar_call.try(&.choice) }
        setter = op.scalar_call.not_nil!.target
        llvm = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
        selects = llvm.scan(/%link_argument_#{op.result_id}(?:_\d+)? = select i1 (%\w+), ptr /)
        cuts = llvm.scan(/(%link_condition_\d+) = icmp sgt i32 %argument(?:_\d+)?, (-?\d+)/)
        conditions = cuts.to_h { |match| {match[1], match[2].to_i} }
        selects.map { |match| conditions[match[1]] }.sort.should eq(expected)
        llvm.scan(/call i32 @#{plan.method_symbol(setter)}\(/).size.should eq(2)
      end
    end
  end

  it "ends range propagation after 31 pending cuts without dropping the next condition" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-propagated-ranges/main.cr"))
    start = source.index("    if choice > 15").not_nil!
    finish = source.index("  end\n\n  def read", start).not_nil!
    facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
    # Test both a chain and a split tree. Limiting only the depth would
    # let two individually small arms exceed the budget at their join.
    { {0, 31}, {0, 32}, {15, 31}, {15, 32} }.each do |pivot, count|
      # The arms alternate away from b. Only their shared cut is redundant.
      upper = lower = "b"
      (1...(count - pivot)).each do |step|
        child = step.odd? ? "c" : "b"
        upper = "if choice > #{pivot + step}\n#{child}\nelse\n#{upper}\nend"
      end
      (1..pivot).each do |step|
        child = step.odd? ? "c" : "b"
        lower = "if choice > #{pivot - step}\n#{lower}\nelse\n#{child}\nend"
      end
      variant = source[0, start] + "if choice > #{pivot}\n#{upper}\nelse\n#{lower}\nend\n" + source[finish..]
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(build_foreign_graph_variant(variant), facts)
      llvm = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields)
      expected = (0...count).to_a
      expected.delete(pivot) if count == 31
      guards = llvm.scan(/(%link_condition_\d+) = icmp sgt i32 %argument, (\d+)\n/).to_h { |m| {m[1], m[2].to_i} }
      guards.values.sort.should eq(expected)
      selections = llvm.scan(/(%return_root_\w+) = select i1 (%link_condition_\d+), ptr (%\w+), ptr (%\w+)/)
      selections.size.should eq(expected.size)
      llvm.should contain("ret ptr #{selections.last[1]}\n")
      if count == 32
        # The two completed subtrees split at 31 and 0. In a chain the
        # low arm is just the same b slot as the low arm at 1.
        by_cut = selections.to_h { |m| {guards[m[2]], m} }
        by_cut[pivot][3].should eq(by_cut[31][1])
        by_cut[pivot][4].should eq(pivot.zero? ? by_cut[1][4] : by_cut[0][1])
      end
    end
  end

  it "reduces projected and physical selections only where signed ranges justify it" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-independent/main.cr"))
    # c and d have equal contents, but their distinct writes and roots matter.
    source = source.sub("d = ::Node.new(40)", "d = ::Node.new(30)").sub("d_alias.step(5)", "d_alias.step(4)")
    start = source.index("    a.replace(d, 0)").not_nil!
    finish = source.index("    b_alias.step", start).not_nil!
    choose = ->(test : String, high : String, low : String) { "if #{test}\n#{high}\nelse\n#{low}\nend" }
    b, c, d = %w(b c d).map { |child| "hub.replace(#{child}, 0)" }
    upper = choose.call("x > 20", b, c)
    shared = choose.call("y > 7", b, d)
    cases = [
      {upper, c, [20]},
      {b, choose.call("x > 0", b, c), [0]},
      {b, choose.call("x > #{Int32::MIN}", b, c), [Int32::MIN]},
      {choose.call("y > 20", b, c), c, [10, 20]},
      {b, choose.call("y > 0", b, c), [0, 10]},
      # Exactly x = 11 distinguishes these cuts and must still select c.
      {choose.call("x > 11", b, c), d, [10, 11]},
      {upper, choose.call("x > 0", d, b), [0, 10, 20]},
      {choose.call("x > 20", shared, c), choose.call("x > 0", c, shared), [0, 7, 7, 20]},
    ]
    cases.each do |high, low, thresholds|
      branch = choose.call("x > 10", high, low)
      variant = source[0, start] + "    a.replace(hub, 0)\n" + branch + "\n" + source[finish..]
      program = build_foreign_graph_variant(variant)
      with_scalar_policy_manifest(PARTIAL_GRAPH_PROFILE) do |path|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
        ir = plan.method_irs.find! { |entry| entry.method.name == "local" }
        proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan,
          AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
        proof.scalarized?(ir).should be_true
        projected = proof.forwards[ir.operations[-2]]
        selections = projected.selections
        selections.map(&.guard.threshold).sort.should eq(thresholds.uniq)
        # The two outer ranges share one y selection in the scalar DAG.
        if thresholds.size != thresholds.uniq.size
          selections.map(&.guard.threshold).should eq([7, 0, 20])
          selections[1].low.should eq(0)
          selections[2].high.should eq(0)
          selections[2].low.should eq(1)
        end
      end
      # Keep the graph physical to inspect pointer selects and strong stores.
      with_scalar_policy_manifest("bdwgc-8.2.12-scanned-instance-v1") do |path|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
        ir = plan.method_irs.find! { |entry| entry.method.name == "local" }
        op = ir.operations.find! { |entry| entry.scalar_call.try(&.choice) }
        setter = op.scalar_call.not_nil!.target
        llvm = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
        selects = llvm.scan(/%link_argument_#{op.result_id}(?:_\d+)? = select i1 (%\w+), ptr /)
        selects.size.should eq(thresholds.size)
        cuts = llvm.scan(/(%link_condition_\d+) = icmp sgt i32 %argument(?:_\d+)?, (-?\d+)/)
        conditions = cuts.to_h { |match| {match[1], match[2].to_i} }
        selects.map { |match| conditions[match[1]] }.sort.should eq(thresholds)
        llvm.scan(/call i32 @#{plan.method_symbol(setter)}\(/).size.should eq(2)
        llvm.scan(/call ptr @GC_malloc\(/).size.should eq(8)
      end
    end
  end
end

describe "independent local reference guards" do
  it "discards obsolete alternatives after a definite overwrite" do
    project = File.realpath(File.join(__DIR__, "fixtures/instance-bridge-local-independent"))
    _, program = build_instance_program(project, "overwrite-link-maps")
    ir = program.method_irs.find! { |entry| entry.method.name == "local" }
    op = ir.operations.find! { |entry| !entry.scalar_call.try(&.choice).nil? }
    call = op.scalar_call.not_nil!
    field = call.target.local_reference_setter.not_nil!.field
    receiver = op.receiver_id.not_nil!
    states = AdamasV2::ProjectNativeInstanceLinkStates.for_analysis(ir.method)
    states.store(receiver, field, call.reference_id.not_nil!, call.choice)
    states.size.should be > 1
    replacement = ir.allocations.first.result_id.not_nil!
    states.store(receiver, field, replacement)
    states.exhausted?.should be_false
    states.size.should eq(1)
    states.first[{receiver, field}].should eq(replacement)
    states.root.should eq(0)
  end

  it "bounds repeated transfers and preserves the last published maps on exhaustion" do
    project = File.realpath(File.join(__DIR__, "fixtures/instance-bridge-local-independent"))
    _, program = build_instance_program(project, "transfer-visit-cap")
    ir = program.method_irs.find! { |entry| entry.method.name == "local" }
    op = ir.operations.find! { |entry| !entry.scalar_call.try(&.choice).nil? }
    call = op.scalar_call.not_nil!
    field = call.target.local_reference_setter.not_nil!.field
    receiver = op.receiver_id.not_nil!
    states = AdamasV2::ProjectNativeInstanceLinkStates.for_analysis(ir.method)
    count = 0
    until states.exhausted? || count == AdamasV2::ProjectNativeInstanceLinkStates::MAX_TRANSFER_VISITS
      last = states.first
      size = states.size
      states.store(receiver, field, call.reference_id.not_nil!, call.choice)
      if states.exhausted?
        states.first.same?(last).should be_true
        states.size.should eq(size)
      end
      count += 1
    end
    states.exhausted?.should be_true
    count.should be > 1
  end

  it "charges a guard before validating its children and stops at an incomplete proof" do
    project = File.realpath(File.join(__DIR__, "fixtures/instance-bridge-local-independent"))
    _, program = build_instance_program(project, "bounded-setter-visit")
    ir = program.method_irs.find! { |entry| entry.method.name == "local" }
    op = ir.operations.find! { |entry| !entry.scalar_call.try(&.choice).nil? }
    call = op.scalar_call.not_nil!
    guard = call.choice.not_nil!
    # The header is valid but one arm does not name an available allocation.
    # An eager validation pass would reject it before visiting the condition.
    known = {op.receiver_id.not_nil! => true, call.reference_id.not_nil! => true}
    sources = [] of AdamasV2::ProjectHirNodeHandle
    result = AdamasV2::ProjectNativeInstanceProjectionEffect.visit_setter(ir, op, known) do |source, _|
      sources << source
    end
    sources.should eq([guard.condition])
    result.should be_nil

    full = AdamasV2::ProjectNativeInstanceTaintAnalysis.query(ir, max_operations: 4096)
    stop = full.evidence.index(guard.condition).not_nil!
    short = AdamasV2::ProjectNativeInstanceTaintAnalysis.query(ir, max_operations: stop)
    short.coverage_gap.should eq(AdamasV2::ProjectNativeInstanceTaintGap::BudgetExhausted)
    short.evidence.should eq(full.evidence.first(stop))
    facts = AdamasV2::ProjectNativeInstanceEscapeAnalysis.query_all(ir, max_operations: stop)
    facts.size.should eq(ir.allocations.size)
    facts.all? { |fact| fact.escape.unknown? && fact.unknown_reason.try(&.budget_exhausted?) }.should be_true
  end

  it "follows a setter to a caller object without publishing the private holder" do
    project = File.realpath(File.join(__DIR__, "fixtures/instance-stack-borrowed-links"))
    _, program = build_instance_program(project, "borrowed-setter-escape")
    # After a choice, a path to a caller object is proved only if every link
    # state ends at that object.
    mixed = {"differ", "differ_low", "pick", "pick_nested"}
    {"lend" => 3, "reclaim" => 2, "deep" => 3, "settle" => 3, "agree" => 4, "differ" => 4,
     "differ_low" => 4, "pick" => 2, "pick_nested" => 4, "pick_both" => 2, "pick_back" => 2, "ignore" => 2, "same_class" => 1}.each do |name, sites|
      ir = program.method_irs.find! { |entry| entry.method.name == name }
      facts = AdamasV2::ProjectNativeInstanceEscapeAnalysis.query_all(ir, max_operations: 4096)
      facts.size.should eq(sites), name
      facts.all?(&.escape.no_escape?).should eq(!mixed.includes?(name)), name
      facts.all?(&.unknown_reason.try(&.uncovered_use?)).should eq(mixed.includes?(name)), name
      gap = AdamasV2::ProjectNativeInstanceTaintAnalysis.query(ir, max_operations: 4096).coverage_gap
      gap.should eq(mixed.includes?(name) ? AdamasV2::ProjectNativeInstanceTaintGap::UncoveredOperation : nil), name
    end
  end

  it "bounds depth even when every nested test is implied" do
    project = File.realpath(File.join(__DIR__, "fixtures/instance-bridge-local-independent"))
    _, program = build_instance_program(project, "transfer-depth-cap")
    ir = program.method_irs.find! { |entry| entry.method.name == "local" }
    op = ir.operations.find! { |entry| !entry.scalar_call.try(&.choice).nil? }
    call = op.scalar_call.not_nil!
    guard = call.choice.not_nil!
    nested = guard
    63.times { nested = guard.copy_with(then_choice: nested) }
    {nested, guard.copy_with(then_choice: nested)}.each_with_index do |choice, index|
      states = AdamasV2::ProjectNativeInstanceLinkStates.for_analysis(ir.method)
      states.store(op.receiver_id.not_nil!, call.target.local_reference_setter.not_nil!.field,
        call.reference_id.not_nil!, choice)
      states.exhausted?.should eq(index == 1)
      states.size.should eq(index.zero? ? 2 : 1)
    end
  end

  {31, 32}.each do |cuts|
    it "bounds #{cuts + 1} disjoint paths even with only two maps" do
      source = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-independent/main.cr"))
      branch = "hub.replace(b, 0)"
      cuts.times do |i|
        child = i.even? ? "d" : "b"
        branch = "if x > #{i}\n      hub.replace(#{child}, 0)\n    else\n      #{branch}\n    end"
      end
      start = source.index("    if x > 0").not_nil!
      finish = source.index("    b_alias.step", start).not_nil!
      source = source[0, start] + "    " + branch + "\n" + source[finish..]
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("disjoint-path-cap") do |scratch|
        File.write(File.join(scratch, "main.cr"), source)
        _, program = build_instance_program(File.realpath(scratch), "disjoint-path-cap")
        ir = program.method_irs.find! { |entry| entry.method.name == "local" }
        op = ir.operations.find! { |entry| !entry.scalar_call.try(&.choice).nil? }
        call = op.scalar_call.not_nil!
        states = AdamasV2::ProjectNativeInstanceLinkStates.for_analysis(ir.method)
        states.store(op.receiver_id.not_nil!, call.target.local_reference_setter.not_nil!.field,
          call.reference_id.not_nil!, call.choice)
        states.exhausted?.should eq(cuts == 32)
        unless states.exhausted?
          states.size.should eq(2)
          states.root.as(AdamasV2::ProjectNativeInstanceLinkStates::Branch).paths.should eq(32)
        end
        taint = AdamasV2::ProjectNativeInstanceTaintAnalysis.query(ir, max_operations: 4096)
        escape = AdamasV2::ProjectNativeInstanceEscapeAnalysis.query_all(ir, max_operations: 4096)
        if cuts == 32
          taint.coverage_gap.should eq(AdamasV2::ProjectNativeInstanceTaintGap::BudgetExhausted)
          escape.all? { |fact| fact.escape.unknown? && fact.unknown_reason.try(&.budget_exhausted?) }.should be_true
        else
          taint.coverage_gap.should be_nil
          escape.all?(&.escape.no_escape?).should be_true
        end
      end
    end
  end

  it "checks both formal identities in nested guards and preserves their link outcomes" do
    project = File.realpath(File.join(__DIR__, "fixtures/instance-bridge-local-independent"))
    _, program = build_instance_program(project, "independent-choice-seal")
    facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
    plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
    ir = plan.method_irs.find! { |entry| entry.method.name == "local" }
    choices = ir.operations.select { |entry| !entry.scalar_call.try(&.choice).nil? }
    choices.size.should eq(3)
    op = choices[1]
    call = op.scalar_call.not_nil!
    root = call.choice.not_nil!
    nested = root.then_choice.not_nil!
    {root.parameter_id, nested.parameter_id}.should eq({1, 2})
    a, b, c, d, hub, hub2 = ir.allocations.first(6)
    states = AdamasV2::ProjectNativeInstanceLinkStates.for_analysis(ir.method)
    field = call.target.local_reference_setter.not_nil!.field
    ir.allocations.each do |allocation|
      id = allocation.result_id.not_nil!
      states.store(id, field, id)
    end
    ir.operations.each do |operation|
      next unless setter = operation.scalar_call
      next unless store = setter.target.local_reference_setter
      next unless child = setter.reference_id
      states.store(operation.receiver_id.not_nil!, store.field, child, setter.choice)
    end
    states.exhausted?.should be_false
    states.size.should eq(4)
    paths = [] of Tuple(Int32, Int32)
    states.each do |links, _|
      first = links[{a.result_id.not_nil!, field}]
      second = links[{first, field}]
      paths << {first, second}
    end
    paths.sort.should eq([
      {hub.result_id.not_nil!, b.result_id.not_nil!},
      {hub.result_id.not_nil!, c.result_id.not_nil!},
      {hub2.result_id.not_nil!, c.result_id.not_nil!},
      {hub2.result_id.not_nil!, d.result_id.not_nil!},
    ].sort)

    [0, 1, 3].each do |wrong_id|
      forged = root.copy_with(then_choice: nested.copy_with(parameter_id: wrong_id))
      changed = ir.operations.dup
      changed[changed.index(op).not_nil!] = AdamasV2::ProjectNativeInstanceIROperation.forge_for_spec(
        op.kind, op.result_id, op.receiver_id, nil, nil, nil, nil, op.source, call: call.copy_with(choice: forged))
      expect_raises(ArgumentError) { AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, changed) }
    end
    full = AdamasV2::ProjectNativeInstanceTaintAnalysis.query(ir, max_operations: 4096)
    full.coverage_gap.should be_nil
    cost = full.evidence.size
    exact = AdamasV2::ProjectNativeInstanceTaintAnalysis.query(ir, max_operations: cost)
    exact.evidence.should eq(full.evidence)
    exact.coverage_gap.should be_nil
    short = AdamasV2::ProjectNativeInstanceTaintAnalysis.query(ir, max_operations: cost - 1)
    short.coverage_gap.should eq(AdamasV2::ProjectNativeInstanceTaintGap::BudgetExhausted)
    short.evidence.should eq(full.evidence.first(cost - 1))
    mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
    proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, mode, max_escape_operations: 4096, max_field_operations: 4096)
    proof.scalarized?(ir).should be_true
    schedule = AdamasV2::NativeInstanceOptimizationSchedule
    schedule.run(plan, mode, max_escape_operations: cost, max_field_operations: cost).scalarized?(ir).should be_true
    schedule.run(plan, mode, max_escape_operations: cost - 1, max_field_operations: cost).scalarized?(ir).should be_false
    schedule.run(plan, mode, max_escape_operations: cost, max_field_operations: cost - 1).scalarized?(ir).should be_false
  end

  it "keeps unguarded local methods outside the multi-scalar signature" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-independent/main.cr"))
    start = source.index("    if x > 0").not_nil!
    finish = source.index("    b_alias.step", start).not_nil!
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("independent-choice-required") do |scratch|
      File.write(File.join(scratch, "main.cr"), source[0, start] + source[finish..])
      expect_raises(Exception, /MethodRejected:UnsupportedInstanceMethodSignature/) do
        build_instance_program(File.realpath(scratch), "independent-choice-required")
      end
    end
  end

  it "reuses repeated cuts independently on each formal" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-independent/main.cr"))
    branches = [{"x", 0}, {"y", 0}, {"x", 10}, {"y", 10}, {"x", 0}, {"y", 0}].map do |formal, threshold|
      "    if #{formal} > #{threshold}\n      hub.replace(b, 0)\n    else\n      hub.replace(d, 0)\n    end"
    end
    start = source.index("    if x > 0").not_nil!
    finish = source.index("    b_alias.step", start).not_nil!
    source = source[0, start] + branches.join("\n") + "\n" + source[finish..]
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("independent-choice-cuts") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      _, program = build_instance_program(File.realpath(scratch), "independent-choice-cuts")
      ir = program.method_irs.find! { |entry| entry.method.name == "local" }
      states = AdamasV2::ProjectNativeInstanceLinkStates.for_analysis(ir.method)
      choices = ir.operations.select { |op| !op.scalar_call.try(&.choice).nil? }
      choices.size.should eq(6)
      choices.each do |op|
        call = op.scalar_call.not_nil!
        states.store(op.receiver_id.not_nil!, call.target.local_reference_setter.not_nil!.field,
          call.reference_id.not_nil!, call.choice)
      end
      states.exhausted?.should be_false
      states.size.should eq(2)
    end
  end

  it "coalesces equal full maps from disjoint intervals" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-independent/main.cr"))
    start = source.index("    if x > 0").not_nil!
    finish = source.index("    b_alias.step", start).not_nil!
    branch = <<-CRYSTAL
        if x > 10
          hub.replace(b, 0)
        else
          if x > 0
            hub.replace(d, 0)
          else
            hub.replace(b, 0)
          end
        end
      CRYSTAL
    source = source[0, start] + branch + "\n" + source[finish..]
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("disjoint-link-maps") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      _, program = build_instance_program(File.realpath(scratch), "disjoint-link-maps")
      ir = program.method_irs.find! { |entry| entry.method.name == "local" }
      op = ir.operations.find! { |entry| !entry.scalar_call.try(&.choice).nil? }
      call = op.scalar_call.not_nil!
      states = AdamasV2::ProjectNativeInstanceLinkStates.for_analysis(ir.method)
      states.store(op.receiver_id.not_nil!, call.target.local_reference_setter.not_nil!.field,
        call.reference_id.not_nil!, call.choice)
      states.exhausted?.should be_false
      states.size.should eq(2)
      AdamasV2::ProjectNativeInstanceTaintAnalysis.query(ir, max_operations: 4096).coverage_gap.should be_nil
      AdamasV2::ProjectNativeInstanceEscapeAnalysis.query_all(ir, max_operations: 4096)
        .all?(&.escape.no_escape?).should be_true
    end
  end

  it "prunes contradictory nested guards while authenticating their source" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-independent/main.cr"))
    unreachable = "hub.replace(d, 0)"
    20.times do |i|
      unreachable = "if y > #{i}\n        hub.replace(b, 0)\n      else\n        #{unreachable}\n      end"
    end
    branch = <<-CRYSTAL
        if x > 10
          if x > 0
            hub.replace(b, 0)
          else
            #{unreachable}
          end
        else
          hub.replace(d, 0)
        end
      CRYSTAL
    start = source.index("    if x > 0").not_nil!
    finish = source.index("    b_alias.step", start).not_nil!
    source = source[0, start] + branch + "\n" + source[finish..]
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("infeasible-link-guards") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      _, program = build_instance_program(File.realpath(scratch), "infeasible-link-guards")
      facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
      ir = plan.method_irs.find! { |entry| entry.method.name == "local" }
      op = ir.operations.find! { |entry| !entry.scalar_call.try(&.choice).nil? }
      call = op.scalar_call.not_nil!
      root = call.choice.not_nil!
      nested = root.then_choice.not_nil!
      unreachable_choice = nested.else_choice.not_nil!
      states = AdamasV2::ProjectNativeInstanceLinkStates.for_analysis(ir.method)
      states.store(op.receiver_id.not_nil!, call.target.local_reference_setter.not_nil!.field,
        call.reference_id.not_nil!, root)
      states.exhausted?.should be_false
      states.size.should eq(2)
      taint = AdamasV2::ProjectNativeInstanceTaintAnalysis.query(ir, max_operations: 4096)
      taint.coverage_gap.should be_nil
      escape = AdamasV2::ProjectNativeInstanceEscapeAnalysis.query_all(ir, max_operations: 4096)
      escape.all?(&.escape.no_escape?).should be_true
      mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
      AdamasV2::NativeInstanceOptimizationSchedule.run(plan, mode,
        max_escape_operations: 4096, max_field_operations: 4096).scalarized?(ir).should be_true

      forged = root.copy_with(then_choice: nested.copy_with(
        else_choice: unreachable_choice.copy_with(threshold: 123)))
      changed = ir.operations.dup
      changed[changed.index(op).not_nil!] = AdamasV2::ProjectNativeInstanceIROperation.forge_for_spec(
        op.kind, op.result_id, op.receiver_id, nil, nil, nil, nil, op.source, call: call.copy_with(choice: forged))
      expect_raises(ArgumentError) { AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, changed) }
    end
  end

  {31, 32}.each do |count|
    it "bounds #{count + 1} distinct maps on one axis" do
      source = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-independent/main.cr"))
      receivers = (0...count).map { |i| "    receiver#{i} = ::Node.new(#{i})" }.join("\n")
      branches = (0...count).map do |i|
        "    if x > #{i}\n      receiver#{i}.replace(b, 0)\n    else\n      receiver#{i}.replace(d, 0)\n    end"
      end.join("\n")
      start = source.index("    if x > 0").not_nil!
      finish = source.index("    b_alias.step", start).not_nil!
      source = source[0, start] + receivers + "\n" + branches + "\n" + source[finish..]
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("distinct-link-maps") do |scratch|
        File.write(File.join(scratch, "main.cr"), source)
        _, program = build_instance_program(File.realpath(scratch), "distinct-link-maps")
        facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
        ir = plan.method_irs.find! { |entry| entry.method.name == "local" }
        states = AdamasV2::ProjectNativeInstanceLinkStates.for_analysis(ir.method)
        ir.operations.each do |op|
          next unless call = op.scalar_call
          next unless setter = call.target.local_reference_setter
          next unless child = call.reference_id
          states.store(op.receiver_id.not_nil!, setter.field, child, call.choice)
        end
        states.exhausted?.should eq(count == 32)
        states.size.should eq(32)
        taint = AdamasV2::ProjectNativeInstanceTaintAnalysis.query(ir, max_operations: 4096)
        escape = AdamasV2::ProjectNativeInstanceEscapeAnalysis.query_all(ir, max_operations: 4096)
        if count == 31
          taint.coverage_gap.should be_nil
          escape.all?(&.escape.no_escape?).should be_true
        else
          taint.coverage_gap.should eq(AdamasV2::ProjectNativeInstanceTaintGap::BudgetExhausted)
          escape.all? { |fact| fact.escape.unknown? && fact.unknown_reason.try(&.budget_exhausted?) }.should be_true
        end
        mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
        proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, mode, max_escape_operations: 4096, max_field_operations: 4096)
        proof.scalarized?(ir).should eq(count == 31)
        if count == 32
          proof.forwards.should be_empty
          ir.operations.each { |op| proof.materializations_before(op).should be_empty }
        end
      end
    end
  end

  {4, 5, 6, 24}.each do |count|
    it "bounds independent guard states for #{count} formals" do
      source = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-independent/main.cr"))
      formals = (0...count).map { |i| "p#{i} : ::Int32" }.join(", ")
      receivers = (0...count).map { |i| "    receiver#{i} = ::Node.new(#{i})" }.join("\n")
      branches = (0...count).map do |i|
        "    if p#{i} > 0\n      receiver#{i}.replace(b, 0)\n    else\n      receiver#{i}.replace(d, 0)\n    end"
      end.join("\n")
      source = source.sub("x : ::Int32, y : ::Int32", formals)
      start = source.index("    if x > 0").not_nil!
      finish = source.index("    b_alias.step", start).not_nil!
      source = source[0, start] + receivers + "\n" + branches + "\n" + source[finish..]
      # Both holders choose b in the first map, but differ in later maps.
      # At 16 maps both vectors fit. At 32 only the first remains reusable.
      if count <= 5
        calls = [0, 1, 1, 0].map { |i| "    receiver#{i}.link(0).read(1)" }
        if count == 5
          # Merging maps leaves a live 32-entry proof. A new 16-entry
          # proof fits only after a write invalidates that original one.
          calls << "    receiver4.replace(b, 0)"
          calls.concat([1, 1, 0].map { |i| "    receiver#{i}.link(0).read(1)" })
          calls << "    b_alias.step(1)"
          calls << "    receiver1.link(0).read(1)" << "    receiver1.link(0).read(1)"
        end
        source = source.sub("    a.link(0).link(0).read(1)", calls.join("\n"))
      end
      source = source[0, source.index("owner = Node.new").not_nil!] +
               "owner = Node.new(10)\nputs(owner.local(#{Array.new(count, 1).join(", ")}))\n"
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("independent-choice-budget") do |scratch|
        File.write(File.join(scratch, "main.cr"), source)
        _, program = build_instance_program(File.realpath(scratch), "independent-choice-budget")
        facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
        ir = plan.method_irs.find! { |entry| entry.method.name == "local" }
        choices = ir.operations.select { |op| !op.scalar_call.try(&.choice).nil? }
        choices.size.should eq(count)
        states = AdamasV2::ProjectNativeInstanceLinkStates.for_analysis(ir.method)
        choices.each do |op|
          call = op.scalar_call.not_nil!
          states.store(op.receiver_id.not_nil!, call.target.local_reference_setter.not_nil!.field,
            call.reference_id.not_nil!, call.choice)
        end
        states.exhausted?.should eq(count > 5)
        states.size.should be <= AdamasV2::ProjectNativeInstanceLinkStates::MAX_INDEPENDENT_STATES
        states.size.should eq(32) if count == 5
        gap = AdamasV2::ProjectNativeInstanceTaintAnalysis.query(ir, max_operations: 4096).coverage_gap
        escape = AdamasV2::ProjectNativeInstanceEscapeAnalysis.query_all(ir, max_operations: 4096)
        escape.size.should eq(ir.allocations.size)
        if count > 5
          gap.should eq(AdamasV2::ProjectNativeInstanceTaintGap::BudgetExhausted)
          escape.all? { |fact| fact.escape.unknown? && fact.unknown_reason.try(&.budget_exhausted?) }.should be_true
        else
          gap.should be_nil
          escape.all?(&.escape.no_escape?).should be_true
        end
        mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
        proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, mode, max_escape_operations: 4096, max_field_operations: 4096)
        proof.scalarized?(ir).should eq(count <= 5)
        if count <= 5
          reads = ir.operations.select { |op| op.scalar_call.try(&.projection) }
          reads.size.should eq(count == 4 ? 4 : 9)
          origins = reads.map { |op| proof.forwards[op].selection_origin.try(&.result_id) }
          origins.first(4).should eq([nil, nil, count == 4 ? reads[1].result_id : nil, reads[0].result_id])
          reads.first(4).map { |op| proof.forwards[op].selections.first.guard.parameter_id }.should eq([1, 2, 2, 1])
          if count == 5
            origins.last(5).should eq([nil, nil, reads[0].result_id, nil, reads[7].result_id])
          end
        end
        with_scalar_policy_manifest("bdwgc-8.2.12-virtual-graph-locals-v1") do |path|
          graph_facts = AdamasV2::NativeInstanceRuntimeFacts.load(path)
          graph_plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, graph_facts)
          graph = AdamasV2::NativeInstanceOptimizationSchedule.run(graph_plan, mode, max_escape_operations: 4096, max_field_operations: 4096)
          graph.virtualized?(ir).should eq(count <= 5)
          graph.physical_root_count.should eq(count <= 5 ? 1 : graph_plan.root_slot_count)
        end
        if count > 5
          proof.forwards.should be_empty
          ir.operations.each { |op| proof.materializations_before(op).should be_empty }
        end
      end
    end
  end
end

class AdamasV2::NativeInstanceForwardedField
  def projection_for_spec
    @projection.not_nil!
  end
end

class AdamasV2::NativeInstanceFieldProjection
  def unpatched_for_spec
    self.class.new(@producer, @choices, nil, 0_u32)
  end
end

module AdamasV2::NativeInstanceOptimizationSchedule
  def self.compare_projection_twice_for_spec(projection : NativeInstanceFieldProjection, budget : Int32)
    checker = ProjectionEquivalence.new(budget)
    {checker.equivalent?(projection, projection), checker.equivalent?(projection, projection)}
  end

  def self.partial_twice_for_spec(old, fresh, budget)
    checker = ProjectionEquivalence.new(budget)
    current = fresh.unpatched_for_spec
    Array.new(2) { !checker.reuse_branches(current, [old], false).same?(current) }
  end
end

private def with_series_projections(source : String, limit : Int32? = nil, &)
  program = build_foreign_graph_variant(source)
  with_scalar_policy_manifest(PARTIAL_GRAPH_PROFILE) do |path|
    plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
    ir = plan.method_irs.find! { |entry| entry.method.name == "local" }
    proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan,
      AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields,
      max_escape_operations: limit, max_field_operations: limit)
    proof.scalarized?(ir).should be_true
    reads = ir.operations.select { |op| op.scalar_call.try(&.projection) }
    yield proof, reads
  end
end

private def partial_projection_source(branch, third_input = false)
  source = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-independent/main.cr"))
  start = source.index("    a.replace(d, 0)").not_nil!
  finish = source.index("  end\nend\n\nowner", start).not_nil!
  source = source[0, start] + branch + "\n" + source[finish..]
  return source unless third_input
  source.split("owner = ", 2).first.sub("y : ::Int32)", "y : ::Int32, z : ::Int32)") +
    "owner = Node.new(10)\nputs(owner.local(1, 1, 1))\n"
end

describe "partial projected scalar graph reuse" do
  it "prefers the two half-lines over the interior interval at the shared selection" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-proof-order/main.cr"))
    with_series_projections(source) do |proof, reads|
      first, second = reads
      fresh = proof.forwards[second]
      fresh.selections.count { |choice| choice.high == 0 || choice.low == 0 }.should eq(4)
      fresh.selection_reuse(0).try(&.producer.result_id).should eq(first.result_id)
      old = proof.forwards[first].projection_for_spec
      current = fresh.projection_for_spec
      # For q > 25 and y > 1, the proof for 0 < x <= 10 leaves two
      # slabs. The two proofs split at zero need just one more probe.
      { {140, [false, false]}, {141, [true, false]},
       {280, [true, false]}, {281, [true, true]} }.each do |budget, expected|
        AdamasV2::NativeInstanceOptimizationSchedule.partial_twice_for_spec(old, current, budget).should eq(expected)
      end
    end
  end

  {true, false}.each do |complete|
    it "combines saved proofs for a shared selection with complete coverage #{complete}" do
      source = File.read(File.join(__DIR__, "fixtures/instance-bridge-proof-coverage/main.cr"))
      unless complete
        # Leave y == 1 uncovered when x <= 0 and q > 1.
        source = source.gsub(/if y > 0(?=\n +a\.replace\(hub, 0\))/, "if y > 1")
      end
      with_series_projections(source) do |proof, reads|
        first, second = reads
        fresh = proof.forwards[second]
        fresh.selections.count { |choice| choice.high == 0 || choice.low == 0 }.should eq(3)
        fresh.selection_reuse(0).try(&.producer.result_id).should eq(complete ? first.result_id : nil)
        if complete
          old = proof.forwards[first].projection_for_spec
          current = fresh.projection_for_spec
          # The second path has y <= 0, but its proof needs only x > 0.
          # Together with (x <= 0, y > 0) it covers the third path at y > 0.
          { {58, [false, false]}, {59, [true, false]},
           {116, [true, false]}, {117, [true, true]} }.each do |budget, expected|
            AdamasV2::NativeInstanceOptimizationSchedule.partial_twice_for_spec(old, current, budget).should eq(expected)
          end
        end
      end
    end
  end

  {20, 19}.each do |old_cut|
    it "revisits a prior upper bound after a different path with cut #{old_cut}" do
      branch = <<-CODE
    if y > 0
      hub.replace(b, 0)
    else
      hub.replace(c, 0)
    end
    if x > #{old_cut}
      if x > 30
        a.replace(hub, 0)
      else
        a.replace(d, 0)
      end
    else
      a.replace(hub, 0)
    end
    a.link(0).link(0).read(1)
    if x > 0
      if x > 30
        a.replace(hub, 0)
      else
        if x > 20
          a.replace(hub2, 0)
        else
          if x > 10
            a.replace(hub, 0)
          else
            a.replace(d, 0)
          end
        end
      end
    else
      a.replace(hub, 0)
    end
    a.link(0).link(0).read(2)
    CODE
      with_series_projections(partial_projection_source(branch)) do |proof, reads|
        first, second = reads
        fresh = proof.forwards[second]
        choices = fresh.selections
        choices.count { |s| s.high == 0 || s.low == 0 }.should eq(3)
        fresh.selection_reuse(0).try(&.producer.result_id).should eq(old_cut == 20 ? first.result_id : nil)
        if old_cut == 20
          old = proof.forwards[first].projection_for_spec
          current = fresh.projection_for_spec
          # Visit x <= 0, then x > 30. The final (10, 20] path needs
          # the first proof again. A cut at 19 would miss x == 20.
          AdamasV2::NativeInstanceOptimizationSchedule.partial_twice_for_spec(old, current, 43).should eq([false, false])
          AdamasV2::NativeInstanceOptimizationSchedule.partial_twice_for_spec(old, current, 44).should eq([true, false])
        end
      end
    end
  end

  {0, 1}.each do |old_cut|
    it "checks a shared selection across disjoint ranges with prior cut #{old_cut}" do
      source = File.read(File.join(__DIR__, "fixtures/instance-bridge-proof-reuse/main.cr"))
        .sub("if x > 0", "if x > #{old_cut}")
      with_series_projections(source) do |proof, reads|
        first, second = reads
        fresh = proof.forwards[second]
        choices = fresh.selections
        # The same y selection is reached above 20 and in (0, 10].
        choices.map(&.guard.parameter_id).should eq([2, 1, 1, 1])
        choices.count { |s| s.high == 0 || s.low == 0 }.should eq(2)
        fresh.selection_reuse(0).try(&.producer.result_id).should eq(old_cut == 0 ? first.result_id : nil)
        fresh.selection_origin.should be_nil
        (1...choices.size).each { |i| fresh.selection_reuse(i).should be_nil }
        if old_cut == 0
          old = proof.forwards[first].projection_for_spec
          current = fresh.projection_for_spec
          # Both paths imply x > 0. Replaying the proof costs one
          # visit instead of six. Spending the last visit discards the plan.
          { {31, [false, false]}, {32, [true, false]},
           {62, [true, false]}, {63, [true, true]} }.each do |budget, expected|
            AdamasV2::NativeInstanceOptimizationSchedule.partial_twice_for_spec(old, current, budget).should eq(expected)
          end
        end
      end
    end
  end

  {false, true}.each do |different|
    it "checks a shared selection on correlated paths with a changed leaf #{different}" do
      branch = <<-CODE
    if z > 0
      hub.replace(b, 0)
    else
      hub.replace(c, 0)
    end
    if z > 0
      hub2.replace(c, 0)
    else
      hub2.replace(b, 0)
    end
    if x > 0
      a.replace(hub, 0)
    else
      if y > 0
        a.replace(d, 0)
      else
        a.replace(#{different ? "hub2" : "hub"}, 0)
      end
    end
    a.link(0).link(0).read(1)
    if x > 0
      a.replace(hub, 0)
    else
      if y > 0
        a.replace(hub2, 0)
      else
        a.replace(hub, 0)
      end
    end
    a.link(0).link(0).read(2)
    a.link(0).link(0).read(3)
    CODE
      with_series_projections(partial_projection_source(branch, third_input: true)) do |proof, reads|
        first, changed, repeated = reads
        fresh = proof.forwards[changed]
        # The same z selection is reached from x > 0 and from
        # x <= 0, y <= 0. Their interval hull also includes x <= 0, y > 0,
        # where the prior producer has a different value.
        fresh.selections.map(&.guard.parameter_id).should eq([3, 3, 2, 1])
        fresh.selections.flat_map { |s| [s.high, s.low] }.count { |input| input == 1 }.should eq(2)
        fresh.selection_reuse(1).try(&.producer.result_id).should eq(different ? nil : first.result_id)
        fresh.selections.each_with_index do |_, index|
          fresh.selection_reuse(index).should be_nil if different || index != 1
        end
        proof.forwards[repeated].selection_origin.should eq(changed)
        unless different
          old = proof.forwards[first].projection_for_spec
          current = fresh.projection_for_spec
          # Each proof charges five path occurrences and 22 comparison visits.
          { {27, [false, false]}, {28, [true, false]},
           {54, [true, false]}, {55, [true, true]} }.each do |budget, expected|
            AdamasV2::NativeInstanceOptimizationSchedule.partial_twice_for_spec(old, current, budget).should eq(expected)
          end
        end
      end
    end
  end

  {true, false}.each do |complete|
    it "requires one producer across three disjoint ranges with complete coverage #{complete}" do
      branch = <<-CODE
    if y > 0
      hub.replace(b, 0)
    else
      hub.replace(c, 0)
    end
    CODE
      # The newer candidate agrees only in the middle. The first agrees
      # at both extremes and, in the positive case, also in the middle.
      {"hub", "d", "hub"}.each_with_index do |outer, i|
        middle = i.zero? && !complete ? "d" : "hub"
        gap = i == 2 ? "hub2" : "d"
        branch += "\n" + <<-CODE
    if x > 30
      a.replace(#{outer}, 0)
    else
      if x > 20
        a.replace(#{gap}, 0)
      else
        if x > 10
          a.replace(#{middle}, 0)
        else
          if x > 0
            a.replace(#{gap}, 0)
          else
            a.replace(#{outer}, 0)
          end
        end
      end
    end
    a.link(0).link(0).read(#{i + 1})
    CODE
      end
      with_series_projections(partial_projection_source(branch)) do |proof, reads|
        first, _, last = reads
        fresh = proof.forwards[last]
        choices = fresh.selections
        choices.map(&.guard.parameter_id).should eq([2, 1, 1, 1, 1])
        choices.count { |choice| choice.high == 0 || choice.low == 0 }.should eq(3)
        fresh.selection_reuse(0).try(&.producer.result_id).should eq(complete ? first.result_id : nil)
        if complete
          old = proof.forwards[first].projection_for_spec
          current = fresh.projection_for_spec
          # The third path misses both proofs. Only the last probe can
          # share the comparison root's visit. Charge the first miss too.
          AdamasV2::NativeInstanceOptimizationSchedule.partial_twice_for_spec(old, current, 55).should eq([false, false])
          AdamasV2::NativeInstanceOptimizationSchedule.partial_twice_for_spec(old, current, 56).should eq([true, false])
        end
      end
    end
  end

  it "revalidates the full logical tree after reusing a multi-cut suffix" do
    # The outer and alternate holders can use their initial self links.
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-partial-restoration/main.cr"))
      .sub("    e = ::Node.new(60)\n", "").sub("    outer.replace(e, 0)\n", "")
      .sub("    c = ::Node.new(40)\n", "").sub("    alternate.replace(c, 0)\n", "")
      .sub("        a.replace(alternate, 0)", <<-CODE)
        if value > 5
          a.replace(alternate, 0)
        else
          a.replace(outer, 0)
        end
    CODE
    source = source.sub("    a.link(0).link(0).read(3)", <<-CODE)
    a.link(0).link(0).read(3)
    if value > 11
      hub.replace(b, 0)
    else
      hub.replace(d, 0)
    end
    a.link(0).link(0).read(4)
    if value > 12
      hub.replace(b, 0)
    else
      hub.replace(d, 0)
    end
    a.link(0).link(0).read(5)
    CODE
    with_series_projections(source) do |proof, reads|
      first, middle, partial, restored, changed = reads
      current = proof.forwards[partial]
      current.selections.map(&.guard.threshold).should eq([20, 10, 5, 11])
      current.selection_reuse(0).try(&.producer.result_id).should eq(first.result_id)
      current.selection_reuse(2).try(&.producer.result_id).should eq(middle.result_id)
      proof.forwards[restored].selection_origin.try(&.result_id).should eq(partial.result_id)
      proof.forwards[changed].selection_origin.should be_nil
    end
  end

  it "does not equate independent guards on a restricted arm" do
    branch = <<-CODE
    if x > 0
      hub.replace(b, 0)
    else
      hub.replace(c, 0)
    end
    a.replace(hub, 0)
    a.link(0).link(0).read(1)
    if y > 0
      hub.replace(b, 0)
    else
      hub.replace(c, 0)
    end
    if x > 0
      a.replace(d, 0)
    else
      a.replace(hub, 0)
    end
    a.link(0).link(0).read(2)
    a.link(0).link(0).read(3)
    CODE
    with_series_projections(partial_projection_source(branch)) do |proof, reads|
      first, changed, repeated = reads
      proof.forwards[first].selections.map(&.guard.parameter_id).should eq([1])
      fresh = proof.forwards[changed]
      fresh.selections.map(&.guard.parameter_id).should contain(2)
      fresh.selection_origin.should be_nil
      fresh.selections.each_with_index { |_, index| fresh.selection_reuse(index).should be_nil }
      proof.forwards[repeated].selection_origin.should eq(changed)
    end
  end

  {0, 10}.each do |old_cut|
    it "combines the ranges of both incoming paths with the old cut at #{old_cut}" do
      branch = <<-CODE
    if z > 0
      hub.replace(b, 0)
    else
      hub.replace(c, 0)
    end
    if x > #{old_cut}
      a.replace(d, 0)
    else
      a.replace(hub, 0)
    end
    a.link(0).link(0).read(1)
    if x > 10
      a.replace(d, 0)
    else
      if x > 0
        if y > 0
          a.replace(hub, 0)
        else
          a.replace(d, 0)
        end
      else
        if y > 0
          a.replace(hub2, 0)
        else
          a.replace(hub, 0)
        end
      end
    end
    a.link(0).link(0).read(2)
    CODE
      with_series_projections(partial_projection_source(branch, third_input: true)) do |proof, reads|
        first, second = reads
        proof.forwards[first].selections.map(&.guard.parameter_id).should eq([3, 1])
        fresh = proof.forwards[second]
        choices = fresh.selections
        choices.map(&.guard.parameter_id).should eq([3, 2, 2, 1, 1])
        # Both y arms use the same z node. They agree on x <= 10, but
        # the reverse walk first encounters the stricter x <= 0 path.
        choices[1].high.should eq(0)
        choices[2].low.should eq(0)
        fresh.selection_reuse(0).try(&.producer.result_id).should eq(old_cut == 10 ? first.result_id : nil)
      end
    end
  end

  it "reuses only the surviving arm and shares one budget across reads" do
    branch = <<-CODE
    if x > 0
      hub.replace(b, 0)
    else
      hub.replace(c, 0)
    end
    a.replace(hub, 0)
    a.link(0).link(0).read(1)
    if y > 0
      a.replace(d, 0)
    else
      a.replace(hub, 0)
    end
    a.link(0).link(0).read(2)
    a.link(0).link(0).read(3)
    b_alias.step(1)
    a.link(0).link(0).read(4)
    barrier = ::Node.new(99)
    a.link(0).link(0).read(5)
    a.link(0).link(0).read(6)
    CODE
    with_series_projections(partial_projection_source(branch)) do |proof, reads|
      first, partial, repeated, changed, barrier, after_barrier = reads
      prior = proof.forwards[first]
      prior.selections.map(&.guard.parameter_id).should eq([1])
      current = proof.forwards[partial]
      current.selections.map(&.guard.parameter_id).should eq([1, 2])
      current.selection_origin.should be_nil
      current.selection_reuse(0).not_nil!.producer.should eq(first)
      live = [] of Int32
      current.each_selection { |_, index| live << index }
      live.should eq([1])
      proof.forwards[repeated].selection_origin.should eq(partial)
      # Updating b changes the x > 0 part of the surviving arm. A later
      # allocation also disallows every producer from before the barrier.
      {changed, barrier}.each do |op|
        fresh = proof.forwards[op]
        fresh.selection_origin.should be_nil
        fresh.selections.each_with_index { |_, index| fresh.selection_reuse(index).should be_nil }
      end
      proof.forwards[after_barrier].selection_origin.should eq(barrier)
      { {5, [false, false]}, {10, [true, false]}, {16, [true, true]} }.each do |budget, expected|
        AdamasV2::NativeInstanceOptimizationSchedule.partial_twice_for_spec(
          prior.projection_for_spec, current.projection_for_spec, budget).should eq(expected)
      end
    end
  end
end

describe "conditional writes to projected links" do
  {
    {"x > 10", true, true},
    {"x > 11", false, true},
    {"x > 10", true, false},
    {"x > 11", false, false},
    {"y > 10", false, false},
  }.each do |guard, reusable, single_axis|
    it "checks the live range for #{guard} with #{single_axis ? "one formal" : "two formals"}" do
      source = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-independent/main.cr"))
      start = source.index("    a.replace(d, 0)").not_nil!
      finish = source.index("  end\nend\n\nowner", start).not_nil!
      branch = <<-CODE
    hub.replace(b, 0)
    if x > 10
      a.replace(hub, 0)
    else
      a.replace(c, 0)
    end
    a.link(0).link(0).read(1)
    hub_alias = hub
    if #{guard}
      hub_alias.replace(b, 0)
    else
      hub_alias.replace(d, 0)
    end
    a.link(0).link(0).read(2)
    a.link(0).link(0).read(3)
    b_alias.step(1)
    a.link(0).link(0).read(6)
    hub_alias.replace(d, 0)
    a.link(0).link(0).read(4)
    a.link(0).link(0).read(5)
    CODE
      variant = source[0, start] + branch + "\n" + source[finish..]
      if single_axis
        variant = variant.sub("x : ::Int32, y : ::Int32", "x : ::Int32")
        variant = variant[0, variant.index("owner = Node.new").not_nil!] +
                  "owner = Node.new(10)\nputs(owner.local(11))\n"
      end
      program = build_foreign_graph_variant(variant)
      with_scalar_policy_manifest(PARTIAL_GRAPH_PROFILE) do |path|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
        ir = plan.method_irs.find! { |entry| entry.method.name == "local" }
        proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan,
          AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
        proof.scalarized?(ir).should be_true
        reads = ir.operations.select { |op| op.scalar_call.try(&.projection) }
        reads.size.should eq(6)
        first, after, repeated, scalar_write, changed, last = reads
        proof.forwards[first].selection_origin.try(&.result_id).should be_nil
        if reusable && single_axis
          projection = proof.forwards[first].projection_for_spec
          projection.size.should eq(1)
          # One select visits its root and both branches of each schedule.
          { {4, {false, false}}, {5, {true, false}}, {6, {true, false}}, {10, {true, true}} }.each do |budget, expected|
            AdamasV2::NativeInstanceOptimizationSchedule.compare_projection_twice_for_spec(projection, budget).should eq(expected)
          end
        end
        proof.forwards[after].selection_origin.try(&.result_id).should eq(reusable ? first.result_id : nil)
        root = reusable ? first : after
        proof.forwards[repeated].selection_origin.try(&.result_id).should eq(root.result_id)
        proof.forwards[scalar_write].selection_origin.try(&.result_id).should be_nil
        b_id = ir.allocations[1].result_id
        step = ir.operations.find! { |op| op.receiver_id == b_id && op.scalar_call.try { |call| call.target.method.name == "step" } }
        write = proof.forwards[step].leaf.operations.find!(&.kind.field_write?)
        b_definition = proof.forwards[scalar_write].selections.flat_map { |choice| [choice.high, choice.low] }
          .find! { |input| input.is_a?(AdamasV2::NativeInstanceFieldDefinition) && input.receiver_id == b_id }
          .as(AdamasV2::NativeInstanceFieldDefinition)
        assert_native_field_write(b_definition.source, step, write)
        proof.forwards[changed].selection_origin.try(&.result_id).should be_nil
        proof.forwards[last].selection_origin.try(&.result_id).should eq(changed.result_id)
      end
    end
  end

  it "refreshes dependencies when a different intermediate holder reaches the same leaf" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-guarded-write/main.cr"))
    source = source.sub("    hub.replace(b, 0)", "    hub.replace(b, 0)\n    d.replace(b, 0)")
      .sub("      hub.replace(b, 0)", "      a.replace(d, 0)")
      .sub("      hub.replace(d, 0)", "      a.replace(alternate, 0)")
      .sub("    a.link(0).link(0).read(2)", <<-CODE)
        a.link(0).link(0).read(2)
        d.replace(d, 0)
        a.link(0).link(0).read(3)
        CODE
    program = build_foreign_graph_variant(source)
    with_scalar_policy_manifest(PARTIAL_GRAPH_PROFILE) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      ir = plan.method_irs.find! { |entry| entry.method.name == "local" }
      proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan,
        AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
      reads = ir.operations.select { |op| op.scalar_call.try(&.projection) }
      reads.size.should eq(3)
      first, rewired, changed = reads
      proof.forwards[rewired].selection_origin.try(&.result_id).should eq(first.result_id)
      proof.forwards[changed].selection_origin.try(&.result_id).should be_nil
      proof.forwards[changed].selections.first.high.as(AdamasV2::NativeInstanceFieldDefinition)
        .receiver_id.should eq(ir.allocations.last.result_id)
    end
  end

  it "tracks disconnected live regions through a later alias write" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-independent/main.cr"))
    start = source.index("    a.replace(d, 0)").not_nil!
    finish = source.index("  end\nend\n\nowner", start).not_nil!
    branch = <<-CODE
    hub.replace(b, 0)
    if x > 10
      if y > 0
        a.replace(hub, 0)
      else
        a.replace(c, 0)
      end
    else
      if x > 0
        a.replace(c, 0)
      else
        a.replace(hub, 0)
      end
    end
    a.link(0).link(0).read(1)
    hub_alias = hub
    if x > 10
      if y > 0
        hub_alias.replace(b, 0)
      else
        hub_alias.replace(d, 0)
      end
    else
      if x > 0
        hub_alias.replace(d, 0)
      else
        hub_alias.replace(b, 0)
      end
    end
    a.link(0).link(0).read(2)
    if x > 0
      hub_alias.replace(b, 0)
    else
      hub_alias.replace(d, 0)
    end
    a.link(0).link(0).read(3)
    a.link(0).link(0).read(4)
    CODE
    program = build_foreign_graph_variant(source[0, start] + branch + "\n" + source[finish..])
    with_scalar_policy_manifest(PARTIAL_GRAPH_PROFILE) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      ir = plan.method_irs.find! { |entry| entry.method.name == "local" }
      proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan,
        AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
      proof.scalarized?(ir).should be_true
      reads = ir.operations.select { |op| op.scalar_call.try(&.projection) }
      reads.size.should eq(4)
      first, unchanged, changed, repeated = reads
      proof.forwards[unchanged].selection_origin.try(&.result_id).should eq(first.result_id)
      # The last write changes only the x <= 0 region, where the first path reaches hub.
      proof.forwards[changed].selection_origin.try(&.result_id).should be_nil
      proof.forwards[repeated].selection_origin.try(&.result_id).should eq(changed.result_id)
    end
  end
end

describe "conditional writes to projected scalar fields" do
  {"disjoint", "overlap", "merged guard", "else write", "zero cut"}.each do |variant|
    it "tracks the reaching definition for #{variant}" do
      source = File.read(File.join(__DIR__, "fixtures/instance-bridge-guarded-write/scalar.cr"))
      case variant
      when "overlap"
        source = source.sub("b.change(10)", "b.change(9)")
      when "merged guard"
        # The second condition observes a phi, not the original formal.
        # At 10 the first change makes the second write reachable.
        source = source.sub("    a.link(0).read(1)", "    b.change(1)\n    a.link(0).read(1)")
      when "else write"
        source = source.sub("@value = @value + delta", "@value + delta")
          .sub("@value &+ delta", "@value = @value &+ delta")
      when "zero cut"
        source = source.sub("@value > delta", "@value > 0").sub("value > 10", "value > 0")
      end
      source = source.sub("    a.link(0).read(2)", "    a.link(0).read(2)\n    a.link(0).read(3)")
      program = build_foreign_graph_variant(source)
      with_scalar_policy_manifest(PARTIAL_GRAPH_PROFILE) do |path|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
        ir = plan.method_irs.find! { |entry| entry.method.name == "local" }
        proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan,
          AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields,
          max_escape_operations: 256, max_field_operations: 256)
        proof.scalarized?(ir).should be_true
        reads = ir.operations.select { |op| op.scalar_call.try(&.projection) }
        reads.size.should eq(3)
        first, after, repeated = reads
        reusable = variant == "disjoint" || variant == "zero cut"
        proof.forwards[after].selection_origin.try(&.result_id).should eq(reusable ? first.result_id : nil)
        root = reusable ? first : after
        proof.forwards[repeated].selection_origin.try(&.result_id).should eq(root.result_id)
      end
    end
  end
end

describe "parameters forwarded to nested scalar calls" do
  it "seals the exact parameter of each call" do
    project = File.realpath(File.expand_path("fixtures/instance-stack-forwarded-arguments", __DIR__))
    _, program = build_instance_program(project, "forwarded-arguments")
    issue = ->(ir : AdamasV2::ProjectNativeInstanceMethodIR, index : Int32, argument : Int32 | AdamasV2::ProjectNativeInstanceIRFormal) do
      ops = ir.operations.dup
      op = ops[index]
      ops[index] = AdamasV2::ProjectNativeInstanceIROperation.forge_for_spec(
        op.kind, op.result_id, op.receiver_id, nil, nil, nil, nil, op.source, call: op.scalar_call.not_nil!.copy_with(argument: argument))
      AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, ops)
    end
    irs = %w(both last triple).map { |name| program.method_irs.find! { |ir| ir.method.name == name } }
    both, last, triple = irs
    expected = {both => ["second", "second", "first"], last => ["third"], triple => ["value", "value"]}
    expected.each do |ir, names|
      calls = ir.operations.each_index.select { |index| !ir.operations[index].scalar_call.nil? }.to_a
      calls.map { |index| ir.operations[index].scalar_call.not_nil!.argument.as(AdamasV2::ProjectNativeInstanceIRFormal).parameter.not_nil!.name }
        .should eq(names)
      calls.each do |index|
        sealed = ir.operations[index].scalar_call.not_nil!.argument.as(AdamasV2::ProjectNativeInstanceIRFormal)
        issue.call(ir, index, sealed)
        # Every other parameter of these methods, the receiver and a literal.
        wrong = irs.flat_map(&.formals).reject(&.same?(sealed))
        wrong.size.should eq(8)
        wrong.each do |formal|
          expect_raises(ArgumentError, /exact constructed receiver/) { issue.call(ir, index, formal) }
        end
        expect_raises(ArgumentError, /exact constructed receiver/) { issue.call(ir, index, sealed.value_id) }
      end
    end
    # A literal stays a literal.
    nested = program.method_irs.find! { |ir| ir.method.name == "nested" }
    index = nested.operations.index! { |op| op.scalar_call.try(&.argument) == 2 }
    issue.call(nested, index, 2)
    expect_raises(ArgumentError, /exact constructed receiver/) { issue.call(nested, index, nested.formals.last) }
  end

  it "does not take a forwarded bound for a fixed cut" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-guarded-write/scalar.cr"))
      .sub("local(value : ::Int32)", "local(value : ::Int32, limit : ::Int32)")
      .sub("if value > 10", "if value > 0")
      .sub("    a.link(0).read(2)", "    a.link(0).read(2)\n    a.link(0).read(3)")
    source = source.split("puts(owner.local(9))", 2).first + "puts(owner.local(9, 0))\n"
    # At -2 and -5 the write reaches the object that the first read selects.
    {"0" => 0, "limit" => nil, "value" => nil, "limit + 0" => nil, "0 + 0" => nil}.each do |bound, origin|
      origins = series_selection_origins(source.sub("b.change(10)", "b.change(#{bound})"))
      origins.should eq([nil, origin, origin || 1])
    end
  end
end

describe "arguments computed for nested calls" do
  it "seals the operator, operands and source of each argument" do
    project = File.realpath(File.expand_path("fixtures/instance-stack-computed-arguments", __DIR__))
    _, program = build_instance_program(project, "computed-arguments")
    argument_type = AdamasV2::ProjectNativeInstanceIRFactoryArgument
    # A call takes the new argument at the given place, or as its only one.
    issue = ->(ir : AdamasV2::ProjectNativeInstanceMethodIR, index : Int32, place : Int32?, argument : AdamasV2::ProjectNativeInstanceIRScalarArgument) do
      ops = ir.operations.dup
      op = ops[index]
      if place
        arguments = op.factory_call.not_nil!.to_a
        arguments[place] = argument_type.new(nil, argument)
        factory = AdamasV2::ProjectNativeInstanceIRFactoryCall.new(op.factory_call.not_nil!.target, arguments)
      else
        call = op.scalar_call.not_nil!.copy_with(argument: argument)
      end
      ops[index] = AdamasV2::ProjectNativeInstanceIROperation.forge_for_spec(
        op.kind, op.result_id, op.receiver_id, nil, nil, nil, nil, op.source, call: call, factory: factory)
      AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, ops)
    end
    sites = [] of {AdamasV2::ProjectNativeInstanceMethodIR, Int32, Int32?, AdamasV2::ProjectNativeInstanceIRComputedArgument}
    program.method_irs.each do |ir|
      ir.operations.each_with_index do |op, index|
        argument = op.scalar_call.try(&.argument)
        sites << {ir, index, nil, argument} if argument.is_a?(AdamasV2::ProjectNativeInstanceIRComputedArgument)
        op.factory_call.try &.each_with_index do |passed, place|
          scalar = passed.scalar
          sites << {ir, index, place, scalar} if scalar.is_a?(AdamasV2::ProjectNativeInstanceIRComputedArgument)
        end
      end
    end
    names = ->(operand : Int32 | AdamasV2::ProjectNativeInstanceIRFormal) do
      operand.is_a?(Int32) ? operand : operand.parameter.not_nil!.name
    end
    sums = sites.select { |ir, _, _, _| ir.method.name == "sums" }.map { |_, _, _, argument| {names.call(argument.left), argument.kind.to_s, names.call(argument.right)} }
    sums.should eq([
      {"value", "CheckedAddInt32", 1}, {2, "CheckedAddInt32", "value"}, {"value", "CheckedAddInt32", -3},
      {"value", "CheckedAddInt32", "value"}, {4, "CheckedAddInt32", 5}, {"value", "WrappingSubtractInt32", 6},
    ])
    sites.count { |_, _, place, _| !place.nil? }.should eq(6)
    bindings = sites.map { |_, _, _, argument| argument.core_binding }.uniq!(&.operation)
    bindings.size.should eq(3)

    sites.each do |ir, index, place, sealed|
      issue.call(ir, index, place, sealed)
      message = place ? /factory arguments must match/ : /exact constructed receiver/
      other = sites.find! { |_, _, _, argument| argument.source != sealed.source }[3]
      foreign = sites.find! { |owner, _, _, _| !owner.same?(ir) }[0].formals.last
      wrong = [7777, ir.formals.last, sealed.left, sealed.right, other, sealed.copy_with(source: other.source)] of AdamasV2::ProjectNativeInstanceIRScalarArgument
      (ir.formals + [foreign, 7777]).each do |operand|
        wrong << sealed.copy_with(left: operand) unless operand == sealed.left
        wrong << sealed.copy_with(right: operand) unless operand == sealed.right
      end
      wrong << sealed.copy_with(left: sealed.right, right: sealed.left) unless sealed.left == sealed.right
      bindings.each { |binding| wrong << sealed.copy_with(core_binding: binding) unless binding.operation == sealed.core_binding.operation }
      wrong.each do |argument|
        expect_raises(ArgumentError, message) { issue.call(ir, index, place, argument) }
      end
    end
  end
end

describe "factory calls in Int32 methods" do
  it "seals the exact receiver, target, arguments and result of each call" do
    project = File.realpath(File.expand_path("fixtures/instance-stack-method-factories", __DIR__))
    _, program = build_instance_program(project, "method-factories")
    operation = AdamasV2::ProjectNativeInstanceIROperation
    call_type = AdamasV2::ProjectNativeInstanceIRFactoryCall
    argument_type = AdamasV2::ProjectNativeInstanceIRFactoryArgument
    holds, linked = %w(holds linked).map { |name| program.method_irs.find! { |ir| ir.method.name == name } }
    replace = ->(ir : AdamasV2::ProjectNativeInstanceMethodIR, index : Int32, op : AdamasV2::ProjectNativeInstanceIROperation) do
      ops = ir.operations.dup
      ops[index] = op
      AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, ops)
    end
    forge = ->(op : AdamasV2::ProjectNativeInstanceIROperation, call : AdamasV2::ProjectNativeInstanceIRFactoryCall) do
      operation.forge_for_spec(op.kind, op.result_id, op.receiver_id, nil, nil, nil, nil, op.source, factory: call)
    end
    calls = holds.operations.each_index.select { |index| holds.operations[index].kind.call_factory? }.to_a
    sealed = calls.map { |index| holds.operations[index].factory_call.not_nil! }
    sealed.map(&.target.method.name).should eq(%w(join join build))
    leaf, twig, seed = holds.allocations.map(&.result_id.not_nil!)
    near, far, made = calls.map { |index| holds.operations[index].result_id.not_nil! }
    calls.map { |index| holds.operations[index].receiver_id }.should eq([seed, near, leaf])
    # The parameters are the receiver, other and value, in this order.
    value = holds.formals[2]
    sealed.map(&.map { |argument| {argument.reference_id, argument.scalar} }).should eq([[{leaf, nil}, {nil, value}], [{1, nil}, {nil, 33}], [{nil, 34}]])

    message = /factory arguments must match/
    calls.each_with_index do |index, position|
      op = holds.operations[index]
      call = sealed[position]
      replace.call(holds, index, forge.call(op, call_type.new(call.target, call.to_a))).root_slot_count.should eq(holds.root_slot_count)
      call.each_with_index do |argument, place|
        [argument_type.new(nil), argument_type.new(0), argument_type.new(2), argument_type.new(twig), argument_type.new(made), argument_type.new(far),
         argument_type.new(nil, 35), argument_type.new(nil, holds.formals[1]),
         argument_type.new(argument.reference_id || leaf, argument.scalar || 35)].each do |wrong|
          arguments = call.to_a
          arguments[place] = wrong
          expect_raises(ArgumentError, message) { replace.call(holds, index, forge.call(op, call_type.new(call.target, arguments))) }
        end
      end
      [call.to_a[0...-1], call.to_a + [argument_type.new(nil, 1)]].each do |arguments|
        expect_raises(ArgumentError, message) { replace.call(holds, index, forge.call(op, call_type.new(call.target, arguments))) }
      end
      other = position == 2 ? "pick" : "build"
      target = program.method_irs.find! { |ir| ir.method.name == other }
      expect_raises(ArgumentError, "a factory call requires a method that returns a new object") do
        replace.call(holds, index, forge.call(op, call_type.new(target, call.to_a)))
      end
      source = holds.operations[calls[position - 1]].source
      [{op.result_id.not_nil! + 1, op.receiver_id, op.source}, {op.result_id, twig, op.source}, {op.result_id, op.receiver_id, source}].each do |result, receiver, handle|
        expect_raises(ArgumentError, "factory call must use its exact receiver, result and source") do
          replace.call(holds, index, operation.forge_for_spec(op.kind, result, receiver, nil, nil, nil, nil, handle, factory: call))
        end
      end
      # The kind and the payload always come together.
      [{op.kind, nil}, {AdamasV2::ProjectNativeInstanceIROperationKind::CallInt32, call}].each do |kind, payload|
        expect_raises(ArgumentError, "a factory call needs its own operation") do
          replace.call(holds, index, operation.forge_for_spec(kind, op.result_id, op.receiver_id, nil, nil, nil, nil, op.source, factory: payload))
        end
      end
    end

    # A call can also drop out or take the place of a construction.
    ops = holds.operations.reject(&.same?(holds.operations[calls.last]))
    expect_raises(ArgumentError) { AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(holds, ops) }
    picks = linked.operations.compact_map(&.factory_call).map(&.target)
    picks.map(&.returned_allocation_index).should eq([nil, 0])
    linked.shared_root_offset.should eq(3 + 2 + 1)
    linked.root_slot_count.should eq(3 + 2 + 1 + 2)
  end

  it "seals the factory calls and the returned object of a factory" do
    project = File.realpath(File.expand_path("fixtures/instance-stack-nested-factories", __DIR__))
    _, program = build_instance_program(project, "nested-factories")
    operation = AdamasV2::ProjectNativeInstanceIROperation
    call_type = AdamasV2::ProjectNativeInstanceIRFactoryCall
    methods = program.method_irs.to_h { |ir| {ir.method.name, ir} }
    either = methods["either"]
    replace = ->(ir : AdamasV2::ProjectNativeInstanceMethodIR, index : Int32, op : AdamasV2::ProjectNativeInstanceIROperation) do
      ops = ir.operations.dup
      ops[index] = op
      AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, ops)
    end
    calls = either.operations.each_index.select { |index| either.operations[index].kind.call_factory? }.to_a
    sealed = calls.map { |index| either.operations[index].factory_call.not_nil! }
    sealed.map(&.target.method.name).should eq(%w(join build grow))
    seed, twig, first, second = either.allocations.map(&.result_id.not_nil!)
    near, late, grown = calls.map { |index| either.operations[index].result_id.not_nil! }
    calls.map { |index| either.operations[index].receiver_id }.should eq([first, seed, twig])
    sealed.map(&.map(&.reference_id)).should eq([[seed, nil], [nil], [late, nil]])
    calls.each_with_index do |index, position|
      op = either.operations[index]
      call = sealed[position]
      issue = ->(result : Int32?, receiver : Int32?, target : AdamasV2::ProjectNativeInstanceMethodIR) do
        payload = call_type.new(target, call.to_a)
        replace.call(either, index, operation.forge_for_spec(op.kind, result, receiver, nil, nil, nil, nil, op.source, factory: payload))
      end
      issue.call(op.result_id, op.receiver_id, call.target).shared_root_offset.should eq(either.shared_root_offset)
      expect_raises(ArgumentError, "factory call must use its exact receiver, result and source") { issue.call(op.result_id, second, call.target) }
      expect_raises(ArgumentError, "a factory call requires a method that returns a new object") { issue.call(op.result_id, op.receiver_id, methods["twice"]) }
      expect_raises(ArgumentError) { AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(either, either.operations.reject(&.same?(op))) }
    end

    # The result cannot change to an object that another factory made.
    returned = either.operations.last
    choice = returned.return_choice.not_nil!
    {choice.then_id, choice.else_id}.should eq({second, first})
    twice = methods["twice"]
    result = twice.operations.last
    result.left_id.should eq(twice.allocations.first.result_id)
    twice.operations.compact_map(&.factory_call).size.should eq(2)
    twice.operations.select(&.kind.call_factory?).each do |op|
      expect_raises(ArgumentError) do
        replace.call(twice, twice.operations.size - 1, operation.forge_for_spec(result.kind, nil, nil, op.result_id, nil, nil, nil, result.source))
      end
    end
    near.should be < late
    late.should be < grown
  end
end

private def series_selection_origins(source : String)
  with_series_projections(source, 4096) do |proof, reads|
    return reads.map do |read|
      if origin = proof.forwards[read].selection_origin
        reads.index!(origin)
      end
    end
  end
end

describe "range proofs across conditional write series" do
  {true, false}.each do |observe_middle|
    {10, 11}.each do |threshold|
      it "checks restoration above #{threshold} with middle read #{observe_middle}" do
        source = File.read(File.join(__DIR__, "fixtures/instance-bridge-compensating-writes/main.cr"))
        source = source.sub("    a.link(0).link(0).read(2)\n", "") unless observe_middle
        source = source.sub("if value > 10\n      hub.replace(b, 0)", "if value > #{threshold}\n      hub.replace(b, 0)")
          .sub("    a.link(0).link(0).read(3)", "    a.link(0).link(0).read(3)\n    a.link(0).link(0).read(4)")
        origins = series_selection_origins(source)
        changed = observe_middle ? 2 : 1
        origins.size.should eq(changed + 2)
        origins.first(changed).all?(&.nil?).should be_true
        origins[changed].should eq(threshold == 10 ? 0 : nil)
        origins.last.should eq(threshold == 10 ? 0 : changed)
      end
    end
  end

  it "remembers an earlier selection when the middle read needs no select" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-compensating-writes/main.cr"))
      .sub("      hub.replace(d, 0)", "      hub.replace(c, 0)")
    series_selection_origins(source).should eq([nil, nil, 0])
  end

  it "rejects restoration guarded by another formal at the same threshold" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-compensating-writes/main.cr"))
      .sub("local(value : ::Int32)", "local(value : ::Int32, other : ::Int32)")
      .sub("if value > 10\n      hub.replace(b, 0)", "if other > 10\n      hub.replace(b, 0)")
    source = source.split("puts(owner.local(10))", 2).first + "puts(owner.local(11, 10))\n"
    series_selection_origins(source).should eq([nil, nil, nil])
  end

  it "refreshes dependencies after two other selections and a change of holder" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-compensating-writes/main.cr"))
    source = source.sub("    hub.replace(b, 0)", "    hub.replace(b, 0)\n    d.replace(b, 0)\n    d_alias = d")
    # The high arm visits b, d, hub and b again, now via d instead of hub.
    # Changing d.link through its alias must invalidate the revived proof.
    source = source.sub("if value > 10\n      hub.replace(b, 0)", "if value > 10\n      hub.replace(hub, 0)")
      .sub("    a.link(0).link(0).read(3)", <<-CODE)
        a.link(0).link(0).read(3)
        if value > 10
          a.replace(d, 0)
        else
          a.replace(alternate, 0)
        end
        a.link(0).link(0).read(4)
        d_alias.replace(a, 0)
        a.link(0).link(0).read(5)
        a.link(0).link(0).read(6)
    CODE
    series_selection_origins(source).should eq([nil, nil, nil, 0, nil, 4])
  end

  it "charges every suspended selection against the same 32-definition limit" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-compensating-writes/main.cr"))
    start = source.index("    hub.replace(b, 0)").not_nil!
    finish = source.index("  end\nend\n\nowner", start).not_nil!
    # Seventeen different selections with two maps apiece. Only the first
    # sixteen fit. The overflow read must neither evict nor alias a producer.
    choices = [] of String
    nodes = %w(b c d hub alternate)
    nodes.each do |high|
      nodes.each do |low|
        next if high == low
        choices << "    if value > 10\n      a.replace(#{high}, 0)\n    else\n      a.replace(#{low}, 0)\n    end\n    a.link(0).read(1)"
      end
    end
    body = choices.first(17) + ["    a.link(0).read(2)", choices[0], choices[15]]
    # The seventeenth choice misses each of the 16 producers. Even the
    # shortest mismatch visits both selectors and one pair of leaves.
    # After exhausting the method budget, even choice zero needs a fresh read.
    misses = AdamasV2::ProjectNativeInstanceLinkStates::MAX_TRANSFER_VISITS // (16 * 3) + 1
    body << choices[16]
    misses.times { body << "    a.link(0).read(2)" }
    body << choices[0]
    origins = series_selection_origins(source[0, start] + body.join("\n") + "\n" + source[finish..])
    origins.size.should eq(22 + misses)
    origins.first(18).all?(&.nil?).should be_true
    origins[18, 2].should eq([0, 15])
    origins[20..].all?(&.nil?).should be_true
  end
end

private def with_legacy_root_policy_manifest(&block : String ->) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-legacy-roots") do |scratch|
    manifest = JSON.parse(File.read(AdamasV2::SpecSupport.toolchain_manifest_path))
    policy = manifest["native_instance_runtime"].as_h["root_policy"].as_h
    policy["id"] = JSON::Any.new("registered-static-root-table-store-reload-after-may-collect-v1")
    path = File.join(scratch, "toolchain-manifest.json")
    File.write(path, manifest.to_json)
    yield path
  end
end

private def proof_order_root_scaling_ir(count : Int32, manifest_path : String = AdamasV2::SpecSupport.toolchain_manifest_path) : NamedTuple(ir: String, symbol: String)
  template = File.read(File.join(__DIR__, "fixtures/instance-bridge-proof-order/main.cr"))
  definitions = template.split("owner = Node.new", 2).first
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-root-scaling") do |scratch|
    examples = template.lines.select(&.starts_with?("puts(owner.local("))
    examples.size.should eq(6)
    calls = (0...count).map { |index| examples[index % examples.size] }.join("\n") + "\n"
    File.write(File.join(scratch, "main.cr"), definitions + "owner = Node.new(0)\n" + calls)
    _, program = build_instance_program(scratch, "native-root-scaling")
    facts = AdamasV2::NativeInstanceRuntimeFacts.load(manifest_path)
    plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
    method_ir = plan.method_irs.find! { |entry| entry.method.name == "local" }
    method_ir.allocation_count.should eq(6)
    plan.root_slot_count.should eq(1 + 6 * count)
    {ir: AdamasV2::LLVMNativeInstanceEmitter.emit(plan), symbol: plan.method_symbol(method_ir)}
  end
end

describe "native instance root maintenance scaling" do
  it "uses only surviving slots when a returned cycle shares the table with virtual locals" do
    source = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr"))
    program = build_foreign_graph_variant(source + <<-CRYSTAL

      three = owner.local(21)
      four = owner.local(31)
      puts(three.read(1))
      puts(four.read(1))
      CRYSTAL
    )
    with_scalar_policy_manifest(PARTIAL_GRAPH_PROFILE) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      plan.root_slot_count.should eq(25)
      # Each factory retains the three-node cycle and retires three private objects.
      ir = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
      ir.should contain("@instance_roots = internal global [13 x ptr]")
      ir.should_not contain("@instance_republish_roots")
      ir.should_not contain("@instance_reload_roots")
      # The surviving three-node cycle is published once per call. Virtual
      # allocations do not acquire root slots or trigger synthetic traffic.
      ir.scan(/store volatile ptr %value_\d+, ptr %result_root(?:_\d+)?\n/).size.should eq(3)
      ir.scan(/store volatile ptr %allocated_\d+, ptr %root_slot_\d+\n/).size.should eq(1)
      factory = plan.method_irs.find! { |entry| entry.method.name == "local" }
      bases = ir.scan(/call void @#{plan.method_symbol(factory)}\([^\n]+, ptr %root_slot_(\d+)\)/)
      bases.map(&.[1].to_i).should eq([1, 4, 7, 10])
      proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
      reads = program.invocations.select do |call|
        call.method_ir.method.name == "read" &&
          call.receiver.is_a?(AdamasV2::ProjectNativeInstanceResultRef) &&
          !plan.invocation_result_root_slot(call.receiver.as(AdamasV2::ProjectNativeInstanceResultRef).value_id).nil?
      end
      reads.size.should eq(4)
      reads.each do |call|
        result = call.receiver.as(AdamasV2::ProjectNativeInstanceResultRef)
        original = plan.invocation_result_root_slot(result.value_id).not_nil!
        slot = proof.physical_root_slot(original)
        # Reload the live returned object at its use, including objects that
        # survived later allocations and the removal of interleaved locals.
        ir.should contain("%receiver_#{call.result_id} = load volatile ptr, ptr %root_slot_#{slot}\n")
        ir.should contain("call i32 @#{plan.method_symbol(call.method_ir)}(ptr %receiver_#{call.result_id},")
      end
    end
  end

  it "publishes each physical allocation once and reloads roots at actual uses" do
    sizes = {6, 18, 108}
    outputs = sizes.map { |count| proof_order_root_scaling_ir(count) }
    bytes = outputs.map { |output| output[:ir].bytesize }
    lines = outputs.map { |output| output[:ir].count('\n') }
    # Allow decimal identifier growth while rejecting quadratic prefix expansion.
    (bytes[2] - bytes[1]).should be <= (bytes[1] - bytes[0]) * 10,
      "IR bytes for #{sizes}: #{bytes}"
    (lines[2] - lines[1]).should be <= (lines[1] - lines[0]) * 10,
      "IR lines for #{sizes}: #{lines}"

    outputs.each_with_index do |output, index|
      ir = output[:ir]
      count = sizes[index]
      ir.should_not contain("@instance_republish_roots")
      ir.should_not contain("@instance_reload_roots")
      ir.should_not contain("%pre_root_")
      ir.should_not contain("%post_root_")
      # Six allocations occur inside the callee for each dynamic invocation.
      # Each has exactly one destination, including the five offset roots.
      method = ir.match(/define internal [^\n]+ @#{output[:symbol]}\([^\n]+\) \{\n.*?\n\}/m).not_nil![0]
      stores = method.scan(/store volatile ptr (%value_\d+), ptr (%result_root(?:_\d+)?)\n/)
      stores.size.should eq(6)
      stores.map(&.[1]).uniq.size.should eq(6)
      offsets = method.scan(/(%result_root_\d+) = getelementptr inbounds ptr, ptr %result_root, i64 (\d+)\n/)
      offsets.map(&.[2].to_i).should eq((1...6).to_a)
      stores.map(&.[2]).should eq(["%result_root"] + offsets.map(&.[1]))
      ir.scan(/store volatile ptr %allocated_\d+, ptr %root_slot_\d+\n/).size.should eq(1)
      ir.scan(/store volatile ptr /).size.should eq(7)
      ir.scan(/load volatile ptr,/).size.should eq(count)
      receivers = ir.scan(/(%receiver_\d+) = load volatile ptr, ptr %root_slot_0\n/).map(&.[1])
      calls = ir.scan(/call i32 @#{output[:symbol]}\(ptr (%receiver_\d+), [^\n]+, ptr %root_slot_(\d+)\)/)
      calls.map(&.[1]).should eq(receivers)
      calls.map(&.[2].to_i).should eq(Array.new(count) { |i| 1 + 6 * i })
    end
  end

  it "retains the explicit prefix walk for the v1 runtime contract" do
    with_legacy_root_policy_manifest do |path|
      output = proof_order_root_scaling_ir(6, path)
      ir = output[:ir]
      ir.should contain("define internal void @instance_republish_roots(i64 %count) noinline {")
      ir.should contain("define internal void @instance_reload_roots(i64 %count) noinline {")
      ir.scan(/call void @instance_republish_roots\(i64 (\d+)\)/).map(&.[1].to_i).should eq([13, 19, 25, 31])
      ir.scan(/call void @instance_reload_roots\(i64 (\d+)\)/).map(&.[1].to_i).should eq([13, 19, 25, 31, 37])
    end
  end
end

private LAST_USE_ROOT_POLICY = "registered-static-root-table-last-use-v3"

private def with_last_use_root_policy(profile : String? = nil, policy : String = LAST_USE_ROOT_POLICY, &block : String ->) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-last-use-roots") do |scratch|
    manifest = JSON.parse(File.read(AdamasV2::SpecSupport.toolchain_manifest_path))
    runtime = manifest["native_instance_runtime"].as_h
    runtime["root_policy"].as_h["id"] = JSON::Any.new(policy)
    runtime["profile_id"] = JSON::Any.new(profile) if profile
    path = File.join(scratch, "toolchain-manifest.json")
    File.write(path, manifest.to_json)
    yield path
  end
end

private def last_use_main(ir : String) : String
  ir.split("define i32 @main()", 2).last
end

private def root_clear(slot : Int32) : String
  "  store volatile ptr null, ptr %root_slot_#{slot}\n"
end

private REUSABLE_ROOT_POLICY = "registered-static-root-table-reuse-v4"

private def projected_call_roots(plan, proof, call) : Array(Int32)
  first = plan.invocation_root_slot(call.result_id).not_nil!
  (0...call.method_ir.allocation_count).compact_map { |offset| proof.projected_root_slot(first + offset) }.to_a
end

describe "reusable native root slots" do
  it "bounds the table across repeated allocating scalar calls while retaining the owner" do
    with_last_use_root_policy(policy: REUSABLE_ROOT_POLICY) do |path|
      {6, 18, 108}.each do |count|
        output = proof_order_root_scaling_ir(count, path)
        ir = output[:ir]
        main = last_use_main(ir)
        ir.should contain("@instance_roots = internal global [7 x ptr]")
        calls = main.scan(/call i32 @#{output[:symbol]}\(ptr (%receiver_\d+), [^\n]+, ptr %root_slot_(\d+)\)/)
        calls.size.should eq(count)
        calls.map(&.[2].to_i).uniq.size.should eq(1)
        base = calls.first[2].to_i
        base.should_not eq(0)
        receivers = main.scan(/(%receiver_\d+) = load volatile ptr, ptr %root_slot_0\n/)
        receivers.map(&.[1]).should eq(calls.map(&.[1]))
        calls.each_with_index do |call, index|
          after_call = main[call.end(0)...(index + 1 < count ? calls[index + 1].begin(0) : main.size)]
          6.times { |offset| after_call.scan(root_clear(base + offset)).size.should eq(1) }
          if index + 1 < count
            after_call.should_not contain(root_clear(0))
          else
            after_call.should contain(root_clear(0))
          end
        end
      end
    end
  end

  it "keeps simultaneous generations distinct and reuses a released generation" do
    template = File.read(File.join(__DIR__, "fixtures/instance-bridge-stack-trial/main.cr"))
    definitions = template.split("owner = Counter.new", 2).first
    source = definitions + <<-CRYSTAL
      owner = Counter.new(7)
      first = owner.fresh(11)
      second = owner.fresh(37)
      puts(first.bump(1))
      third = owner.fresh(71)
      puts(second.bump(1))
      puts(third.bump(1))
      puts(owner.bump(1))
      CRYSTAL
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("root-reuse-generations") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      _, program = build_instance_program(scratch, "root-reuse-generations")
      with_last_use_root_policy(policy: REUSABLE_ROOT_POLICY) do |path|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
        mode = AdamasV2::NativeInstanceOptimizationMode::Direct
        proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, mode)
        owner = proof.physical_root_slot(plan.construction_root_slot(program.constructions.first.logical_object_id))
        factories = program.invocations.select { |call| call.method_ir.method.name == "fresh" }
        slots = factories.map { |call| projected_call_roots(plan, proof, call).first }
        slots.size.should eq(3)
        [owner, slots[0], slots[1]].uniq.size.should eq(3)
        [owner, slots[1], slots[2]].uniq.size.should eq(3)
        slots[2].should eq(slots[0])
        proof.physical_root_count.should eq(3)
        main = last_use_main(AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode))
        bumps = program.invocations.select { |call| call.method_ir.method.name == "bump" }
        bumps.size.should eq(4)
        [slots[0], slots[1], slots[2], owner].each_with_index do |slot, index|
          call = bumps[index]
          load = main.index("%receiver_#{call.result_id} = load volatile ptr, ptr %root_slot_#{slot}").not_nil!
          use = main.index("%value_#{call.result_id} = call i32").not_nil!
          load.should be < use
        end
        first_use = main.index("%value_#{bumps[0].result_id} = call i32").not_nil!
        cleared = main.index(root_clear(slots[0])).not_nil!
        third_call = main.index("ptr %root_slot_#{slots[2]})\n", cleared).not_nil!
        first_use.should be < cleared
        cleared.should be < third_call
        main.scan(root_clear(slots[0])).size.should eq(2)
      end
    end
  end

  it "does not reuse a receiver's slot inside its final allocating call" do
    template = File.read(File.join(__DIR__, "fixtures/instance-bridge-stack-trial/main.cr"))
    definitions = template.split("owner = Counter.new", 2).first
    source = definitions + <<-CRYSTAL
      owner = Counter.new(7)
      result = owner.fresh(11)
      puts(result.bump(1))
      next_owner = Counter.new(23)
      puts(next_owner.bump(1))
      CRYSTAL
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("root-reuse-final-call") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      _, program = build_instance_program(scratch, "root-reuse-final-call")
      with_last_use_root_policy(policy: REUSABLE_ROOT_POLICY) do |path|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
        proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::Direct)
        first, next_owner = program.constructions
        factory = program.invocations.find! { |call| call.method_ir.method.name == "fresh" }
        receiver_slot = proof.physical_root_slot(plan.construction_root_slot(first.logical_object_id))
        result_slot = projected_call_roots(plan, proof, factory).first
        next_slot = proof.physical_root_slot(plan.construction_root_slot(next_owner.logical_object_id))
        receiver_slot.should_not eq(result_slot)
        [receiver_slot, result_slot].should contain(next_slot)
        proof.physical_root_count.should eq(2)
        main = last_use_main(AdamasV2::LLVMNativeInstanceEmitter.emit(plan))
        call_line = main.index("ptr %root_slot_#{result_slot})\n").not_nil!
        clear = main.index(root_clear(receiver_slot)).not_nil!
        next_allocation = main.index("%allocated_#{next_owner.logical_object_id} =").not_nil!
        call_line.should be < clear
        clear.should be < next_allocation
      end
    end
  end

  it "coalesces adjacent released single slots for a wider allocating call" do
    template = File.read(File.join(__DIR__, "fixtures/instance-bridge-stack-trial/main.cr"))
    definitions = template.split("owner = Counter.new", 2).first.sub("  def bump", <<-CRYSTAL)
        def pair(value : ::Int32) : ::Int32
          a = ::Counter.new(value)
          b = ::Counter.new(value)
          a.bump(1)
          b.bump(2)
        end

        def bump
      CRYSTAL
    source = definitions + <<-CRYSTAL
      owner = Counter.new(7)
      first = Counter.new(11)
      second = Counter.new(37)
      puts(first.bump(1))
      puts(second.bump(1))
      puts(owner.pair(71))
      puts(owner.bump(1))
      CRYSTAL
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("root-reuse-adjacent") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      _, program = build_instance_program(scratch, "root-reuse-adjacent")
      with_last_use_root_policy(policy: REUSABLE_ROOT_POLICY) do |path|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
        proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::Direct)
        owner, first, second = program.constructions.map { |entry| proof.physical_root_slot(plan.construction_root_slot(entry.logical_object_id)) }
        {owner, first, second}.should eq({0, 1, 2})
        pair = program.invocations.find! { |call| call.method_ir.method.name == "pair" }
        pair.method_ir.allocation_count.should eq(2)
        projected_call_roots(plan, proof, pair).should eq([first, second])
        proof.physical_root_count.should eq(3)
        main = last_use_main(AdamasV2::LLVMNativeInstanceEmitter.emit(plan))
        pair_call = main.index("call i32 @#{plan.method_symbol(pair.method_ir)}(").not_nil!
        [first, second].each { |slot| main.index(root_clear(slot)).not_nil!.should be < pair_call }
        main.index(root_clear(owner)).not_nil!.should be > pair_call
      end
    end
  end

  it "reuses compacted contiguous graph ranges after their last reads" do
    template = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr"))
    definitions = template.split("owner = Node.new", 2).first
    program = build_foreign_graph_variant(definitions + <<-CRYSTAL)
      owner = Node.new(10)
      one = owner.local(11)
      two = owner.local(71)
      puts(one.read(1))
      puts(one.link(0).read(1))
      puts(one.link(0).link(0).read(1))
      three = owner.local(31)
      puts(two.read(1))
      puts(two.link(0).read(1))
      puts(two.link(0).link(0).read(1))
      puts(three.read(1))
      puts(three.link(0).read(1))
      puts(three.link(0).link(0).read(1))
      puts(owner.read(1))
      CRYSTAL
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, REUSABLE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
      proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, mode)
      calls = program.invocations.select { |call| call.method_ir.method.name == "local" }
      groups = calls.map { |call| projected_call_roots(plan, proof, call) }
      groups.size.should eq(3)
      groups.each do |group|
        group.size.should eq(3)
        group.should eq((group.first...(group.first + 3)).to_a)
      end
      (groups[0] & groups[1]).should be_empty
      (groups[1] & groups[2]).should be_empty
      groups[2].should eq(groups[0])
      proof.physical_root_count.should eq(7)
      main = last_use_main(AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode))
      symbol = plan.method_symbol(calls.first.method_ir)
      bases = main.scan(/call void @#{symbol}\([^\n]+, ptr %root_slot_(\d+)\)/).map(&.[1].to_i)
      bases.should eq(groups.map(&.first))
      reads = program.invocations.select { |call| call.method_ir.method.name == "read" }
      first_last_read = main.index("%value_#{reads[2].result_id} = call i32").not_nil!
      third_call = main.index("ptr %root_slot_#{groups[2].first})", first_last_read).not_nil!
      groups[0].each do |slot|
        retired = main.index(root_clear(slot), first_last_read).not_nil!
        retired.should be < third_call
      end
      reads.size.should eq(10)
      groups.each_with_index do |group, index|
        call = reads[3 * index]
        main.should contain("%receiver_#{call.result_id} = load volatile ptr, ptr %root_slot_#{group.first}")
        main.should contain("%value_#{call.result_id} = call i32 @#{plan.method_symbol(call.method_ir)}(ptr %receiver_#{call.result_id},")
      end
    end
  end

  it "keeps runtime-selected forwarded targets live across later allocations" do
    template = File.read(File.join(__DIR__, "fixtures/instance-bridge-inverted-choice/main.cr"))
    definitions = template.split("x = Node.new", 2).first.sub("  def read",
      "  def keep(other : ::Node) : ::Node\n    self\n  end\n\n  def read")
    program = build_foreign_graph_variant(definitions + <<-CRYSTAL)
      x = Node.new(11)
      disposable = Node.new(12)
      y = Node.new(71)
      z = Node.new(91)
      factory = Holder.new(x, y)
      selected = factory.choose(x, y, z, 1)
      saved = selected.item(0)
      forwarded = saved.keep(z)
      barrier = Node.new(99)
      puts(forwarded.read(1))
      puts(barrier.read(1))
      CRYSTAL
    with_last_use_root_policy(policy: REUSABLE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
      schedule = AdamasV2::NativeInstanceOptimizationSchedule
      proof = schedule.run(plan, mode)
      factory = program.invocations.find! { |call| call.method_ir.method.name == "choose" }
      getter = program.invocations.find! { |call| call.method_ir.method.name == "item" }
      keep = program.invocations.find! { |call| call.method_ir.method.name == "keep" }
      read = program.invocations.find! { |call| call.method_ir.method.name == "read" }
      schedule.choice_forwards(plan, mode).has_key?(getter).should be_true
      schedule.forwarded_formal(plan, mode, keep).should_not be_nil
      live = projected_call_roots(plan, proof, factory)
      live.size.should eq(3)
      live.should eq([4, 5, 6])
      [0, 2, 3].each do |index|
        entry = program.constructions[index]
        live << proof.physical_root_slot(plan.construction_root_slot(entry.logical_object_id))
      end
      live.last(3).should eq([0, 1, 2])
      proof.physical_root_slot(plan.construction_root_slot(program.constructions[1].logical_object_id)).should eq(1)
      barrier = proof.physical_root_slot(plan.construction_root_slot(program.constructions.last.logical_object_id))
      (live + [barrier]).uniq.size.should eq(7)
      main = last_use_main(AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode))
      main.should contain("icmp eq ptr %selected_root_#{factory.result_id}, %root_slot_6")
      main.should contain("ptr %root_slot_0, ptr %root_slot_1")
      allocation = main.index("%allocated_#{program.constructions.last.logical_object_id} =").not_nil!
      read_line = main.index("%value_#{read.result_id} = call i32").not_nil!
      main[allocation...read_line].should_not contain("store volatile ptr null")
      live.each { |slot| main.index(root_clear(slot), read_line).not_nil!.should be > read_line }
      main.should contain("call i32 @#{plan.method_symbol(read.method_ir)}(ptr %receiver_#{read.result_id},")
    end
  end
  it "rejects a stale retirement even when the slot is occupied again" do
    template = File.read(File.join(__DIR__, "fixtures/instance-bridge-stack-trial/main.cr"))
    program = build_foreign_graph_variant(template.split("owner = Counter.new", 2).first + <<-CRYSTAL)
      old = Counter.new(11)
      current = Counter.new(37)
      puts(current.bump(1))
      CRYSTAL
    with_last_use_root_policy(policy: REUSABLE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      releases = AdamasV2::NativeInstanceRootLifetime.releases(plan).not_nil!
      slots = Array(Int32?).new(plan.root_slot_count) { |i| i }
      AdamasV2::NativeInstanceRootReuse.pack(plan, slots.dup, slots.size, releases).should eq(1)
      # Keep the number of clears and occupied slots unchanged.
      releases.values.find!(&.includes?(1)).replace([0])
      expect_raises(AdamasV2::ProjectNativeInstanceEmissionPlanError, /generation ownership/) do
        AdamasV2::NativeInstanceRootReuse.pack(plan, slots, slots.size, releases)
      end
    end
  end

  it "retains the v3 layout on joined-thread and foreign-retention paths" do
    {"thread-publication" => {"first = ::ThreadCounter", "unused = ::ThreadCounter.new(19)"},
     "foreign-self"       => {"borrowed = Node", "unused = Node.new"}}.each do |fixture, setup|
      source = File.read(File.join(__DIR__, "fixtures/instance-bridge-#{fixture}/main.cr"))
      program = build_foreign_graph_variant(source.sub(setup[0], "#{setup[1]}\n#{setup[0]}"))
      program.joined_thread.nil?.should eq(fixture == "foreign-self")
      program.foreign_retention.nil?.should eq(fixture == "thread-publication")
      layouts = {LAST_USE_ROOT_POLICY, REUSABLE_ROOT_POLICY}.map do |policy|
        output = ""
        with_last_use_root_policy(policy: policy) do |path|
          plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
          output = AdamasV2::LLVMNativeInstanceEmitter.emit(plan)
          output.should contain("@instance_roots = internal global [#{plan.root_slot_count} x ptr]")
          main = last_use_main(output)
          main.index(root_clear(0)).not_nil!.should be < main.index("%allocated_1 =").not_nil!
        end
        output
      end
      layouts.first.should eq(layouts.last)
    end
  end
end

describe "native last-use root retirement" do
  it "retires aliases only after their final complete consuming instruction" do
    template = File.read(File.join(__DIR__, "fixtures/instance-bridge-stack-trial/main.cr"))
    definitions = template.split("owner = Counter.new", 2).first
    source = definitions + <<-CRYSTAL
      owner = Counter.new(7)
      owner_alias = owner
      first = owner_alias.fresh(11)
      saved = first
      bridge = Counter.new(23)
      second = owner.fresh(37)
      puts(saved.bump(1))
      puts(second.bump(1))
      puts(bridge.bump(1))
      CRYSTAL
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("last-use-alias") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      _, program = build_instance_program(scratch, "last-use-alias")
      with_last_use_root_policy do |path|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
        main = last_use_main(AdamasV2::LLVMNativeInstanceEmitter.emit(plan))
        owner, bridge = program.constructions
        first, second = program.invocations.select { |call| call.method_ir.method.name == "fresh" }
        bumps = program.invocations.select { |call| call.method_ir.method.name == "bump" }
        bumps.size.should eq(3)
        slots = [
          plan.construction_root_slot(owner.logical_object_id),
          plan.invocation_result_root_slot(first.result_id).not_nil!,
          plan.invocation_result_root_slot(second.result_id).not_nil!,
          plan.construction_root_slot(bridge.logical_object_id),
        ]
        final_uses = [second, bumps[0], bumps[1], bumps[2]]
        slots.each_with_index do |slot, index|
          clear = root_clear(slot)
          call = final_uses[index]
          call_text = index == 0 ? "ptr %root_slot_#{slots[2]})\n" : "%value_#{call.result_id} = call i32"
          call_line = main.index(call_text).not_nil!
          clear_line = main.index(clear).not_nil!
          main.scan(clear).size.should eq(1)
          clear_line.should be > call_line
          # A final receiver must be loaded before its consuming call.
          if index > 0
            main.index("%receiver_#{call.result_id} = load volatile ptr, ptr %root_slot_#{slot}").not_nil!.should be < call_line
          end
        end
        # The saved alias must retain the first result across the second allocation.
        second_call = main.index("ptr %root_slot_#{slots[2]})\n").not_nil!
        main.index(root_clear(slots[1])).not_nil!.should be > second_call
      end
    end
  end

  it "clears an unused construction after initialization and leaves the v2 policy unchanged" do
    template = File.read(File.join(__DIR__, "fixtures/instance-bridge-stack-trial/main.cr"))
    definitions = template.split("owner = Counter.new", 2).first
    source = definitions + <<-CRYSTAL
      unused = Counter.new(99)
      owner = Counter.new(7)
      puts(owner.bump(1))
      CRYSTAL
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("last-use-unused") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      _, program = build_instance_program(scratch, "last-use-unused")
      with_last_use_root_policy do |path|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
        unused, owner = program.constructions
        slot = plan.construction_root_slot(unused.logical_object_id)
        main = last_use_main(AdamasV2::LLVMNativeInstanceEmitter.emit(plan))
        initialized = main.index("%constructor_field_#{unused.logical_object_id}_0").not_nil!
        cleared = main.index(root_clear(slot)).not_nil!
        next_allocation = main.index("%allocated_#{owner.logical_object_id} =").not_nil!
        initialized.should be < cleared
        cleared.should be < next_allocation
        main.scan(root_clear(slot)).size.should eq(1)
      end
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path))
      last_use_main(AdamasV2::LLVMNativeInstanceEmitter.emit(plan)).should_not contain("store volatile ptr null")
    end
  end

  it "emits linear clearing for every physical allocation of repeated scalar-producing calls" do
    sizes = {6, 18, 108}
    outputs = [] of String
    with_last_use_root_policy do |path|
      sizes.each do |count|
        output = proof_order_root_scaling_ir(count, path)
        ir = output[:ir]
        main = last_use_main(ir)
        outputs << ir
        calls = main.scan(/call i32 @#{output[:symbol]}\(ptr %receiver_\d+, [^\n]+, ptr %root_slot_(\d+)\)/)
        calls.size.should eq(count)
        main.scan(/store volatile ptr null, ptr %root_slot_\d+\n/).size.should eq(1 + 6 * count)
        calls.each_with_index do |call, index|
          base = call[1].to_i
          base.should eq(1 + 6 * index)
          after_call = main[(call.end(0))...((index + 1 < count) ? main.index(calls[index + 1][0]).not_nil! : main.size)]
          6.times { |offset| after_call.scan(root_clear(base + offset)).size.should eq(1) }
          if index + 1 < count
            after_call.should_not contain(root_clear(0))
          else
            after_call.should contain(root_clear(0))
          end
        end
      end
    end
    bytes = outputs.map(&.bytesize)
    lines = outputs.map(&.count('\n'))
    (bytes[2] - bytes[1]).should be <= (bytes[1] - bytes[0]) * 10
    (lines[2] - lines[1]).should be <= (lines[1] - lines[0]) * 10
  end
end

describe "last-use roots across reference boundaries" do
  it "preserves a saved getter across an overwrite and another allocation" do
    template = File.read(File.join(__DIR__, "fixtures/instance-bridge-thread-forward/main.cr"))
    definitions = template.split("first = Payload.new", 2).first
    source = definitions + <<-CRYSTAL
      first = Payload.new(11)
      second = Payload.new(37)
      holder = Holder.new(first)
      saved = holder.item(0)
      alias_saved = saved
      puts(holder.replace(second, 0))
      later = first.fresh(71)
      puts(alias_saved.bump(1))
      current = holder.item(0)
      puts(current.bump(1))
      puts(later.bump(1))
      CRYSTAL
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("last-use-getter") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      _, program = build_instance_program(scratch, "last-use-getter")
      with_last_use_root_policy do |path|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
        main = last_use_main(AdamasV2::LLVMNativeInstanceEmitter.emit(plan))
        first = program.constructions.first
        slot = plan.construction_root_slot(first.logical_object_id)
        saved_use = program.invocations.find! { |call| call.method_ir.method.name == "bump" }
        clear = main.index(root_clear(slot)).not_nil!
        overwrite = program.invocations.find! { |call| call.method_ir.method.name == "replace" }
        main.index("%value_#{overwrite.result_id} = call i32").not_nil!.should be < clear
        main.index("%value_#{saved_use.result_id} = call i32").not_nil!.should be < clear
        main.scan(root_clear(slot)).size.should eq(1)
      end
    end
  end

  it "uses compacted physical slots for returned graphs after later allocations" do
    _, program = build_instance_program(PARTIAL_GRAPH_PROJECT, "last-use-partial-graph")
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
      proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, mode)
      proof.physical_root_count.should be < plan.root_slot_count
      factory = program.invocations.find! { |call| call.method_ir.method.name == "local" }
      original = plan.invocation_result_root_slot(factory.result_id).not_nil!
      physical = proof.physical_root_slot(original)
      reads = program.invocations.select { |call| call.method_ir.method.name == "read" }
      reads.size.should eq(7)
      ir = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode)
      main = last_use_main(ir)
      # The first graph is used after a second factory has allocated its graph.
      last_first_read = main.index("%value_#{reads[2].result_id} = call i32").not_nil!
      clear = main.index(root_clear(physical)).not_nil!
      clear.should be > last_first_read
      main.scan(root_clear(physical)).size.should eq(1)
      ir.should contain("@instance_roots = internal global [#{proof.physical_root_count} x ptr]")
    end
  end

  it "retains joined-thread captures through the joined output" do
    project = File.realpath(File.join(__DIR__, "fixtures/instance-bridge-thread-publication"))
    _, program = build_instance_program(project, "last-use-thread")
    with_last_use_root_policy do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      main = last_use_main(AdamasV2::LLVMNativeInstanceEmitter.emit(plan))
      selected = program.constructions[1]
      slot = plan.construction_root_slot(selected.logical_object_id)
      output = main.index("i32 %worker_joined_result)").not_nil!
      main.index(root_clear(slot)).not_nil!.should be > output
      main.scan(root_clear(slot)).size.should eq(1)
    end
  end

  it "retains foreign borrowed and retained roots through the TLS operation" do
    project = File.realpath(File.join(__DIR__, "fixtures/instance-bridge-foreign-self"))
    _, program = build_instance_program(project, "last-use-foreign")
    with_last_use_root_policy do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      main = last_use_main(AdamasV2::LLVMNativeInstanceEmitter.emit(plan))
      complete = main.index("foreign_retention_complete:").not_nil!
      program.constructions.first(2).each do |construction|
        slot = plan.construction_root_slot(construction.logical_object_id)
        main.index(root_clear(slot)).not_nil!.should be > complete
        main.scan(root_clear(slot)).size.should eq(1)
      end
    end
  end
end

describe "last-use roots through optimized reference choices" do
  it "retains every dynamic factory alternative through a saved forwarded getter" do
    template = File.read(File.join(__DIR__, "fixtures/instance-bridge-inverted-choice/main.cr"))
    definitions = template.split("x = Node.new", 2).first.sub("  def read",
      "  def keep(other : ::Node) : ::Node\n    self\n  end\n\n  def read")
    program = build_foreign_graph_variant(definitions + <<-CRYSTAL)
      x = Node.new(11)
      y = Node.new(71)
      z = Node.new(91)
      factory = Holder.new(x, y)
      selected = factory.choose(x, y, z, 1)
      saved = selected.item(0)
      forwarded = saved.keep(z)
      barrier = Node.new(99)
      puts(forwarded.read(1))
      puts(barrier.read(1))
      CRYSTAL
    with_last_use_root_policy do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
      schedule = AdamasV2::NativeInstanceOptimizationSchedule
      proof = schedule.run(plan, mode)
      factory = program.invocations.find! { |call| call.method_ir.method.name == "choose" }
      getter = program.invocations.find! { |call| call.method_ir.method.name == "item" }
      keep = program.invocations.find! { |call| call.method_ir.method.name == "keep" }
      read = program.invocations.find! { |call| call.method_ir.method.name == "read" }
      factory.method_ir.return_choice.should_not be_nil
      schedule.choice_forwards(plan, mode).has_key?(getter).should be_true
      schedule.forwarded_formal(plan, mode, keep).should_not be_nil
      first = plan.invocation_root_slot(factory.result_id).not_nil!
      slots = (0...factory.method_ir.allocation_count).compact_map { |offset| proof.projected_root_slot(first + offset) }
      slots.size.should eq(3)
      # The result can also reach objects allocated by the caller.
      program.constructions.first(3).each do |entry|
        slots << proof.physical_root_slot(plan.construction_root_slot(entry.logical_object_id))
      end
      main = last_use_main(AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode))
      read_line = main.index("%value_#{read.result_id} = call i32").not_nil!
      slots.each do |slot|
        main.index(root_clear(slot)).not_nil!.should be > read_line
        main.scan(root_clear(slot)).size.should eq(1)
      end
    end
  end

  it "retires the unselected formal after evaluating both operands of a pure forwarder" do
    template = File.read(File.join(__DIR__, "fixtures/instance-bridge-forwarded-receivers/main.cr"))
    definitions = template.split("first = Payload.new", 2).first
    {"keep", "pick"}.each do |method|
      program = build_foreign_graph_variant(definitions + <<-CRYSTAL)
        first = Payload.new(11)
        second = Payload.new(37)
        selected = first.#{method}(second)
        barrier = Payload.new(71)
        puts(selected.add(1))
        puts(barrier.add(1))
        CRYSTAL
      with_last_use_root_policy do |path|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
        mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
        call = program.invocations.find! { |entry| entry.method_ir.method.name == method }
        formal = AdamasV2::NativeInstanceOptimizationSchedule.forwarded_formal(plan, mode, call).not_nil!
        formal.value_id.should eq(method == "keep" ? 0 : 1)
        first, second, barrier = program.constructions
        selected, discarded = method == "keep" ? {first, second} : {second, first}
        live_slot = plan.construction_root_slot(selected.logical_object_id)
        dead_slot = plan.construction_root_slot(discarded.logical_object_id)
        main = last_use_main(AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode))
        receiver = main.index("%receiver_#{call.result_id} = load volatile ptr").not_nil!
        argument = main.index("%argument_#{call.result_id} = load volatile ptr").not_nil!
        retired = main.index(root_clear(dead_slot)).not_nil!
        barrier_line = main.index("%allocated_#{barrier.logical_object_id} =").not_nil!
        use = program.invocations.find! { |entry| entry.method_ir.method.name == "add" }
        use_line = main.index("%value_#{use.result_id} = call i32").not_nil!
        receiver.should be < retired
        argument.should be < retired
        retired.should be < barrier_line
        main.index(root_clear(live_slot)).not_nil!.should be > use_line
      end
    end
  end
end

private GRAPH_ROOT_POLICY        = "registered-static-root-table-graph-v5"
private BRANCH_GRAPH_ROOT_POLICY = "registered-static-root-table-branch-v6"

private def graph_release_index(releases : Hash(Int32, Array(Int32)), slot : Int32) : Int32
  releases.find! { |_, slots| slots.includes?(slot) }[0]
end

private def graph_budget_program(*, writes : Int32 = 0, dynamic : Bool = true)
  prefix = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr")).split("  def local(", 2).first
  result = dynamic ? "if flag > 0\n      a\n    else\n      b\n    end" : "a"
  stores = (0...writes).join("\n") do |i|
    "value#{i} = Node.new(#{i})\nputs(selected.replace(value#{i}, 0))"
  end
  build_foreign_graph_variant(prefix + <<-CRYSTAL)
      def choose(flag : ::Int32) : ::Node
        dead = ::Node.new(flag)
        a = ::Node.new(11)
        b = ::Node.new(37)
        #{result}
      end
    end

    owner = Node.new(1)
    selected = owner.choose(0)
    #{stores}
    barrier = Node.new(99)
    puts(selected.read(1))
    puts(barrier.read(1))
    CRYSTAL
end

describe "direct graph root lifetimes" do
  it "falls back completely one visit below the choice budget" do
    program = graph_budget_program
    with_last_use_root_policy(policy: GRAPH_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      exact = AdamasV2::NativeInstanceGraphLifetime.releases(plan, max_choice_visits: 3).not_nil!
      AdamasV2::NativeInstanceGraphLifetime.releases(plan, max_choice_visits: 2).should be_nil
      expect_raises(ArgumentError) { AdamasV2::NativeInstanceGraphLifetime.releases(plan, max_choice_visits: -1) }
      expect_raises(ArgumentError) { AdamasV2::NativeInstanceRootLifetime.releases(plan, max_choice_visits: -1) }
      short = AdamasV2::NativeInstanceRootLifetime.releases(plan, max_choice_visits: 2).not_nil!
      AdamasV2::NativeInstanceRootLifetime.releases(plan, max_choice_visits: 3).should eq(exact)
      with_last_use_root_policy(policy: REUSABLE_ROOT_POLICY) do |fallback_path|
        fallback = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(fallback_path))
        short.should eq(AdamasV2::NativeInstanceRootLifetime.releases(fallback).not_nil!)
      end
      short.should_not eq(exact)
    end
    exact_program = graph_budget_program(dynamic: false)
    with_last_use_root_policy(policy: GRAPH_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(exact_program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      AdamasV2::NativeInstanceGraphLifetime.releases(plan, max_choice_visits: 0).should_not be_nil
    end
  end

  it "caps repeated weak updates even when a caller requests a larger budget" do
    # Each write adds a fresh candidate to both owners' possible edges.
    # Sixty writes fit in 4,096 visits. One more exceeds the global cap.
    with_last_use_root_policy(policy: GRAPH_ROOT_POLICY) do |path|
      facts = AdamasV2::NativeInstanceRuntimeFacts.load(path)
      within = AdamasV2::ProjectNativeInstanceEmissionPlan.build(graph_budget_program(writes: 60), facts)
      AdamasV2::NativeInstanceGraphLifetime.releases(within).should_not be_nil

      program = graph_budget_program(writes: 61)
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
      AdamasV2::NativeInstanceGraphLifetime.releases(plan).should be_nil
      AdamasV2::NativeInstanceGraphLifetime.releases(plan, max_choice_visits: Int32::MAX).should be_nil
      with_last_use_root_policy(policy: REUSABLE_ROOT_POLICY) do |fallback_path|
        fallback = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(fallback_path))
        AdamasV2::NativeInstanceRootLifetime.releases(plan).should eq(AdamasV2::NativeInstanceRootLifetime.releases(fallback).not_nil!)
      end
    end
  end

  it "keeps the untouched owner's edges after a store through a dynamic result" do
    prefix = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr")).split("  def local(", 2).first
    program = build_foreign_graph_variant(prefix + <<-CRYSTAL)
        def choose(flag : ::Int32) : ::Node
          dead = ::Node.new(flag)
          a = ::Node.new(11)
          b = ::Node.new(37)
          c = ::Node.new(53)
          if flag > 2
            a.replace(b, 0)
          else
            a.replace(c, 0)
          end
          b.replace(a, 0)
          c.replace(a, 0)
          if flag > 0
            a
          else
            b
          end
        end
      end

      owner = Node.new(1)
      selected = owner.choose(0)
      saved = selected.link(0)
      replacement = Node.new(72)
      puts(selected.replace(replacement, 0))
      after = saved.link(0)
      barrier = Node.new(91)
      puts(after.read(1))
      puts(barrier.read(1))
      CRYSTAL
    with_last_use_root_policy(policy: GRAPH_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      releases = AdamasV2::NativeInstanceGraphLifetime.releases(plan).not_nil!
      factory = program.invocations.first
      first = plan.invocation_root_slot(factory.result_id).not_nil!
      read = program.invocations.find! { |call| call.method_ir.method.name == "read" }
      graph_release_index(releases, first).should eq(program.instructions.index!(factory))
      # For flag = 0 the saved owner is a. The write changes b, so
      # the next getter still reads c. A strong update would lose c.
      (1..3).each do |offset|
        graph_release_index(releases, first + offset).should eq(program.instructions.index!(read))
      end
      replacement = plan.construction_root_slot(program.constructions[1].logical_object_id)
      graph_release_index(releases, replacement).should eq(program.instructions.index!(read))
    end
  end

  it "charges conditional edges across calls even when only final propagation expands them" do
    prefix = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr")).split("  def local(", 2).first
    program = build_foreign_graph_variant(prefix + <<-CRYSTAL)
        def choose(flag : ::Int32) : ::Node
          root = ::Node.new(flag)
          x = ::Node.new(11)
          y = ::Node.new(37)
          if flag > 0
            root.replace(x, 0)
          else
            root.replace(y, 0)
          end
          root
        end
      end

      owner = Node.new(1)
      first = owner.choose(3)
      second = owner.choose(0)
      puts(first.read(1))
      puts(second.read(1))
      CRYSTAL
    with_last_use_root_policy(policy: GRAPH_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      releases = AdamasV2::NativeInstanceGraphLifetime.releases(plan, max_choice_visits: 6).not_nil!
      AdamasV2::NativeInstanceGraphLifetime.releases(plan, max_choice_visits: 5).should be_nil
      calls = program.invocations
      calls.first(2).each_with_index do |call, index|
        first = plan.invocation_root_slot(call.result_id).not_nil!
        3.times do |offset|
          graph_release_index(releases, first + offset).should eq(program.instructions.index!(calls[index + 2]))
        end
      end
    end
  end

  it "tracks nested factory choices independently and snapshots the selected getter" do
    template = File.read(File.join(__DIR__, "fixtures/instance-bridge-inverted-choice/main.cr"))
    prefix = template.split("x = Node.new", 2).first
      .sub("    a = ::Holder.new(y, z)", "    dead = ::Holder.new(z, z)\n    a = ::Holder.new(y, z)")
      .sub("  def read(delta", "  def keep(other : ::Node) : ::Node\n    self\n  end\n\n  def read(delta")
    program = build_foreign_graph_variant(prefix + <<-CRYSTAL)
      x = Node.new(11)
      y = Node.new(71)
      z = Node.new(91)
      factory = Holder.new(x, y)
      first = factory.choose(x, y, z, 2)
      saved = first.item(0)
      second = factory.choose(x, y, z, 0)
      other = second.item(0)
      forwarded = saved.keep(z)
      barrier = Node.new(99)
      puts(forwarded.read(1))
      puts(other.read(1))
      puts(barrier.read(1))
      CRYSTAL
    with_last_use_root_policy(policy: GRAPH_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      releases = AdamasV2::NativeInstanceRootLifetime.releases(plan).not_nil!
      calls = program.invocations
      choices = calls.select { |call| call.method_ir.method.name == "choose" }
      getters = calls.select { |call| call.method_ir.method.name == "item" }
      forward = calls.find! { |call| call.method_ir.method.name == "keep" }
      reads = calls.select { |call| call.method_ir.method.name == "read" }
      choices.size.should eq(2)
      choices.each_with_index do |call, index|
        call.method_ir.allocation_count.should eq(4)
        first = plan.invocation_root_slot(call.result_id).not_nil!
        graph_release_index(releases, first).should eq(program.instructions.index!(call))
        (1..3).each do |offset|
          graph_release_index(releases, first + offset).should eq(program.instructions.index!(getters[index]))
        end
      end
      x, y, z, factory, _ = program.constructions
      release = ->(item : AdamasV2::ProjectNativeInstanceConstructInstruction) do
        graph_release_index(releases, plan.construction_root_slot(item.logical_object_id))
      end
      release.call(factory).should eq(program.instructions.index!(choices.last))
      release.call(x).should eq(program.instructions.index!(reads[1]))
      release.call(y).should eq(program.instructions.index!(reads[1]))
      release.call(z).should eq(program.instructions.index!(forward))
    end
  end

  it "keeps a shared target through the remaining holder after an overwrite" do
    template = File.read(File.join(__DIR__, "fixtures/instance-bridge-thread-forward/main.cr"))
    program = build_foreign_graph_variant(template.split("first = Payload.new", 2).first + <<-CRYSTAL)
      first = Payload.new(11)
      second = Payload.new(37)
      left = Holder.new(first)
      right = Holder.new(first)
      puts(left.replace(second, 0))
      barrier = Payload.new(91)
      puts(right.item(0).bump(1))
      puts(left.item(0).bump(2))
      puts(barrier.bump(3))
      CRYSTAL
    with_last_use_root_policy(policy: GRAPH_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      releases = AdamasV2::NativeInstanceRootLifetime.releases(plan).not_nil!
      first, second, left, right, _ = program.constructions
      slot = ->(entry : AdamasV2::ProjectNativeInstanceConstructInstruction) { plan.construction_root_slot(entry.logical_object_id) }
      calls = program.invocations
      overwrite = calls.find! { |call| call.method_ir.method.name == "replace" }
      bumps = calls.select { |call| call.method_ir.method.name == "bump" }
      getters = calls.select { |call| call.method_ir.method.name == "item" }
      graph_release_index(releases, slot.call(first)).should eq(program.instructions.index!(bumps[0]))
      graph_release_index(releases, slot.call(second)).should eq(program.instructions.index!(bumps[1]))
      graph_release_index(releases, slot.call(left)).should eq(program.instructions.index!(getters[1]))
      graph_release_index(releases, slot.call(right)).should eq(program.instructions.index!(getters[0]))
      program.instructions.index!(overwrite).should be < graph_release_index(releases, slot.call(first))
    end
  end

  it "retires a detached cycle at the setter while preserving the new target" do
    program = build_foreign_graph_variant(<<-CRYSTAL)
      class Node
        def initialize(@value : ::Int32)
          @link = self
        end

        def replace(other : ::Node, unused : ::Int32) : ::Int32
          @link = other
          17
        end

        def link(unused : ::Int32) : ::Node
          @link
        end

        def read(delta : ::Int32) : ::Int32
          @value &+ delta
        end
      end

      entry = Node.new(10)
      a = Node.new(20)
      b = Node.new(30)
      replacement = Node.new(40)
      puts(entry.replace(a, 0))
      puts(a.replace(b, 0))
      puts(b.replace(a, 0))
      puts(entry.replace(replacement, 0))
      barrier = Node.new(99)
      puts(entry.link(0).read(1))
      puts(barrier.read(1))
      CRYSTAL
    with_last_use_root_policy(policy: GRAPH_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      releases = AdamasV2::NativeInstanceRootLifetime.releases(plan).not_nil!
      entry, a, b, replacement, _ = program.constructions
      setters = program.invocations.select { |call| call.method_ir.method.name == "replace" }
      getter = program.invocations.find! { |call| call.method_ir.method.name == "link" }
      read = program.invocations.find! { |call| call.method_ir.method.name == "read" }
      release = ->(item : AdamasV2::ProjectNativeInstanceConstructInstruction) do
        graph_release_index(releases, plan.construction_root_slot(item.logical_object_id))
      end
      detach = program.instructions.index!(setters[3])
      release.call(a).should eq(detach)
      release.call(b).should eq(detach)
      release.call(entry).should eq(program.instructions.index!(getter))
      release.call(replacement).should eq(program.instructions.index!(read))
      detach.should be < program.instructions.index!(program.constructions.last)
    end
  end

  it "releases incoming links and a detached cycle at factory return before SROA projection" do
    _, program = build_instance_program(PARTIAL_GRAPH_PROJECT, "graph-lifetime-partial")
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, GRAPH_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      releases = AdamasV2::NativeInstanceRootLifetime.releases(plan).not_nil!
      calls = program.invocations.select { |call| call.method_ir.method.name == "local" }
      reads = program.invocations.select { |call| call.method_ir.method.name == "read" }
      mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
      proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, mode)
      main = last_use_main(AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode))
      calls.size.should eq(2)
      calls.each_with_index do |call, group|
        base = plan.invocation_root_slot(call.result_id).not_nil!
        {1, 3, 5}.each do |offset|
          graph_release_index(releases, base + offset).should eq(program.instructions.index!(call))
          proof.projected_root_slot(base + offset).should be_nil
        end
        last = reads[3 * group + 2]
        use = main.index("%value_#{last.result_id} = call i32").not_nil!
        {0, 2, 4}.each do |offset|
          graph_release_index(releases, base + offset).should eq(program.instructions.index!(last))
          physical = proof.physical_root_slot(base + offset)
          main.index(root_clear(physical)).not_nil!.should be > use
        end
      end
      proof.physical_root_count.should eq(7)
    end
  end

  it "retains an unread factory argument through a live holder but releases the factory itself" do
    template = File.read(File.join(__DIR__, "fixtures/instance-bridge-factory-fields/main.cr"))
    program = build_foreign_graph_variant(template.split("first_payload = Payload.new", 2).first + <<-CRYSTAL)
      seed = Payload.new(11)
      input = Payload.new(37)
      factory = Holder.new(seed, 99)
      made = factory.fresh(input)
      barrier = Payload.new(71)
      puts(made.tag(0))
      puts(barrier.bump(1))
      CRYSTAL
    with_last_use_root_policy(policy: GRAPH_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      releases = AdamasV2::NativeInstanceRootLifetime.releases(plan).not_nil!
      seed, input, factory, _ = program.constructions
      fresh, tag, _ = program.invocations
      {seed, factory}.each do |object|
        graph_release_index(releases, plan.construction_root_slot(object.logical_object_id)).should eq(program.instructions.index!(fresh))
      end
      made = plan.invocation_result_root_slot(fresh.result_id).not_nil!
      {made, plan.construction_root_slot(input.logical_object_id)}.each do |slot|
        graph_release_index(releases, slot).should eq(program.instructions.index!(tag))
      end
    end
  end

  it "withholds graph retirement, reuse and virtualization in the presence of a finalizer" do
    source = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr"))
    source = source.sub("  def initialize", "  def finalize : ::Int32\n    0\n  end\n\n  def initialize")
    program = build_foreign_graph_variant(source)
    {GRAPH_ROOT_POLICY, BRANCH_GRAPH_ROOT_POLICY}.each do |policy|
      with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, policy) do |path|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
        AdamasV2::NativeInstanceRootLifetime.releases(plan).should be_nil
        mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
        proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, mode)
        proof.physical_root_count.should eq(plan.root_slot_count)
        last_use_main(AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode)).should_not contain("store volatile ptr null, ptr %root_slot_")
      end
    end
  end

  it "preserves the v4 layout for opaque observers and recursive effects" do
    {"foreign-self", "thread-publication", "recursive-retention"}.each do |fixture|
      source = File.read(File.join(__DIR__, "fixtures/instance-bridge-#{fixture}/main.cr"))
      program = build_foreign_graph_variant(source)
      layouts = [REUSABLE_ROOT_POLICY, GRAPH_ROOT_POLICY, BRANCH_GRAPH_ROOT_POLICY].map do |policy|
        ir = ""
        with_last_use_root_policy(policy: policy) do |path|
          plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
          ir = AdamasV2::LLVMNativeInstanceEmitter.emit(plan)
        end
        ir
      end
      layouts.uniq.size.should eq(1)
    end
  end

  it "keeps a saved getter through forwarding after its owner is released" do
    template = File.read(File.join(__DIR__, "fixtures/instance-bridge-forwarded-receivers/main.cr"))
    program = build_foreign_graph_variant(template.split("first = Payload.new", 2).first + <<-CRYSTAL)
      first = Payload.new(11)
      second = Payload.new(37)
      holder = Holder.new(first)
      saved = holder.item(0)
      puts(holder.replace(second, 0))
      forwarded = saved.keep(second)
      barrier = Payload.new(71)
      puts(forwarded.add(1))
      puts(barrier.add(1))
      CRYSTAL
    with_last_use_root_policy(policy: GRAPH_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      releases = AdamasV2::NativeInstanceRootLifetime.releases(plan).not_nil!
      first, second, holder, _ = program.constructions
      calls = program.invocations
      setter = calls.find! { |call| call.method_ir.method.name == "replace" }
      forward = calls.find! { |call| call.method_ir.method.name == "keep" }
      use = calls.find! { |call| call.method_ir.method.name == "add" }
      release = ->(item : AdamasV2::ProjectNativeInstanceConstructInstruction) do
        graph_release_index(releases, plan.construction_root_slot(item.logical_object_id))
      end
      release.call(holder).should eq(program.instructions.index!(setter))
      release.call(second).should eq(program.instructions.index!(forward))
      release.call(first).should eq(program.instructions.index!(use))
    end
  end
end

describe "branch graph root lifetimes" do
  it "keeps a fresh shared target for either selected owner" do
    prefix = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr")).split("  def local(", 2).first
    program = build_foreign_graph_variant(prefix + <<-CRYSTAL)
        def choose(flag : ::Int32) : ::Node
          a = ::Node.new(11)
          b = ::Node.new(23)
          common = ::Node.new(37)
          a.replace(common, 0)
          b.replace(common, 0)
          if flag > 0
            a
          else
            b
          end
        end
      end

      owner = Node.new(1)
      selected = owner.choose(0)
      barrier = Node.new(99)
      puts(selected.link(0).read(1))
      puts(barrier.read(1))
      CRYSTAL
    with_last_use_root_policy(policy: BRANCH_GRAPH_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      call = program.invocations.find! { |invocation| invocation.method_ir.method.name == "choose" }
      call.method_ir.allocation_count.should eq(3)
      first = plan.invocation_root_slot(call.result_id).not_nil!
      arms = AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!.branch_releases[call.result_id]
      arms.should eq({first => [first + 1], first + 1 => [first]})
    end
  end

  it "protects a choice reachable through a conditional edge and merges repeated leaves" do
    prefix = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr")).split("  def local(", 2).first
    program = build_foreign_graph_variant(prefix + <<-CRYSTAL)
        def choose(flag : ::Int32) : ::Node
          a = ::Node.new(11)
          b = ::Node.new(23)
          if flag > 10
            a.replace(b, 0)
          else
            a.replace(a, 0)
          end
          if flag > 1
            a
          else
            if flag > 0
              a
            else
              b
            end
          end
        end
      end

      owner = Node.new(1)
      selected = owner.choose(12)
      barrier = Node.new(99)
      puts(selected.link(0).read(1))
      puts(barrier.read(1))
      CRYSTAL
    with_last_use_root_policy(policy: BRANCH_GRAPH_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      call = program.invocations.find! { |invocation| invocation.method_ir.method.name == "choose" }
      call.method_ir.allocation_count.should eq(2)
      first = plan.invocation_root_slot(call.result_id).not_nil!
      arms = AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!.branch_releases[call.result_id]
      # A may point to B, so selecting A must preserve B. B never points
      # to A, making A the sole releasable root when B is selected.
      arms.should eq({first + 1 => [first]})
    end
  end

  it "retires only the unselected fresh cycle" do
    prefix = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr")).split("  def local(", 2).first
    program = build_foreign_graph_variant(prefix + <<-CRYSTAL)
        def choose(flag : ::Int32) : ::Node
          a = ::Node.new(11)
          b = ::Node.new(23)
          c = ::Node.new(37)
          d = ::Node.new(53)
          a.replace(c, 0)
          c.replace(a, 0)
          b.replace(d, 0)
          d.replace(b, 0)
          if flag > 0
            a
          else
            b
          end
        end
      end

      owner = Node.new(1)
      selected = owner.choose(0)
      barrier = Node.new(99)
      puts(selected.link(0).link(0).read(1))
      puts(barrier.read(1))
      CRYSTAL
    with_last_use_root_policy(policy: BRANCH_GRAPH_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      call = program.invocations.find! { |invocation| invocation.method_ir.method.name == "choose" }
      call.method_ir.allocation_count.should eq(4)
      first = plan.invocation_root_slot(call.result_id).not_nil!
      schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!
      arms = schedule.branch_releases[call.result_id]
      arms.should eq({
        first     => [first + 1, first + 3],
        first + 1 => [first, first + 2],
      })
      arms.each_value do |slots|
        slots.includes?(plan.construction_root_slot(program.constructions.first.logical_object_id)).should be_false
      end
    end
  end

  it "keeps independent choices and external aliases separate, and abandons all branches on budget exhaustion" do
    template = File.read(File.join(__DIR__, "fixtures/instance-bridge-inverted-choice/main.cr"))
    program = build_foreign_graph_variant(template.split("x = Node.new", 2).first + <<-CRYSTAL)
      x = Node.new(11)
      y = Node.new(71)
      z = Node.new(91)
      factory = Holder.new(x, y)
      first = factory.choose(x, y, z, 2)
      second = factory.choose(x, y, z, 0)
      barrier = Node.new(99)
      puts(first.item(0).read(1))
      puts(second.link(0).read(2))
      puts(barrier.read(1))
      CRYSTAL
    with_last_use_root_policy(policy: BRANCH_GRAPH_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      choices = program.invocations.select { |call| call.method_ir.method.name == "choose" }
      choices.size.should eq(2)
      full = AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!
      full.branch_releases.keys.sort.should eq(choices.map(&.result_id).sort)
      choices.each do |call|
        call.method_ir.allocation_count.should eq(3)
        first = plan.invocation_root_slot(call.result_id).not_nil!
        full.branch_releases[call.result_id].should eq({
          first     => [first + 1, first + 2],
          first + 1 => [first, first + 2],
          first + 2 => [first, first + 1],
        })
      end
      expect_raises(ArgumentError) { AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: -1) }

      # Each invocation spends two guards, nine matrix entries, three
      # origins and six edges. Fail on the last edge of the second call.
      short = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: 39).not_nil!
      short.branch_releases.should be_empty
      with_last_use_root_policy(policy: REUSABLE_ROOT_POLICY) do |fallback_path|
        fallback = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(fallback_path))
        short.releases.should eq(AdamasV2::NativeInstanceRootLifetime.releases(fallback).not_nil!)
      end
    end
  end

  it "emits the entire conservative schedule when the hard cap runs out after a choice" do
    program = graph_budget_program(writes: 61)
    baseline = ""
    with_last_use_root_policy(policy: REUSABLE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      baseline = AdamasV2::LLVMNativeInstanceEmitter.emit(plan)
    end
    with_last_use_root_policy(policy: BRANCH_GRAPH_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      AdamasV2::NativeInstanceGraphLifetime.analyze(plan, max_choice_visits: Int32::MAX).should be_nil
      AdamasV2::LLVMNativeInstanceEmitter.emit(plan).should eq(baseline)
    end
  end

  it "preserves the v5 graph schedule and keeps v6 opt-in" do
    program = graph_budget_program
    with_last_use_root_policy(policy: GRAPH_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!
      schedule.branch_releases.should be_empty
      schedule.releases.should eq(AdamasV2::NativeInstanceGraphLifetime.releases(plan).not_nil!)
    end
    with_last_use_root_policy(policy: BRANCH_GRAPH_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      # One guard, six matrix entries, two origins, two self-edges and two receiver visits.
      AdamasV2::NativeInstanceGraphLifetime.analyze(plan, max_choice_visits: 12).should be_nil
      AdamasV2::NativeInstanceGraphLifetime.analyze(plan, max_choice_visits: 13).should_not be_nil
    end
  end
end

private DYNAMIC_REUSE_ROOT_POLICY = "registered-static-root-table-dynamic-reuse-v7"

private def dynamic_root_loan_program(*, asymmetric : Bool = false, long_lived : Bool = false,
                                      overlap : Bool = false, sequential : Bool = false, keep_owner : Bool = true)
  prefix = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr")).split("  def local(", 2).first
  edge = asymmetric ? "a.replace(b, 0)" : ""
  uses = if sequential
           "puts(borrower.read(1))\nother = Node.new(73)\nputs(other.read(1))\nputs(selected.read(1))"
         elsif overlap
           "puts(borrower.read(1))\nputs(other.read(1))\nputs(selected.read(1))"
         elsif long_lived
           "puts(selected.read(1))\nputs(borrower.read(1))"
         else
           "puts(borrower.read(1))\nputs(selected.read(1))"
         end
  other = overlap ? "other = Node.new(73)" : ""
  build_foreign_graph_variant(prefix + <<-CRYSTAL)
      def choose(flag : ::Int32) : ::Node
        a = ::Node.new(11)
        b = ::Node.new(37)
        #{edge}
        if flag > 0
          a
        else
          b
        end
      end
    end

    owner = Node.new(1)
    selected = owner.choose(0)
    borrower = Node.new(53)
    #{other}
    #{uses}
    #{keep_owner ? "puts(owner.read(1))" : ""}
    CRYSTAL
end

describe "dynamic root slot loans" do
  it "packs an exclusive dropped slot and emits the selected physical address" do
    program = dynamic_root_loan_program
    with_last_use_root_policy(policy: BRANCH_GRAPH_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      baseline = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::Direct).physical_root_count
      with_last_use_root_policy(policy: DYNAMIC_REUSE_ROOT_POLICY) do |dynamic_path|
        dynamic = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(dynamic_path))
        schedule = AdamasV2::NativeInstanceRootLifetime.analyze(dynamic).not_nil!
        proof = AdamasV2::NativeInstanceOptimizationSchedule.run(dynamic, AdamasV2::NativeInstanceOptimizationMode::Direct)
        borrower = dynamic.construction_root_slot(program.constructions.last.logical_object_id)
        loan = schedule.loans[borrower]
        choice = program.invocations.find! { |call| call.method_ir.method.name == "choose" }
        loan.result_id.should eq(choice.result_id)
        loan.donors.size.should eq(2)
        proof.borrowed_root?(borrower).should be_true
        proof.projected_root_slot(borrower).should be_nil
        proof.physical_root_count.should be < baseline
        main = last_use_main(AdamasV2::LLVMNativeInstanceEmitter.emit(dynamic, AdamasV2::NativeInstanceOptimizationMode::Direct))
        main.should contain("label %retire_invalid_#{choice.result_id}\n")
        main.should contain("retire_invalid_#{choice.result_id}:\n  call void @llvm.trap()\n  unreachable\n")
        main.should contain("%borrowed_root_#{borrower} = phi ptr")
      end
    end
  end

  it "rejects a longer-lived borrower and an arm without an exclusive donor" do
    { {false, true}, {true, false} }.each do |asymmetric, long_lived|
      program = dynamic_root_loan_program(asymmetric: asymmetric, long_lived: long_lived)
      with_last_use_root_policy(policy: DYNAMIC_REUSE_ROOT_POLICY) do |path|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
        borrower = plan.construction_root_slot(program.constructions.last.logical_object_id)
        AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!.loans.has_key?(borrower).should be_false
        proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::Direct)
        proof.borrowed_root?(borrower).should be_false
      end
    end
  end

  it "emits no dynamic addresses when a static vacancy already gives the same peak" do
    program = dynamic_root_loan_program(keep_owner: false)
    baseline = ""
    with_last_use_root_policy(policy: BRANCH_GRAPH_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      baseline = AdamasV2::LLVMNativeInstanceEmitter.emit(plan)
    end
    with_last_use_root_policy(policy: DYNAMIC_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!.loans.should_not be_empty
      AdamasV2::LLVMNativeInstanceEmitter.emit(plan).should eq(baseline)
    end
  end

  it "does not loan the same exclusive slot to overlapping borrowers" do
    program = dynamic_root_loan_program(overlap: true)
    with_last_use_root_policy(policy: DYNAMIC_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!
      borrowers = program.constructions.last(2).map { |item| plan.construction_root_slot(item.logical_object_id) }
      (borrowers.count { |slot| schedule.loans.has_key?(slot) }).should eq(1)
      proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::Direct)
      borrowers.count { |slot| proof.borrowed_root?(slot) }.should eq(1)
    end
  end

  it "loans the same arm slots again after the first borrower retires" do
    program = dynamic_root_loan_program(sequential: true)
    with_last_use_root_policy(policy: DYNAMIC_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      borrowers = program.constructions.last(2).map { |item| plan.construction_root_slot(item.logical_object_id) }
      loans = AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!.loans
      loans[borrowers[0]].result_id.should eq(loans[borrowers[1]].result_id)
      loans[borrowers[0]].donors.should eq(loans[borrowers[1]].donors)
      main = last_use_main(AdamasV2::LLVMNativeInstanceEmitter.emit(plan, AdamasV2::NativeInstanceOptimizationMode::Direct))
      borrowers.each { |slot| main.should contain("%borrowed_root_#{slot} = phi ptr") }
    end
  end

  it "projects a borrowed argument through a later factory and its forwarded getter" do
    template = File.read(File.join(__DIR__, "fixtures/instance-bridge-inverted-choice/main.cr"))
    definitions = template.split("x = Node.new", 2).first
    program = build_foreign_graph_variant(definitions + <<-CRYSTAL)
      x = Node.new(11)
      y = Node.new(71)
      z = Node.new(91)
      factory = Holder.new(x, y)
      first = factory.choose(x, y, z, 1)
      later = Node.new(19)
      second = factory.choose(later, y, z, 0)
      saved = second.item(0)
      barrier = Node.new(99)
      puts(saved.read(1))
      puts(first.item(0).read(1))
      puts(barrier.read(1))
      CRYSTAL
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, DYNAMIC_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
      proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, mode)
      borrower = plan.construction_root_slot(program.constructions[-2].logical_object_id)
      proof.borrowed_root?(borrower).should be_true
      calls = program.invocations.select { |call| call.method_ir.method.name == "choose" }
      calls.each { |call| projected_call_roots(plan, proof, call).size.should eq(3) }
      getter = program.invocations.find! { |call| call.method_ir.method.name == "item" }
      main = last_use_main(AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode))
      main.should contain("%argument_#{calls.last.result_id} = load volatile ptr, ptr %borrowed_root_#{borrower}")
      main.should match(/%choice_root_#{getter.result_id}_select_\d+ = select i1 [^\n]*ptr %borrowed_root_#{borrower}/)
      main.should contain("store volatile ptr null, ptr %borrowed_root_#{borrower}")
    end
  end

  it "rolls back the complete graph schedule when loan work exhausts the shared budget" do
    program = dynamic_root_loan_program(sequential: true)
    with_last_use_root_policy(policy: BRANCH_GRAPH_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      limit = (0..256).find! { |budget| AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: budget).not_nil!.branch_releases.size > 0 }
      with_last_use_root_policy(policy: DYNAMIC_REUSE_ROOT_POLICY) do |dynamic_path|
        dynamic = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(dynamic_path))
        # Each borrower visits one factory, two arms and two donor slots.
        full = AdamasV2::NativeInstanceRootLifetime.analyze(dynamic, max_choice_visits: limit + 10).not_nil!
        full.loans.size.should eq(2)
        short = AdamasV2::NativeInstanceRootLifetime.analyze(dynamic, max_choice_visits: limit + 9).not_nil!
        short.loans.should be_empty
        short.branch_releases.should be_empty
        with_last_use_root_policy(policy: REUSABLE_ROOT_POLICY) do |fallback_path|
          fallback = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(fallback_path))
          short.releases.should eq(AdamasV2::NativeInstanceRootLifetime.analyze(fallback).not_nil!.releases)
        end
      end
    end
  end
end

private FACTORY_REUSE_ROOT_POLICY = "registered-static-root-table-factory-reuse-v8"

private def factory_root_loan_program(*, fragmented : Bool = false, early_child : Bool = false,
                                      overlapping : Bool = false, virtual : Bool = false, choice : Bool = false)
  prefix = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr")).split("  def local(", 2).first
  middle = virtual ? "unused = ::Node.new(19)\n        unused.step(1)" : ""
  donor = if early_child
            <<-CRYSTAL
              a = ::Node.new(11)
              b = ::Node.new(23)
              c = ::Node.new(37)
              d = ::Node.new(53)
              b.replace(a, 0)
              d.replace(c, 0)
              if flag > 0
                b
              else
                d
              end
            CRYSTAL
          elsif fragmented
            <<-CRYSTAL
              a = ::Node.new(11)
              b = ::Node.new(23)
              c = ::Node.new(37)
              if flag > 1
                a
              else
                if flag > 0
                  b
                else
                  c
                end
              end
            CRYSTAL
          else
            <<-CRYSTAL
              a = ::Node.new(11)
              #{middle}
              b = ::Node.new(23)
              c = ::Node.new(37)
              d = ::Node.new(53)
              a.replace(b, 0)
              c.replace(d, 0)
              if flag > 0
                a
              else
                c
              end
            CRYSTAL
          end
  result = choice ? "if flag > 0\n          a\n        else\n          b\n        end" : "a.replace(b, 0)\n        a"
  build_foreign_graph_variant(prefix + <<-CRYSTAL)
      def choose(flag : ::Int32) : ::Node
        #{donor}
      end

      def fresh(flag : ::Int32) : ::Node
        a = ::Node.new(71)
        #{middle}
        b = ::Node.new(83)
        #{result}
      end
    end

    owner = Node.new(1)
    selected = owner.choose(0)
    #{early_child ? "child = selected.link(0)" : ""}
    made = owner.fresh(1)
    #{overlapping ? "other = owner.fresh(0)" : ""}
    #{choice ? "later = Node.new(42)\nputs(later.read(1))" : ""}
    saved = made.link(0)
    puts(saved.read(1))
    #{overlapping ? "puts(other.read(1))" : ""}
    #{early_child ? "puts(child.read(1))" : "puts(selected.read(1))\nputs(selected.link(0).read(1))"}
    puts(owner.read(1))
    CRYSTAL
end

describe "factory root slot loans" do
  it "passes an arm-specific contiguous range to a later factory and reads its child" do
    program = factory_root_loan_program
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, FACTORY_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!
      donor, factory = {"choose", "fresh"}.map { |name| program.invocations.find! { |call| call.method_ir.method.name == name } }
      base = plan.invocation_root_slot(factory.result_id).not_nil!
      donor_base = plan.invocation_root_slot(donor.result_id).not_nil!
      factory.method_ir.allocation_count.should eq(2)
      {0, 1}.each do |offset|
        loan = schedule.loans[base + offset]
        loan.result_id.should eq(donor.result_id)
        loan.donors.should eq({donor_base => donor_base + 2 + offset, donor_base + 2 => donor_base + offset})
      end
      mode = AdamasV2::NativeInstanceOptimizationMode::Direct
      proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, mode)
      main = last_use_main(AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode))
      {0, 1}.each do |offset|
        proof.borrowed_root?(base + offset).should be_true
        proof.projected_root_slot(base + offset).should be_nil
        main.should contain("%borrowed_root_#{base + offset} = phi ptr")
        main.should contain("store volatile ptr null, ptr %borrowed_root_#{base + offset}")
      end
      main.should contain("ptr %borrowed_root_#{base})")
      getter = program.invocations.find! { |call| call.method_ir.method.name == "link" }
      main.should contain("%receiver_#{getter.result_id} = load volatile ptr, ptr %borrowed_root_#{base}")
      main.should contain("%value_#{getter.result_id} = call ptr")
    end
  end

  it "rejects fragmented donors and a range whose child expires before its borrower" do
    {factory_root_loan_program(fragmented: true), factory_root_loan_program(early_child: true)}.each do |program|
      with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, FACTORY_REUSE_ROOT_POLICY) do |path|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
        factory = program.invocations.find! { |call| call.method_ir.method.name == "fresh" }
        base = plan.invocation_root_slot(factory.result_id).not_nil!
        schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!
        {0, 1}.each { |offset| schedule.loans.has_key?(base + offset).should be_false }
      end
    end
  end

  it "never lends overlapping ranges to two factories" do
    program = factory_root_loan_program(overlapping: true)
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, FACTORY_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      factories = program.invocations.select { |call| call.method_ir.method.name == "fresh" }
      bases = factories.map { |call| plan.invocation_root_slot(call.result_id).not_nil! }
      schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!
      schedule.loans.has_key?(bases[0]).should be_true
      schedule.loans.has_key?(bases[1]).should be_false
    end
  end

  it "matches surviving publication order across virtual sites in both factories" do
    program = factory_root_loan_program(virtual: true)
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, FACTORY_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      donor = program.invocations.find! { |call| call.method_ir.method.name == "choose" }
      factory = program.invocations.find! { |call| call.method_ir.method.name == "fresh" }
      base = plan.invocation_root_slot(factory.result_id).not_nil!
      donor.method_ir.allocation_count.should eq(5)
      factory.method_ir.allocation_count.should eq(3)
      mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
      proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, mode)
      proof.physical_allocation_count(donor.method_ir).should eq(4)
      proof.physical_root_count.should eq(5)
      proof.borrowed_root?(base).should be_true
      proof.borrowed_root?(base + 1).should be_false
      proof.borrowed_root?(base + 2).should be_true
      main = last_use_main(AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode))
      {base, base + 2}.each { |slot| main.should contain("%borrowed_root_#{slot} = phi ptr") }
      main.should contain("ptr %borrowed_root_#{base})")
      main.should_not contain("%borrowed_root_#{base + 1}")
    end
  end

  it "rolls back all graph and factory loans at the shared budget boundary" do
    program = factory_root_loan_program
    replay = 0
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, BRANCH_GRAPH_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      replay = (0..256).find! do |budget|
        !AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: budget).not_nil!.branch_releases.empty?
      end
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, FACTORY_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      # One earlier factory, two possible return arms and two slots per arm.
      limit = replay + 1 + 2 + 2 * 2
      full = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: limit).not_nil!
      full.loans.size.should eq(2)
      full.branch_releases.should_not be_empty
      short = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: limit - 1).not_nil!
      short.loans.should be_empty
      short.branch_releases.should be_empty
      with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, REUSABLE_ROOT_POLICY) do |fallback_path|
        fallback = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(fallback_path))
        short.releases.should eq(AdamasV2::NativeInstanceRootLifetime.analyze(fallback).not_nil!.releases)
      end
    end
  end

  it "forwards a borrowed choice but never lends its conditional clears again" do
    program = factory_root_loan_program(choice: true)
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, FACTORY_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      factory = program.invocations.find! { |call| call.method_ir.method.name == "fresh" }
      factory.method_ir.return_choice.should_not be_nil
      base = plan.invocation_root_slot(factory.result_id).not_nil!
      mode = AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields
      proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, mode)
      {base, base + 1}.each { |slot| proof.borrowed_root?(slot).should be_true }
      later = plan.construction_root_slot(program.constructions.last.logical_object_id)
      schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!
      schedule.branch_releases[factory.result_id].size.should eq(2)
      schedule.loans.has_key?(later).should be_false
      getter = program.invocations.find! { |call| call.method_ir.method.name == "link" }
      main = last_use_main(AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode))
      main.should contain("%value_#{getter.result_id} = load volatile ptr, ptr %selected_root_#{factory.result_id}")
      {base, base + 1}.each do |slot|
        main.should contain("icmp eq ptr %selected_root_#{factory.result_id}, %borrowed_root_#{slot}")
        main.scan("store volatile ptr null, ptr %borrowed_root_#{slot}\n").size.should eq(2)
      end
    end
  end

  it "projects a borrowed factory result as the target of a later choice getter" do
    template = File.read(File.join(__DIR__, "fixtures/instance-bridge-inverted-choice/main.cr"))
    definitions = template.split("x = Node.new", 2).first.sub("class Node", <<-CRYSTAL)
      class Node
        def fresh(value : ::Int32) : ::Node
          result = ::Node.new(value)
          result
        end
      CRYSTAL
    program = build_foreign_graph_variant(definitions + <<-CRYSTAL)
      x = Node.new(11)
      y = Node.new(71)
      z = Node.new(91)
      factory = Holder.new(x, y)
      first = factory.choose(x, y, z, 1)
      later = x.fresh(19)
      second = factory.choose(later, y, z, 0)
      saved = second.item(0)
      puts(saved.read(1))
      puts(first.item(0).read(1))
      CRYSTAL
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, FACTORY_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
      factory = program.invocations.find! { |call| call.method_ir.method.name == "fresh" }
      borrower = plan.invocation_result_root_slot(factory.result_id).not_nil!
      getter = program.invocations.find! { |call| call.method_ir.method.name == "item" }
      main = last_use_main(AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode))
      main.should match(/%choice_root_#{getter.result_id}_select_\d+ = select i1 [^\n]*ptr %borrowed_root_#{borrower}/)
    end
  end

  it "requires a usable run on every arm even when one arm has a valid pair" do
    prefix = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr")).split("  def local(", 2).first
    program = build_foreign_graph_variant(prefix + <<-CRYSTAL)
        def choose(flag : ::Int32) : ::Node
          grand = ::Node.new(11)
          child = ::Node.new(23)
          root = ::Node.new(37)
          other_child = ::Node.new(53)
          other_root = ::Node.new(71)
          child.replace(grand, 0)
          root.replace(child, 0)
          other_root.replace(other_child, 0)
          if flag > 0
            root
          else
            other_root
          end
        end

        def fresh(flag : ::Int32) : ::Node
          a = ::Node.new(83)
          b = ::Node.new(97)
          a.replace(b, 0)
          a
        end
      end

      owner = Node.new(1)
      selected = owner.choose(0)
      child = selected.link(0)
      grand = child.link(0)
      made = owner.fresh(1)
      puts(made.link(0).read(1))
      puts(child.read(1))
      puts(grand.read(1))
      puts(owner.read(1))
      CRYSTAL
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, FACTORY_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      donor = program.invocations.find! { |call| call.method_ir.method.name == "choose" }
      factory = program.invocations.find! { |call| call.method_ir.method.name == "fresh" }
      schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!
      schedule.branch_releases[donor.result_id].size.should eq(2)
      base = plan.invocation_root_slot(factory.result_id).not_nil!
      {base, base + 1}.each { |slot| schedule.loans.has_key?(slot).should be_false }
    end
  end
end

private CHAIN_REUSE_ROOT_POLICY     = "registered-static-root-table-chain-reuse-v9"
private PREFIX_REUSE_ROOT_POLICY    = "registered-static-root-table-prefix-reuse-v10"
private COMPONENT_REUSE_ROOT_POLICY = "registered-static-root-table-component-reuse-v11"
private PROVED_REUSE_ROOT_POLICY    = "registered-static-root-table-proved-reuse-v12"
private BUDGET_REUSE_ROOT_POLICY    = "registered-static-root-table-budget-reuse-v13"
private DEADLINE_REUSE_ROOT_POLICY  = "registered-static-root-table-deadline-reuse-v14"
private FRAGMENT_REUSE_ROOT_POLICY  = "registered-static-root-table-fragment-reuse-v15"
private OFFSET_REUSE_ROOT_POLICY    = "registered-static-root-table-offset-reuse-v16"

# The factories return one of two disjoint lists of width 4, 2 or 1.
private def root_loan_factories(*, virtual_pick_prefix : Bool = false, forwarders : Bool = false,
                                striped_middle : Bool = false, virtual_middle_gap : Bool = false,
                                tail_factory : Bool = false, extra_method : String = "", & : String::Builder ->)
  prefix = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr")).split("  def local(", 2).first
  source = String.build do |io|
    io << prefix
    if forwarders
      io << "  def keep(other : ::Node) : ::Node\n    self\n  end\n"
      io << "  def forward(other : ::Node) : ::Node\n    other\n  end\n"
    end
    factories = {"wide" => 8, "middle" => 4, "pick" => 2}
    io << extra_method
    factories["tail"] = 4 if tail_factory
    factories.each do |name, count|
      io << "    def #{name}(flag : ::Int32) : ::Node\n"
      if virtual_pick_prefix && name == "pick"
        io << "      unused = ::Node.new(19)\n      unused.step(1)\n"
      end
      count.times do |i|
        if virtual_middle_gap && name == "middle" && i == 1
          io << "      unused = ::Node.new(19)\n      unused.step(1)\n"
        end
        io << "      n#{i} = ::Node.new(#{i + 10})\n"
      end
      half = count // 2
      if striped_middle && name == "middle"
        2.times { |arm| io << "      n#{arm}.replace(n#{arm + 2}, 0)\n" }
        io << "      if flag > 0\n        n0\n      else\n        n1\n      end\n    end\n"
      else
        2.times do |arm|
          start = arm * half
          (half - 1).times { |offset| io << "      n#{start + offset}.replace(n#{start + offset + 1}, 0)\n" }
        end
        offset = name == "tail" ? 1 : 0
        io << "      if flag > 0\n        n#{offset}\n      else\n        n#{half + offset}\n      end\n    end\n"
      end
    end
    io << "  end\nowner = Node.new(1)\n"
    yield io
    io << "puts(owner.read(1))\n"
  end
  build_foreign_graph_variant(source)
end

# Project logical roots onto the surviving physical slots after SROA.
private def root_loan_projection(plan, proof)
  projection = Array(Int32?).new(plan.root_slot_count) { |i| i }
  plan.program.invocations.each do |call|
    first = plan.invocation_root_slot(call.result_id) || next
    call.method_ir.allocations.each_with_index do |allocation, offset|
      projection[first + offset] = nil if proof.virtual_allocation?(call.method_ir, allocation.result_id.not_nil!)
    end
  end
  rank = 0
  projection.each_index do |slot|
    next if projection[slot].nil?
    projection[slot] = rank
    rank += 1
  end
  projection
end

# Keep all results live across the final construction, then consume
# the results of each chain in reverse order.
private def chained_root_loan_program(groups : Int32, *, short_parent : Bool = false, overlap : Bool = false)
  root_loan_factories do |io|
    groups.times do |i|
      io << "a#{i} = owner.wide(#{i})\nb#{i} = owner.middle(#{i})\nc#{i} = owner.pick(#{i})\nd#{i} = Node.new(99)\n"
      io << "e#{i} = Node.new(101)\n" if overlap
    end
    groups.times do |i|
      io << "puts(c#{i}.read(1))\n" if short_parent
      io << "puts(d#{i}.read(1))\n"
      io << "puts(e#{i}.read(1))\n" if overlap
      io << "puts(c#{i}.read(1))\n" unless short_parent
      io << "puts(b#{i}.read(1))\nputs(a#{i}.read(1))\n"
    end
  end
end

# Each pick publishes one slot on each arm. Keep the result deadlines in
# source order so later picks cannot borrow earlier picks during construction.
private def indexed_root_loan_program(count : Int32, *, expire : Bool = false)
  root_loan_factories do |io|
    (count + 1).times { |i| io << "p#{i} = owner.pick(#{i})\n" }
    if expire
      (1..count).each { |i| io << "puts(p#{i}.read(1))\n" }
      count.times { |i| io << "t#{i} = Node.new(99)\nputs(t#{i}.read(1))\n" }
      io << "puts(p0.read(1))\n"
    else
      (count + 1).times { |i| io << "b#{i} = Node.new(99)\n" }
      (count + 1).times { |i| io << "puts(b#{i}.read(1))\n" }
      (count + 1).times { |i| io << "puts(p#{i}.read(1))\n" }
    end
  end
end

describe "chained factory root slot loans" do
  it "finds an older lender after many same-width sources expire" do
    program = indexed_root_loan_program(48, expire: true)
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, CHAIN_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      picks = program.invocations.select { |call| call.method_ir.method.name == "pick" }
      targets = program.constructions.skip(1).map { |construction| plan.construction_root_slot(construction.logical_object_id) }
      schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: 4096).not_nil!
      targets.size.should eq(48)
      schedule.branch_releases.size.should eq(49)
      targets.each { |target| schedule.loans[target].result_id.should eq(picks.first.result_id) }
    end
  end

  it "finds older same-width lenders while newer loans remain occupied" do
    count = 64
    program = indexed_root_loan_program(count)
    # Establish that graph replay alone fits the budget. The pressure comes
    # from selecting lenders, rather than enumerating branch alternatives.
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, BRANCH_GRAPH_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      replay = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: 4096).not_nil!
      replay.branch_releases.size.should eq(count + 1)
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, CHAIN_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      picks = program.invocations.select { |call| call.method_ir.method.name == "pick" }
      borrowers = program.constructions.skip(1).map { |construction| plan.construction_root_slot(construction.logical_object_id) }
      schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: 4096).not_nil!
      borrowers.size.should eq(count + 1)
      schedule.branch_releases.size.should eq(count + 1)
      schedule.loans.size.should eq(count + 1)
      borrowers.each_with_index do |slot, i|
        schedule.loans[slot].result_id.should eq(picks[count - i].result_id)
      end
    end
  end

  it "reuses an expired loan while a newer donor remains occupied" do
    program = root_loan_factories do |io|
      io << <<-CRYSTAL
        p0 = owner.pick(0)
        p1 = owner.pick(1)
        b0 = Node.new(31)
        b1 = Node.new(37)
        puts(b1.read(1))
        b2 = Node.new(41)
        puts(b2.read(1))
        puts(b0.read(1))
        puts(p0.read(1))
        puts(p1.read(1))
        CRYSTAL
      io << '\n'
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, CHAIN_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      picks = program.invocations.select { |call| call.method_ir.method.name == "pick" }
      borrowers = program.constructions.skip(1).map { |construction| plan.construction_root_slot(construction.logical_object_id) }
      schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!
      borrowers.map { |slot| schedule.loans[slot].result_id }.should eq([picks[1].result_id, picks[0].result_id, picks[0].result_id])
      schedule.loans[borrowers[1]].donors.should eq(schedule.loans[borrowers[2]].donors)
    end
  end

  it "skips a free start whose next slot is the receiver of the allocating call" do
    program = root_loan_factories do |io|
      io << <<-CRYSTAL
        source = owner.wide(1)
        first = Node.new(31)
        second = Node.new(37)
        puts(first.read(1))
        pair = second.pick(1)
        puts(pair.read(1))
        puts(source.read(1))
        CRYSTAL
      io << '\n'
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, CHAIN_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!
      source, pair = {"wide", "pick"}.map do |name|
        call = program.invocations.find! { |c| c.method_ir.method.name == name }
        plan.invocation_root_slot(call.result_id).not_nil!
      end
      borrowers = program.constructions.skip(1).map { |c| plan.construction_root_slot(c.logical_object_id) }
      # The first loan expires before pick. The second is live through
      # pick itself, so the pair must use offsets 2 and 3 on both arms.
      (borrowers + [pair, pair + 1]).each_with_index do |slot, offset|
        schedule.loans[slot].donors.should eq({source => source + 4 + offset, source + 4 => source + offset})
      end
    end
  end

  it "bounds split width and deadline maxima even below the global visit cap" do
    # Each pair supplies both bounds, but the wide member expires before
    # the width-two requests and its long-lived sibling has only one slot.
    program = root_loan_factories do |io|
      24.times { |i| io << "a#{i} = owner.middle(1)\nb#{i} = owner.pick(1)\n" }
      24.times { |i| io << "puts(a#{i}.read(1))\n" }
      60.times { |i| io << "c#{i} = owner.pick(1)\nputs(c#{i}.read(1))\n" }
      24.times { |i| io << "puts(b#{i}.read(1))\n" }
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, BRANCH_GRAPH_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!.branch_releases.size.should eq(108)
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, CHAIN_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!
      schedule.branch_releases.should be_empty
      schedule.loans.should be_empty
    end
    # The refinement limit stops this search before any request fits.
    # Its exhaustion cannot revoke the already proven branch clears.
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, PREFIX_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!
      schedule.branch_releases.size.should eq(108)
      schedule.loans.should be_empty
    end
  end

  it "re-lends only surviving offsets after SROA leaves holes in both factories" do
    program = factory_root_loan_program(virtual: true, choice: true)
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, CHAIN_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      first, second = {"choose", "fresh"}.map { |name| program.invocations.find! { |call| call.method_ir.method.name == name } }
      base = plan.invocation_root_slot(second.result_id).not_nil!
      last = plan.construction_root_slot(program.constructions.last.logical_object_id)
      mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
      proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, mode)
      proof.physical_allocation_count(first.method_ir).should eq(4)
      proof.physical_allocation_count(second.method_ir).should eq(2)
      proof.physical_root_count.should eq(5)
      proof.borrowed_root?(base + 1).should be_false
      proof.borrowed_roots(second.result_id).not_nil![last].should eq({base => base + 2, base + 2 => base})
      main = last_use_main(AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode))
      main.should_not contain("%borrowed_root_#{base + 1}")
      main.should contain("%borrowed_root_#{last} = phi ptr")
    end
  end

  it "requires a sufficient immediate deadline even when the original donor lives longer" do
    program = chained_root_loan_program(1, short_parent: true)
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, CHAIN_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!
      schedule.loans.size.should eq(6)
      last = plan.construction_root_slot(program.constructions.last.logical_object_id)
      schedule.loans.has_key?(last).should be_false
    end
  end

  it "excludes overlapping siblings even when both fit the immediate deadline" do
    program = chained_root_loan_program(1, overlap: true)
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, CHAIN_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      parent = program.invocations.find! { |call| call.method_ir.method.name == "pick" }
      d, e = program.constructions.last(2).map { |construction| plan.construction_root_slot(construction.logical_object_id) }
      schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!
      schedule.loans[d].result_id.should eq(parent.result_id)
      schedule.loans.has_key?(e).should be_false
    end
  end

  it "re-lends multi-slot reservations through four consecutive generations" do
    program = chained_root_loan_program(1)
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, CHAIN_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      calls = {"wide", "middle", "pick"}.map { |name| program.invocations.find! { |call| call.method_ir.method.name == name } }
      bases = calls.map { |call| plan.invocation_root_slot(call.result_id).not_nil! }
      d = plan.construction_root_slot(program.constructions.last.logical_object_id)
      schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!
      calls.map(&.method_ir.allocation_count).should eq({8, 4, 2})
      {1, 2}.each do |generation|
        count = calls[generation].method_ir.allocation_count
        count.times do |offset|
          loan = schedule.loans[bases[generation] + offset]
          loan.result_id.should eq(calls[generation - 1].result_id)
          loan.donors.keys.to_set.should eq(Set{bases[generation - 1], bases[generation - 1] + count})
        end
      end
      schedule.loans[d].result_id.should eq(calls[2].result_id)
      main = last_use_main(AdamasV2::LLVMNativeInstanceEmitter.emit(plan, AdamasV2::NativeInstanceOptimizationMode::Direct))
      main.should contain("icmp eq ptr %selected_root_#{calls[2].result_id}, %borrowed_root_#{bases[2]}")
      main.should contain("ptr %borrowed_root_#{d}")
      schedule.loans[d].donors.keys.to_set.should eq(Set{bases[2], bases[2] + 1})
    end
  end

  it "handles independent deep chains without enumerating their combined choices" do
    program = chained_root_loan_program(10)
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, CHAIN_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: 4096).not_nil!
      schedule.loans.size.should eq(70)
      schedule.branch_releases.size.should eq(30)
      mode = AdamasV2::NativeInstanceOptimizationMode::Direct
      proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, mode)
      proof.physical_root_count.should eq(81)
      main = last_use_main(AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode))
      phis = main.lines.select { |line| line.includes?("%borrowed_root_") && line.includes?(" = phi ptr ") }
      phis.size.should eq(70)
      phis.sum(&.count('[')).should eq(140)
      phis.all? { |line| line.count('[') == 2 }.should be_true
    end
  end

  it "charges the final hop and discards earlier loans when one visit short" do
    program = chained_root_loan_program(1)
    replay = 0
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, BRANCH_GRAPH_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      replay = (0..256).find! do |budget|
        !AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: budget).not_nil!.branch_releases.empty?
      end
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, CHAIN_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      # Three searches, two arms per search and widths 4, 2 and 1 on each arm.
      limit = replay + 3 * (1 + 2) + 2 * (4 + 2 + 1)
      full = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: limit).not_nil!
      full.loans.size.should eq(7)
      full.branch_releases.should_not be_empty
      short = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: limit - 1).not_nil!
      short.loans.should be_empty
      short.branch_releases.should be_empty
    end
  end

  it "needs only the single-chain budget per group through 51 independent chains" do
    program = chained_root_loan_program(51)
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, CHAIN_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: 51 * 80).not_nil!
      schedule.loans.size.should eq(51 * 7)
      schedule.branch_releases.size.should eq(51 * 3)
    end
  end

  it "keeps the hard cap on large chains and falls back to the entire v4 schedule" do
    program = chained_root_loan_program(52)
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, CHAIN_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      exhausted = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: 100_000).not_nil!
      exhausted.loans.should be_empty
      exhausted.branch_releases.should be_empty
      with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, REUSABLE_ROOT_POLICY) do |fallback_path|
        fallback = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(fallback_path))
        exhausted.releases.should eq(AdamasV2::NativeInstanceRootLifetime.analyze(fallback).not_nil!.releases)
      end
    end
  end
end

describe "prefix factory root slot loans" do
  it "publishes only complete ranges at every search boundary after complete replay" do
    program = chained_root_loan_program(1)
    replay = 0
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, BRANCH_GRAPH_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      replay = (0..256).find! do |budget|
        !AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: budget).not_nil!.branch_releases.empty?
      end
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, CHAIN_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      full = AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!
      calls = {"middle", "pick"}.map { |name| program.invocations.find! { |call| call.method_ir.method.name == name } }
      middle, pick = calls.map { |call| plan.invocation_root_slot(call.result_id).not_nil! }
      last = plan.construction_root_slot(program.constructions.last.logical_object_id)
      middle_slots = (middle...(middle + 4)).to_a
      pick_slots = (pick...(pick + 2)).to_a
      full.loans.keys.to_set.should eq((middle_slots + pick_slots + [last]).to_set)
      with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, PREFIX_REUSE_ROOT_POLICY) do |prefix_path|
        prefix = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(prefix_path))
        with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, REUSABLE_ROOT_POLICY) do |fallback_path|
          fallback = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(fallback_path))
          v4 = AdamasV2::NativeInstanceRootLifetime.analyze(fallback).not_nil!
          {0, replay - 1}.each do |budget|
            incomplete = AdamasV2::NativeInstanceRootLifetime.analyze(prefix, max_choice_visits: budget).not_nil!
            incomplete.releases.should eq(v4.releases)
            incomplete.branch_releases.should be_empty
            incomplete.loans.should be_empty
          end
        end
        # One search for each factory and the final object: 11, 7 and 5
        # visits. The intermediate factory must publish neither offset if
        # the last arm or last offset runs out of budget.
        (0..23).each do |search_budget|
          schedule = AdamasV2::NativeInstanceRootLifetime.analyze(prefix, max_choice_visits: replay + search_budget).not_nil!
          expected = if search_budget < 11
                       [] of Int32
                     elsif search_budget < 18
                       middle_slots
                     elsif search_budget < 23
                       middle_slots + pick_slots
                     else
                       middle_slots + pick_slots + [last]
                     end
          schedule.loans.should eq(full.loans.select { |slot, _| expected.includes?(slot) })
          schedule.releases.should eq(full.releases)
          schedule.branch_releases.should eq(full.branch_releases)
        end
      end
    end
  end

  it "packs the completed prefix of a capped chain and leaves the suffix static" do
    program = chained_root_loan_program(52)
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, PREFIX_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!
      wide = program.invocations.select { |call| call.method_ir.method.name == "wide" }
      middle = program.invocations.select { |call| call.method_ir.method.name == "middle" }
      picks = program.invocations.select { |call| call.method_ir.method.name == "pick" }
      last = program.constructions.skip(1).map { |c| plan.construction_root_slot(c.logical_object_id) }
      middle.size.should eq(52)
      picks.size.should eq(52)
      last.size.should eq(52)
      expected = {} of Int32 => Int32
      49.times do |i|
        middle_base = plan.invocation_root_slot(middle[i].result_id).not_nil!
        pick_base = plan.invocation_root_slot(picks[i].result_id).not_nil!
        4.times { |offset| expected[middle_base + offset] = wide[i].result_id }
        2.times { |offset| expected[pick_base + offset] = middle[i].result_id }
        expected[last[i]] = picks[i].result_id
      end
      schedule.loans.transform_values(&.result_id).should eq(expected)
      schedule.loans.each_value { |loan| loan.donors.size.should eq(2) }
      schedule.branch_releases.size.should eq(156)
      AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: Int32::MAX).should eq(schedule)
      mode = AdamasV2::NativeInstanceOptimizationMode::Direct
      proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, mode)
      proof.physical_root_count.should eq(438)
      expected.each_key do |slot|
        proof.borrowed_root?(slot).should be_true
        proof.projected_root_slot(slot).should be_nil
      end
      last.skip(49).each do |slot|
        proof.borrowed_root?(slot).should be_false
        proof.projected_root_slot(slot).should_not be_nil
      end
      main = last_use_main(AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode))
      phis = main.scan(/%borrowed_root_(\d+) = phi ptr/).map { |match| match[1].to_i }
      phis.sort.should eq(expected.keys.sort)
    end
  end

  it "preserves complete plans and emitted layout when the search fits" do
    program = factory_root_loan_program(virtual: true, choice: true)
    baseline = nil
    baseline_ir = ""
    baseline_count = 0
    mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, CHAIN_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      baseline = AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!
      baseline_count = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, mode).physical_root_count
      baseline_ir = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode)
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, PREFIX_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!
      schedule.releases.should eq(baseline.not_nil!.releases)
      schedule.branch_releases.should eq(baseline.not_nil!.branch_releases)
      schedule.loans.should eq(baseline.not_nil!.loans)
      proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, mode)
      proof.physical_root_count.should eq(baseline_count)
      projection = root_loan_projection(plan, proof)
      projected = AdamasV2::NativeInstanceRootLifetime.analyze(plan, projection: projection).not_nil!
      factory = program.invocations.find! { |call| call.method_ir.method.name == "fresh" }
      base = plan.invocation_root_slot(factory.result_id).not_nil!
      {base, base + 2}.each do |slot|
        schedule.loans.has_key?(slot).should be_false
        projected.loans.has_key?(slot).should be_true
        proof.borrowed_root?(slot).should be_true
      end
      projection[base + 1].should be_nil
      proof.borrowed_root?(base + 1).should be_false
      ir = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode)
      ir.should eq(baseline_ir)
      main = last_use_main(ir)
      projected.loans.each_key { |slot| main.should contain("%borrowed_root_#{slot} = phi ptr") }

      # Stop one visit short of lending the final singleton. The two
      # surviving offsets still form one complete projected factory run.
      last = plan.construction_root_slot(program.constructions.last.logical_object_id)
      complete = (1..128).find! do |budget|
        AdamasV2::NativeInstanceRootLifetime.analyze(plan, projection: projection, max_choice_visits: budget).not_nil!.loans.has_key?(last)
      end
      bounded = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, mode, max_choice_visits: complete - 1)
      bounded.physical_root_count.should eq(6)
      bounded.projected_root_slot(last).should_not be_nil
      (0...plan.root_slot_count).select { |slot| bounded.borrowed_root?(slot) }.should eq([base, base + 2])
    end
  end

  it "keeps opaque observers and recursive effects on the conservative layout" do
    {"foreign-self", "thread-publication", "recursive-retention"}.each do |fixture|
      source = File.read(File.join(__DIR__, "fixtures/instance-bridge-#{fixture}/main.cr"))
      program = build_foreign_graph_variant(source)
      layouts = [REUSABLE_ROOT_POLICY, PREFIX_REUSE_ROOT_POLICY, COMPONENT_REUSE_ROOT_POLICY].map do |policy|
        ir = ""
        with_last_use_root_policy(policy: policy) do |path|
          plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
          ir = AdamasV2::LLVMNativeInstanceEmitter.emit(plan)
        end
        ir
      end
      layouts.uniq.size.should eq(1)
    end
  end

  it "withholds root retirement when a finalizer can observe lifetime" do
    source = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr"))
    source = source.sub("  def initialize", "  def finalize : ::Int32\n    0\n  end\n\n  def initialize")
    program = build_foreign_graph_variant(source)
    {PREFIX_REUSE_ROOT_POLICY, COMPONENT_REUSE_ROOT_POLICY}.each do |policy|
      with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, policy) do |path|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
        AdamasV2::NativeInstanceRootLifetime.analyze(plan).should be_nil
        mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
        proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, mode)
        proof.physical_root_count.should eq(plan.root_slot_count)
        last_use_main(AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode)).should_not contain("store volatile ptr null, ptr %root_slot_")
      end
    end
  end
end

describe "component factory root lifetimes" do
  it "keeps complete components at every shared replay boundary" do
    program = chained_root_loan_program(1)
    full = nil
    fallback = nil
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, PREFIX_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      full = AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, REUSABLE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      fallback = AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, COMPONENT_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      calls = {"wide", "middle", "pick"}.map do |name|
        program.invocations.find! { |call| call.method_ir.method.name == name }
      end
      full.not_nil!.branch_releases.keys.to_set.should eq(calls.map(&.result_id).to_set)
      # Replay costs 29, 17 and 11 visits. A component interrupted on its
      # final visit must publish none of its branch clears.
      {0, 28, 29, 45, 46, 56, 57}.each do |budget|
        count = budget < 29 ? 0 : (budget < 46 ? 1 : (budget < 57 ? 2 : 3))
        schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: budget).not_nil!
        ids = calls.first(count).map(&.result_id).to_set
        schedule.branch_releases.should eq(full.not_nil!.branch_releases.select { |id, _| ids.includes?(id) })
        calls.each_with_index do |call, index|
          first = plan.invocation_root_slot(call.result_id).not_nil!
          call.method_ir.allocation_count.times do |offset|
            slot = first + offset
            expected = index < count ? full.not_nil!.releases : fallback.not_nil!.releases
            graph_release_index(schedule.releases, slot).should eq(graph_release_index(expected, slot))
            schedule.loans.has_key?(slot).should be_false if index >= count
          end
        end
      end
      complete = AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!
      complete.releases.should eq(full.not_nil!.releases)
      complete.branch_releases.should eq(full.not_nil!.branch_releases)
      complete.loans.should eq(full.not_nil!.loans)
    end
  end

  it "retains 215 complete factory schedules at the global cap" do
    program = chained_root_loan_program(72)
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, COMPONENT_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!
      picks = program.invocations.select { |call| call.method_ir.method.name == "pick" }
      wide = program.invocations.select { |call| call.method_ir.method.name == "wide" }
      middle = program.invocations.select { |call| call.method_ir.method.name == "middle" }
      expected = (wide + middle + picks.first(71)).map(&.result_id).to_set
      schedule.branch_releases.keys.to_set.should eq(expected)
      schedule.branch_releases.has_key?(picks.last.result_id).should be_false
      AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: Int32::MAX).should eq(schedule)
    end
  end

  it "retires dead allocations precisely only in completed components" do
    prefix = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr")).split("  def local(", 2).first
    program = build_foreign_graph_variant(prefix + <<-CRYSTAL)
        def choose(flag : ::Int32) : ::Node
          dead = ::Node.new(flag)
          a = ::Node.new(11)
          b = ::Node.new(37)
          if flag > 0
            a
          else
            b
          end
        end
      end
      owner = Node.new(1)
      a = owner.choose(0)
      b = owner.choose(1)
      extra = Node.new(99)
      puts(a.read(1))
      puts(b.read(1))
      puts(extra.read(1))
      puts(owner.read(1))
      CRYSTAL
    replay = 0
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, PREFIX_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      # Both invocations have the same sealed body and replay cost.
      replay = (0..256).find! do |budget|
        AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: budget).not_nil!.branch_releases.size == 2
      end
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, COMPONENT_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      calls = program.invocations.select { |call| call.method_ir.method.name == "choose" }
      schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: replay // 2).not_nil!
      schedule.branch_releases.keys.to_set.should eq(Set{calls[0].result_id})
      first, second = calls.map { |call| plan.invocation_root_slot(call.result_id).not_nil! }
      graph_release_index(schedule.releases, first).should eq(program.instructions.index!(calls[0]))
      graph_release_index(schedule.releases, second).should be > program.instructions.index!(calls[1])

      direct = AdamasV2::NativeInstanceOptimizationMode::Direct
      conservative = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, direct, max_choice_visits: 0)
      mixed = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, direct, max_choice_visits: replay // 2)
      conservative.physical_root_count.should eq(8)
      mixed.physical_root_count.should eq(7)
      extra = plan.construction_root_slot(program.constructions.last.logical_object_id)
      mixed.projected_root_slot(extra).should eq(mixed.projected_root_slot(first))
    end
  end

  it "includes late overwritten edges when deciding whether a component fits" do
    {false, true}.each do |connect|
      program = root_loan_factories do |io|
        io << "independent = owner.pick(0)\na = owner.wide(0)\nb = owner.pick(0)\n"
        if connect
          io << "puts(a.replace(b, 0))\nsaved = a.link(0)\n"
          io << "replacement = Node.new(99)\nputs(a.replace(replacement, 0))\nputs(saved.read(1))\n"
        else
          io << "puts(b.read(1))\n"
        end
        io << "puts(a.read(1))\nputs(independent.read(1))\n"
      end
      with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, COMPONENT_REUSE_ROOT_POLICY) do |path|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
        calls = program.invocations.select { |call| {"wide", "pick"}.includes?(call.method_ir.method.name) }
        schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: 40).not_nil!
        expected = connect ? [calls[0].result_id] : [calls[0].result_id, calls[1].result_id]
        schedule.branch_releases.keys.to_set.should eq(expected.to_set)
      end
    end
  end

  it "uses the unspent visits after rejecting an oversized matrix without refunding its guard" do
    program = root_loan_factories do |io|
      io << "large = owner.wide(0)\nsmall = owner.pick(1)\nputs(large.read(1))\nputs(small.read(1))\n"
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, COMPONENT_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      pick = program.invocations.find! { |call| call.method_ir.method.name == "pick" }
      # Wide pays for its guard but cannot reserve its 16-entry matrix.
      # Only the second run has the 11 visits needed by the later pick.
      short = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: 11).not_nil!
      short.branch_releases.should be_empty
      exact = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: 12).not_nil!
      exact.branch_releases.keys.should eq([pick.result_id])
      exact.loans.should be_empty
    end
  end

  it "withholds even an affordable loan when another component failed replay" do
    program = root_loan_factories do |io|
      io << "a = owner.pick(0)\nextra = Node.new(99)\nb = owner.wide(1)\n"
      io << "puts(extra.read(1))\nputs(b.read(1))\nputs(a.read(1))\n"
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, COMPONENT_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      extra = plan.construction_root_slot(program.constructions.last.logical_object_id)
      full = AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!
      full.loans.has_key?(extra).should be_true
      # Pick finishes in 11 visits. Wide spends one on its guard and
      # cannot reserve its matrix. The remaining 11 could fund a loan.
      mixed = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: 23).not_nil!
      mixed.branch_releases.keys.should eq([full.loans[extra].result_id])
      mixed.loans.should be_empty
    end
  end

  it "rolls back a failed final propagation and still proves an exact later call" do
    prefix = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr")).split("  def local(", 2).first
    program = build_foreign_graph_variant(prefix + <<-CRYSTAL)
        def choose(flag : ::Int32) : ::Node
          dead = ::Node.new(10)
          root = ::Node.new(flag)
          x = ::Node.new(11)
          y = ::Node.new(37)
          if flag > 0
            root.replace(x, 0)
          else
            root.replace(y, 0)
          end
          root
        end

        def steady(flag : ::Int32) : ::Node
          dead = ::Node.new(20)
          result = ::Node.new(flag)
          result
        end
      end
      owner = Node.new(1)
      first = owner.choose(0)
      second = owner.steady(1)
      puts(first.read(1))
      puts(second.read(1))
      CRYSTAL
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, COMPONENT_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      choose, steady, read = program.invocations
      first = plan.invocation_root_slot(choose.result_id).not_nil!
      second = plan.invocation_root_slot(steady.result_id).not_nil!
      # One guard visit followed by two final-edge visits. At two visits
      # the first dead slot must revert to the component's last use.
      {0, 2, 3}.each do |budget|
        releases = AdamasV2::NativeInstanceRootLifetime.releases(plan, max_choice_visits: budget).not_nil!
        graph_release_index(releases, first).should eq(program.instructions.index!(budget == 3 ? choose : read))
        (1..3).each do |offset|
          graph_release_index(releases, first + offset).should eq(program.instructions.index!(read))
        end
        graph_release_index(releases, second).should eq(program.instructions.index!(steady))
      end
    end
  end

  it "charges both forwarding operands and resolves only the chosen result across components" do
    prefix = File.read(File.join(PARTIAL_GRAPH_PROJECT, "main.cr")).split("  def local(", 2).first
    {"left.keep(right)", "right.pick(left)"}.each do |forward|
      program = build_foreign_graph_variant(prefix + <<-CRYSTAL)
          def choose(flag : ::Int32) : ::Node
            a = ::Node.new(11)
            b = ::Node.new(37)
            if flag > 0
              a
            else
              b
            end
          end

          def keep(other : ::Node) : ::Node
            self
          end

          def pick(other : ::Node) : ::Node
            other
          end
        end
        owner = Node.new(1)
        left = owner.choose(1)
        right = owner.choose(0)
        saved = #{forward}
        puts(saved.read(1))
        CRYSTAL
      with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, COMPONENT_REUSE_ROOT_POLICY) do |path|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
        left, right, call, read = program.invocations
        {12, 13, 23, 24}.each do |budget|
          schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: budget).not_nil!
          schedule.branch_releases.has_key?(left.result_id).should eq(budget >= 13)
          schedule.branch_releases.has_key?(right.result_id).should eq(budget >= 24)
          {left => read, right => call}.each do |factory, last|
            first = plan.invocation_root_slot(factory.result_id).not_nil!
            2.times do |offset|
              graph_release_index(schedule.releases, first + offset).should eq(program.instructions.index!(last))
            end
          end
        end
      end
    end
  end
end

describe "proved component root slot loans" do
  it "preserves full chained and projected schedules from v10 through v13" do
    program = factory_root_loan_program(virtual: true, choice: true)
    mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
    policies = [PREFIX_REUSE_ROOT_POLICY, COMPONENT_REUSE_ROOT_POLICY, PROVED_REUSE_ROOT_POLICY, BUDGET_REUSE_ROOT_POLICY]
    results = policies.map do |policy|
      result = nil
      with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, policy) do |path|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
        full = AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!
        proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, mode)
        projection = root_loan_projection(plan, proof)
        projected = AdamasV2::NativeInstanceRootLifetime.analyze(plan, projection: projection).not_nil!
        result = {full, projected, proof.physical_root_count, AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode)}
      end
      result.not_nil!
    end
    results.skip(1).each { |result| result.should eq(results.first) }
  end

  it "re-lends a proved range even when a later component fails" do
    program = root_loan_factories do |io|
      io << "a = owner.middle(0)\nb = owner.pick(0)\nd = Node.new(99)\nf = owner.wide(1)\n"
      io << "puts(f.read(1))\nputs(d.read(1))\nputs(b.read(1))\nputs(a.read(1))\n"
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, PROVED_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      a, b = program.invocations.select { |call| {"middle", "pick"}.includes?(call.method_ir.method.name) }
      base = plan.invocation_root_slot(b.result_id).not_nil!
      d = plan.construction_root_slot(program.constructions.last.logical_object_id)
      # Replay costs 17 + 11 + 1, then the searches cost 7 + 5.
      short = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: 40).not_nil!
      exact = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: 41).not_nil!
      short.loans.keys.sort.should eq([base, base + 1])
      exact.loans[base].result_id.should eq(a.result_id)
      exact.loans[base + 1].result_id.should eq(a.result_id)
      short.loans.has_key?(d).should be_false
      exact.loans[d].result_id.should eq(b.result_id)
      exact.loans[d].donors.keys.to_set.should eq(Set{base, base + 1})
    end
  end

  it "uses the real cap residual for a width-four loan" do
    program = root_loan_factories do |io|
      71.times do |i|
        io << "a#{i} = owner.wide(0)\nb#{i} = owner.middle(0)\nc#{i} = owner.pick(0)\nd#{i} = Node.new(99)\n"
      end
      3.times { |i| io << "p#{i} = owner.pick(0)\n" }
      io << "failed = owner.wide(0)\nputs(failed.read(1))\n"
      71.times do |i|
        io << "puts(d#{i}.read(1))\nputs(c#{i}.read(1))\nputs(b#{i}.read(1))\nputs(a#{i}.read(1))\n"
      end
      3.times { |i| io << "puts(p#{i}.read(1))\n" }
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, COMPONENT_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      old = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: 4096).not_nil!
      old.branch_releases.size.should eq(216)
      old.loans.should be_empty
      AdamasV2::NativeInstanceOptimizationSchedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::Direct)
        .physical_root_count.should eq(1080)
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, PROVED_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      wide, middle = program.invocations.select { |call| {"wide", "middle"}.includes?(call.method_ir.method.name) }.first(2)
      base = plan.invocation_root_slot(middle.result_id).not_nil!
      # 71 * 57 + 3 * 11 replay visits, then one failed guard.
      # The width-four loan costs 1 + 2 * (1 + 4) visits.
      short = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: 4091).not_nil!
      exact = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: 4092).not_nil!
      short.loans.should be_empty
      exact.branch_releases.should eq(short.branch_releases)
      exact.loans.keys.sort.should eq((base...(base + 4)).to_a)
      4.times { |i| exact.loans[base + i].result_id.should eq(wide.result_id) }
      capped = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: Int32::MAX).not_nil!
      capped.branch_releases.size.should eq(216)
      capped.loans.should eq(exact.loans)
      proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::Direct, max_choice_visits: 4096)
      proof.physical_root_count.should eq(plan.root_slot_count - 4)
      (base...(base + 4)).each { |slot| proof.borrowed_root?(slot).should be_true }
    end
  end

  it "reopens a loan even when the next allocation belongs to an interrupted component" do
    program = root_loan_factories do |io|
      io << "a = owner.pick(0)\nearly = Node.new(31)\n"
      io << "y = owner.wide(early.read(0))\nlast = Node.new(37)\n"
      io << "puts(last.read(1))\nputs(y.read(1))\nputs(a.read(1))\n"
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, PROVED_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      early, last = program.constructions.skip(1).map { |c| plan.construction_root_slot(c.logical_object_id) }
      wide = program.invocations.find! { |call| call.method_ir.method.name == "wide" }
      # Reading the argument ends early's lifetime immediately before wide.
      # Its failed matrix leaves exactly enough visits for two singleton loans.
      schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: 22).not_nil!
      graph_release_index(schedule.releases, early).should eq(program.instructions.index!(wide) - 1)
      schedule.branch_releases.has_key?(wide.result_id).should be_false
      schedule.loans.keys.should eq([early, last])
      schedule.loans[early].should eq(schedule.loans[last])
    end
  end

  it "rejects a proved borrower that outlives its lender" do
    program = root_loan_factories do |io|
      io << "a = owner.pick(0)\nf = owner.wide(1)\nextra = Node.new(99)\n"
      io << "puts(f.read(1))\nputs(a.read(1))\nputs(extra.read(1))\n"
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, PROVED_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: 17).not_nil!
      schedule.branch_releases.size.should eq(1)
      schedule.loans.should be_empty
    end
  end

  it "spends only the residual replay budget on a proved loan after a failed matrix" do
    program = root_loan_factories do |io|
      io << "a = owner.pick(0)\nextra = Node.new(99)\nb = owner.wide(1)\n"
      io << "puts(extra.read(1))\nputs(b.read(1))\nputs(a.read(1))\n"
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, COMPONENT_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      old = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: 17).not_nil!
      old.branch_releases.size.should eq(1)
      old.loans.should be_empty
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, PROVED_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      pick = program.invocations.find! { |call| call.method_ir.method.name == "pick" }
      extra = plan.construction_root_slot(program.constructions.last.logical_object_id)
      # Pick costs 11 visits and wide spends one guard visit before its
      # 16-entry matrix is rejected. The remaining five visits fund the loan.
      short = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: 16).not_nil!
      exact = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: 17).not_nil!
      short.branch_releases.keys.should eq([pick.result_id])
      short.loans.should be_empty
      exact.branch_releases.should eq(short.branch_releases)
      exact.releases.should eq(short.releases)
      exact.loans.keys.should eq([extra])
      exact.loans[extra].result_id.should eq(pick.result_id)
      AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: 23).not_nil!.loans.should eq(exact.loans)
    end
  end

  it "skips a failed constructor borrower and reaches a later proved borrower" do
    program = root_loan_factories do |io|
      io << "a = owner.pick(0)\nfailed = Node.new(31)\nb = owner.wide(1)\n"
      io << "puts(failed.replace(b, 0))\nlast = Node.new(37)\n"
      io << "puts(last.read(1))\nputs(failed.read(1))\nputs(a.read(1))\n"
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, PROVED_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      pick = program.invocations.find! { |call| call.method_ir.method.name == "pick" }
      failed, last = program.constructions.skip(1).map { |c| plan.construction_root_slot(c.logical_object_id) }
      # The failed component starts at `failed` and includes wide through
      # the later store. It must not consume a search or reserve the pick.
      schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: 17).not_nil!
      schedule.branch_releases.keys.should eq([pick.result_id])
      schedule.loans.has_key?(failed).should be_false
      schedule.loans.keys.should eq([last])
      schedule.loans[last].result_id.should eq(pick.result_id)
      full = AdamasV2::NativeInstanceRootLifetime.analyze(plan).not_nil!
      full.loans[failed].result_id.should eq(pick.result_id)
    end
  end

  it "excludes a failed factory even when SROA removes its first slot" do
    program = root_loan_factories(virtual_pick_prefix: true) do |io|
      io << "a = owner.wide(0)\nfailed = owner.pick(1)\nb = owner.wide(1)\n"
      io << "puts(failed.replace(b, 0))\nlast = Node.new(37)\n"
      io << "puts(last.read(1))\nputs(failed.read(1))\nputs(a.read(1))\n"
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, PROVED_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      wide, failed = program.invocations.first(2)
      base = plan.invocation_root_slot(failed.result_id).not_nil!
      last = plan.construction_root_slot(program.constructions.last.logical_object_id)
      mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
      proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, mode, max_choice_visits: 48)
      projection = root_loan_projection(plan, proof)
      projection[base].should be_nil
      projection[base + 1].should_not be_nil
      # The late store joins pick to the failed wide. Seven visits remain,
      # enough to lend both surviving pick slots if the guard is missing.
      schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan, projection: projection, max_choice_visits: 48).not_nil!
      schedule.branch_releases.keys.should eq([wide.result_id])
      schedule.loans.keys.should eq([last])
      proof.borrowed_root?(last).should be_true
      full = AdamasV2::NativeInstanceRootLifetime.analyze(plan, projection: projection).not_nil!
      full.loans[base + 1].result_id.should eq(wide.result_id)
    end
  end
end

# A factory with one object of its own and two in the method it calls.
private NESTED_ROOT_FACTORY = <<-CRYSTAL
  def churn(value : ::Int32) : ::Int32
    made = ::Node.new(value)
    other = ::Node.new(2)
    other.step(1)
    made.read(1)
  end

  def nested(value : ::Int32) : ::Node
    made = ::Node.new(value)
    made.churn(1)
    made
  end

  CRYSTAL

private def budget_root_schedule(program, policy : String, budget : Int32)
  result = nil
  with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, policy) do |path|
    plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
    result = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: budget).not_nil!
  end
  result.not_nil!
end

describe "budgeted proved root slot loans" do
  it "reserves one two-arm probe when the next replay cannot fit" do
    program = root_loan_factories do |io|
      io << "a = owner.pick(0)\nf = owner.wide(1)\nextra = Node.new(99)\n"
      io << "puts(extra.read(1))\nputs(f.read(1))\nputs(a.read(1))\n"
    end
    pick, wide = program.invocations.first(2)
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, PROVED_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      short = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: 16).not_nil!
      exact = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: 17).not_nil!
      short.branch_releases.keys.should eq([pick.result_id])
      short.loans.should be_empty
      exact.loans.keys.should eq([plan.construction_root_slot(program.constructions.last.logical_object_id)])
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, BUDGET_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      extra = plan.construction_root_slot(program.constructions.last.logical_object_id)
      # Eleven replay visits and five search visits are the minimum.
      {15, 16, 17, 31}.each do |budget|
        schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: budget).not_nil!
        schedule.branch_releases.has_key?(pick.result_id).should be_true
        schedule.branch_releases.has_key?(wide.result_id).should be_false
        if budget < 16
          schedule.loans.should be_empty
        else
          schedule.loans.keys.should eq([extra])
          schedule.loans[extra].result_id.should eq(pick.result_id)
        end
      end
    end
    full = [PROVED_REUSE_ROOT_POLICY, BUDGET_REUSE_ROOT_POLICY].map do |policy|
      budget_root_schedule(program, policy, 40)
    end
    full[0].branch_releases.keys.to_set.should eq(Set{pick.result_id, wide.result_id})
    full[1].should eq(full[0])
    # The replay lower bound fits at 39, so the attempted replay spends
    # its credit before failing. The budget cannot be recovered for search.
    partial = [PROVED_REUSE_ROOT_POLICY, BUDGET_REUSE_ROOT_POLICY].map do |policy|
      budget_root_schedule(program, policy, 39)
    end
    partial[0].branch_releases.keys.should eq([pick.result_id])
    partial[0].loans.should be_empty
    partial[1].should eq(partial[0])
  end

  it "keeps the full-fit layout at the two-pick boundary" do
    program = root_loan_factories do |io|
      io << "a = owner.pick(0)\nb = owner.pick(1)\nextra = Node.new(99)\n"
      io << "puts(extra.read(1))\nputs(b.read(1))\nputs(a.read(1))\n"
    end
    results = [PROVED_REUSE_ROOT_POLICY, BUDGET_REUSE_ROOT_POLICY].map do |policy|
      budget_root_schedule(program, policy, 22)
    end
    results[0].branch_releases.size.should eq(2)
    results[1].should eq(results[0])
    # After the first eleven visits, nine remain, exactly the lower
    # bound for the next pick. Equality must not reserve search credit.
    partial = [PROVED_REUSE_ROOT_POLICY, BUDGET_REUSE_ROOT_POLICY].map do |policy|
      budget_root_schedule(program, policy, 20)
    end
    partial[0].branch_releases.size.should eq(1)
    partial[0].loans.should be_empty
    partial[1].should eq(partial[0])
  end

  it "keeps complete picks when the only remaining borrower is too wide" do
    program = root_loan_factories do |io|
      io << "a = owner.pick(0)\nb = owner.pick(1)\nf = owner.wide(1)\n"
      io << "puts(f.read(1))\nputs(b.read(1))\nputs(a.read(1))\n"
    end
    old = budget_root_schedule(program, PROVED_REUSE_ROOT_POLICY, 22)
    current = budget_root_schedule(program, BUDGET_REUSE_ROOT_POLICY, 22)
    old.branch_releases.size.should eq(2)
    old.loans.should be_empty
    current.should eq(old)
  end

  it "prices the nested slots of a later factory" do
    # Three slots cannot fit an arm that drops one. A width of one would
    # hold back the visits that complete the second pick.
    program = root_loan_factories(extra_method: NESTED_ROOT_FACTORY) do |io|
      3.times { |i| io << "p#{i} = owner.pick(#{i})\n" }
      io << "f = owner.nested(1)\nputs(f.read(1))\n"
      3.times { |i| io << "puts(p#{i}.read(1))\n" }
    end
    old = budget_root_schedule(program, PROVED_REUSE_ROOT_POLICY, 22)
    old.branch_releases.size.should eq(2)
    old.loans.should be_empty
    budget_root_schedule(program, BUDGET_REUSE_ROOT_POLICY, 22).should eq(old)
  end

  it "uses residual credit for loans at the shared global cap" do
    program = chained_root_loan_program(72)
    results = [PROVED_REUSE_ROOT_POLICY, BUDGET_REUSE_ROOT_POLICY].map do |policy|
      result = budget_root_schedule(program, policy, 4096)
      budget_root_schedule(program, policy, Int32::MAX).should eq(result)
      result
    end
    results[0].branch_releases.size.should eq(215)
    results[0].loans.should be_empty
    results[1].branch_releases.size.should eq(214)
    results[1].loans.size.should eq(6)
  end
end

describe "budgeted proved root slot loans after scalar replacement" do
  it "prices the surviving width of a projected factory borrower" do
    program = root_loan_factories(virtual_pick_prefix: true) do |io|
      io << "a = owner.middle(0)\nb = owner.pick(1)\nf = owner.wide(1)\n"
      io << "puts(f.read(1))\nputs(b.read(1))\nputs(a.read(1))\n"
    end
    results = [PROVED_REUSE_ROOT_POLICY, BUDGET_REUSE_ROOT_POLICY, DEADLINE_REUSE_ROOT_POLICY, FRAGMENT_REUSE_ROOT_POLICY].map do |policy|
      result = nil
      with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, policy) do |path|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
        middle, pick, wide = program.invocations.first(3)
        base = plan.invocation_root_slot(pick.result_id).not_nil!
        mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
        proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, mode)
        projection = root_loan_projection(plan, proof)
        projection[base].should be_nil
        projection[base + 1].should_not be_nil
        projection[base + 2].should_not be_nil
        # The middle and pick replays cost 17 and 13 visits. Seven
        # remaining visits fund a two-slot search on both arms.
        schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan, projection: projection, max_choice_visits: 37).not_nil!
        schedule.branch_releases.keys.to_set.should eq(Set{middle.result_id, pick.result_id})
        schedule.branch_releases.has_key?(wide.result_id).should be_false
        result = {schedule, base, pick.result_id, middle.result_id}
      end
      result.not_nil!
    end
    results[0][0].loans.should be_empty
    results[2].should eq(results[1])
    results[3].should eq(results[2])
    schedule, base, pick_id, middle_id = results[2]
    schedule.loans.keys.sort.should eq([base + 1, base + 2])
    (base + 1..base + 2).each do |slot|
      schedule.loans[slot].result_id.should eq(middle_id)
    end
    schedule.branch_releases.has_key?(pick_id).should be_true
  end
end

describe "deadline-aware root search reservations" do
  it "keeps the second pick when the only later singleton outlives every donor" do
    program = root_loan_factories do |io|
      io << "a = owner.pick(0)\nb = owner.pick(1)\nf = owner.wide(1)\nz = Node.new(99)\n"
      io << "puts(f.read(1))\nputs(b.read(1))\nputs(a.read(1))\nputs(z.read(1))\n"
    end
    old = budget_root_schedule(program, BUDGET_REUSE_ROOT_POLICY, 22)
    current = budget_root_schedule(program, DEADLINE_REUSE_ROOT_POLICY, 22)
    a, b, wide = program.invocations.first(3)
    old.branch_releases.keys.should eq([a.result_id])
    current.branch_releases.keys.to_set.should eq(Set{a.result_id, b.result_id})
    current.branch_releases.has_key?(wide.result_id).should be_false
    current.loans.should be_empty
  end

  it "reserves for a later singleton within the donor deadline" do
    program = root_loan_factories do |io|
      io << "a = owner.pick(0)\nf = owner.wide(1)\nz = Node.new(99)\n"
      io << "puts(z.read(1))\nputs(f.read(1))\nputs(a.read(1))\n"
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, DEADLINE_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      pick, wide = program.invocations.first(2)
      z = plan.construction_root_slot(program.constructions.last.logical_object_id)
      schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: 16).not_nil!
      schedule.branch_releases.keys.should eq([pick.result_id])
      schedule.branch_releases.has_key?(wide.result_id).should be_false
      schedule.loans[z].result_id.should eq(pick.result_id)
    end
  end

  it "finds a compatible later borrower past an earlier long-lived singleton" do
    program = root_loan_factories do |io|
      io << "a = owner.pick(0)\nf = owner.wide(1)\nlong = Node.new(99)\nshort = Node.new(101)\n"
      io << "puts(short.read(1))\nputs(f.read(1))\nputs(a.read(1))\nputs(long.read(1))\n"
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, DEADLINE_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      pick = program.invocations.first
      long, short = program.constructions.last(2).map { |construction| plan.construction_root_slot(construction.logical_object_id) }
      schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: 16).not_nil!
      schedule.branch_releases.keys.should eq([pick.result_id])
      schedule.loans.has_key?(long).should be_false
      schedule.loans[short].result_id.should eq(pick.result_id)
    end
  end

  it "counts the final direct use of an aliased multi-slot factory result" do
    program = root_loan_factories do |io|
      io << "a = owner.middle(0)\nb = owner.middle(1)\nf = owner.wide(1)\nz = owner.pick(1)\nsaved = z\n"
      io << "puts(f.read(1))\nputs(b.read(1))\nputs(a.read(1))\nputs(saved.read(1))\n"
    end
    old = budget_root_schedule(program, BUDGET_REUSE_ROOT_POLICY, 34)
    current = budget_root_schedule(program, DEADLINE_REUSE_ROOT_POLICY, 34)
    a, b, wide, pick = program.invocations.first(4)
    pick.method_ir.allocation_count.should eq(2)
    old.branch_releases.keys.should eq([a.result_id])
    current.branch_releases.keys.to_set.should eq(Set{a.result_id, b.result_id})
    current.branch_releases.has_key?(wide.result_id).should be_false
    current.branch_releases.has_key?(pick.result_id).should be_false
    current.loans.should be_empty
  end

  it "reserves for every slot of a compatible aliased factory" do
    program = root_loan_factories do |io|
      io << "a = owner.middle(0)\nz = owner.pick(1)\nf = owner.wide(1)\nsaved = z\n"
      io << "puts(saved.read(1))\nputs(f.read(1))\nputs(a.read(1))\n"
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, DEADLINE_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      middle, pick, wide = program.invocations.first(3)
      first = plan.invocation_root_slot(pick.result_id).not_nil!
      schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: 35).not_nil!
      schedule.branch_releases.keys.to_set.should eq(Set{middle.result_id, pick.result_id})
      schedule.branch_releases.has_key?(wide.result_id).should be_false
      (first..first + 1).each do |slot|
        schedule.loans[slot].result_id.should eq(middle.result_id)
      end
    end
  end

  it "retains a late use through either forwarded reference formal" do
    {"z.keep(owner)", "owner.forward(z)"}.each do |forward|
      program = root_loan_factories(forwarders: true) do |io|
        io << "a = owner.pick(0)\nb = owner.pick(1)\nf = owner.wide(1)\nz = Node.new(99)\n"
        io << "saved = #{forward}\nputs(f.read(1))\nputs(b.read(1))\nputs(a.read(1))\nputs(saved.read(1))\n"
      end
      old = budget_root_schedule(program, BUDGET_REUSE_ROOT_POLICY, 22)
      current = budget_root_schedule(program, DEADLINE_REUSE_ROOT_POLICY, 22)
      a, b = program.invocations.first(2)
      old.branch_releases.keys.should eq([a.result_id])
      current.branch_releases.keys.to_set.should eq(Set{a.result_id, b.result_id})
      current.loans.should be_empty
    end
  end

  it "lets exact replay distinguish a saved self link from a link to another object" do
    # The receiver's last direct use is the getter in both programs.
    # Only a self link extends its actual lifetime through the final read.
    {"owner", "h"}.each do |target|
      program = root_loan_factories do |io|
        io << "a = owner.pick(0)\nf = owner.wide(1)\nh = Node.new(99)\n"
        io << "puts(h.replace(#{target}, 0))\nsaved = h.link(0)\n"
        io << "puts(f.read(1))\nputs(a.read(1))\nputs(saved.read(1))\n"
      end
      with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, DEADLINE_REUSE_ROOT_POLICY) do |path|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
        pick = program.invocations.first
        h = plan.construction_root_slot(program.constructions.last.logical_object_id)
        schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: 16).not_nil!
        schedule.branch_releases.keys.should eq([pick.result_id])
        if target == "h"
          schedule.loans.should be_empty
        else
          schedule.loans[h].result_id.should eq(pick.result_id)
        end
      end
    end
  end

  it "spends the default budget on replay when the sole singleton outlives all 460 picks" do
    program = root_loan_factories do |io|
      460.times { |i| io << "p#{i} = owner.pick(#{i})\n" }
      io << "z = Node.new(99)\n"
      460.times { |i| io << "puts(p#{i}.read(1))\n" }
      io << "puts(z.read(1))\n"
    end
    # The pending floor starts at 460 * 9. Each pick costs 11 visits
    # and each impossible first-hit reservation would cost another 5.
    old = budget_root_schedule(program, BUDGET_REUSE_ROOT_POLICY, 4096)
    current = budget_root_schedule(program, DEADLINE_REUSE_ROOT_POLICY, 4096)
    old.branch_releases.size.should eq(4096 // 16)
    current.branch_releases.keys.should eq(program.invocations.first(4096 // 11).map(&.result_id))
    old.loans.should be_empty
    current.loans.should be_empty
  end

  it "preserves the full-fit schedule and respects the shared visit cap" do
    program = chained_root_loan_program(72)
    full = budget_root_schedule(program, PROVED_REUSE_ROOT_POLICY, Int32::MAX)
    current = budget_root_schedule(program, DEADLINE_REUSE_ROOT_POLICY, Int32::MAX)
    capped = budget_root_schedule(program, DEADLINE_REUSE_ROOT_POLICY, 4096)
    current.should eq(capped)
    current.branch_releases.size.should be <= full.branch_releases.size
    current.loans.size.should be > 0

    old = budget_root_schedule(program, BUDGET_REUSE_ROOT_POLICY, 4096)
    current.should eq(old)

    small = chained_root_loan_program(1)
    full_fit = budget_root_schedule(small, PROVED_REUSE_ROOT_POLICY, 4096)
    [BUDGET_REUSE_ROOT_POLICY, DEADLINE_REUSE_ROOT_POLICY, FRAGMENT_REUSE_ROOT_POLICY].each do |policy|
      budget_root_schedule(small, policy, 4096).should eq(full_fit)
    end
  end
end

describe AdamasV2::NativeInstanceRootLoanRequests do
  it "requires every slot of a nested call, but only until the factory returns" do
    program = root_loan_factories(extra_method: NESTED_ROOT_FACTORY) do |io|
      io << "a = owner.wide(1)\nb = owner.nested(1)\nputs(b.read(1))\nputs(a.read(1))\n"
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, OFFSET_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      full = AdamasV2::NativeInstanceGraphLifetime.analyze(plan).not_nil!
      wide, nested = program.invocations.first(2)
      nested.method_ir.allocation_count.should eq(1)
      nested.method_ir.root_slot_count.should eq(3)
      first = plan.invocation_root_slot(wide.result_id).not_nil!
      result = plan.invocation_root_slot(nested.result_id).not_nil!
      creation = program.instructions.index(nested).not_nil!
      deadline = graph_release_index(full.releases, result)
      deadline.should be > creation
      arms = full.branch_releases[wide.result_id]
      arms.each_value { |drops| drops.size.should eq(4) }
      requests = AdamasV2::NativeInstanceRootLoanRequests.new(plan, nil)

      # Synthetic lifetimes start the only window at offset 1 on each arm.
      last = Array.new(plan.root_slot_count, -1)
      arms.each_value do |drops|
        drops.sort.each_with_index { |slot, offset| last[slot] = {-1, deadline, creation, creation}[offset] }
      end
      requests.minimum_width_after(first, arms, last).should eq(3)
      tail = arms.values.first.sort[3]
      last[tail] = creation - 1
      requests.minimum_width_after(first, arms, last).should be_nil
    end
  end

  it "aligns a fixed return with its allocation ordinal after a scalar call" do
    method = <<-CRYSTAL
      def fixed(value : ::Int32) : ::Node
        child = ::Node.new(value)
        child.step(1)
        parent = ::Node.new(10)
        parent.replace(child, 0)
        parent
      end

      CRYSTAL
    program = root_loan_factories(extra_method: method) do |io|
      io << "a = owner.middle(1)\nb = owner.fixed(1)\nputs(b.read(1))\nputs(a.read(1))\n"
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, OFFSET_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      middle, fixed = program.invocations.first(2)
      first = plan.invocation_root_slot(middle.result_id).not_nil!
      fixed.method_ir.returned_allocation_index.should eq(1)
      full = AdamasV2::NativeInstanceGraphLifetime.analyze(plan).not_nil!
      arms = full.branch_releases[middle.result_id]
      requests = AdamasV2::NativeInstanceRootLoanRequests.new(plan, nil)
      last = Array.new(plan.root_slot_count, program.instructions.index!(fixed))
      arms.each_value { |drops| last[drops[1]] = program.instructions.size }
      requests.minimum_width_after(first, arms, last).should eq(2)
      left, right = arms.values.first
      last[left], last[right] = last[right], last[left]
      requests.minimum_width_after(first, arms, last).should be_nil
    end
  end

  it "keeps the coarse price only if the shared offset comparison limit runs out" do
    {2, 3}.each do |count|
      program = root_loan_factories do |io|
        io << "a = owner.middle(1)\n"
        count.times { |i| io << "p#{i} = owner.pick(1)\n" }
        count.times { |i| io << "puts(p#{i}.read(1))\n" }
        io << "puts(a.read(1))\n"
      end
      with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, OFFSET_REUSE_ROOT_POLICY) do |path|
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
        middle = program.invocations.first
        first = plan.invocation_root_slot(middle.result_id).not_nil!
        full = AdamasV2::NativeInstanceGraphLifetime.analyze(plan).not_nil!
        arms = full.branch_releases[middle.result_id]
        requests = AdamasV2::NativeInstanceRootLoanRequests.new(plan, nil)
        # Each request fails on the second offset. Four drops pay for
        # exactly two failures. The third request must remain unexamined.
        last = Array.new(plan.root_slot_count, 0)
        arms.each_value { |drops| last[drops.first] = program.instructions.size }
        requests.minimum_width_after(first, arms, last).should eq(count == 2 ? nil : 2)
      end
    end
  end

  it "requires both returned origins through use while allowing siblings to end at creation" do
    program = root_loan_factories do |io|
      io << "a = owner.wide(1)\nb = owner.middle(1)\nputs(b.read(1))\nputs(a.read(1))\n"
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, OFFSET_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      full = AdamasV2::NativeInstanceGraphLifetime.analyze(plan).not_nil!
      wide, middle = program.invocations.first(2)
      first = plan.invocation_root_slot(wide.result_id).not_nil!
      result = plan.invocation_root_slot(middle.result_id).not_nil!
      creation = program.instructions.index(middle).not_nil!
      deadline = graph_release_index(full.releases, result)
      deadline.should be > creation
      arms = full.branch_releases[wide.result_id]
      arms.each_value { |drops| drops.size.should eq(4) }
      requests = AdamasV2::NativeInstanceRootLoanRequests.new(plan, nil)

      # Synthetic donor lifetimes for the real middle factory. Its two
      # possible returned origins have offsets 0 and 2 in the allocation.
      last = Array.new(plan.root_slot_count, -1)
      arms.each_value do |drops|
        drops.sort.each_with_index { |slot, offset| last[slot] = offset.even? ? deadline : creation }
      end
      requests.minimum_width_after(first, arms, last).should eq(4)
      last[arms.values.first.sort[2]] = creation
      requests.minimum_width_after(first, arms, last).should be_nil
      last[arms.values.first.sort[2]] = deadline
      last[arms.values.first.sort[1]] = creation - 1
      requests.minimum_width_after(first, arms, last).should be_nil
    end
  end

  it "finds a shifted window and rejects separated long-lived slots" do
    program = root_loan_factories do |io|
      io << "a = owner.wide(1)\nb = owner.pick(1)\nputs(b.read(1))\nputs(a.read(1))\n"
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, OFFSET_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      full = AdamasV2::NativeInstanceGraphLifetime.analyze(plan).not_nil!
      wide, pick = program.invocations.first(2)
      first = plan.invocation_root_slot(wide.result_id).not_nil!
      result = plan.invocation_root_slot(pick.result_id).not_nil!
      creation = program.instructions.index(pick).not_nil!
      deadline = graph_release_index(full.releases, result)
      deadline.should be > creation
      arms = full.branch_releases[wide.result_id]
      requests = AdamasV2::NativeInstanceRootLoanRequests.new(plan, nil)
      # Synthetic lifetimes force the pair to start at offset 1 on each arm.
      last = Array.new(plan.root_slot_count, -1)
      arms.each_value do |drops|
        drops.size.should eq(4)
        drops.sort.each_with_index { |slot, offset| last[slot] = (1..2).includes?(offset) ? deadline : creation }
      end
      requests.minimum_width_after(first, arms, last).should eq(2)
      arms.each_value do |drops|
        slots = drops.sort
        last[slots[0]] = deadline
        last[slots[1]] = last[slots[2]] = creation
      end
      requests.minimum_width_after(first, arms, last).should be_nil
    end
  end

  it "keeps an earlier same-width request with a different returned offset" do
    program = root_loan_factories(tail_factory: true) do |io|
      io << "a = owner.wide(1)\nb = owner.middle(1)\nc = owner.tail(1)\n"
      io << "puts(c.read(1))\nputs(b.read(1))\nputs(a.read(1))\n"
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, OFFSET_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      full = AdamasV2::NativeInstanceGraphLifetime.analyze(plan).not_nil!
      wide, middle, tail = program.invocations.first(3)
      first = plan.invocation_root_slot(wide.result_id).not_nil!
      result = plan.invocation_root_slot(middle.result_id).not_nil!
      creation = program.instructions.index(tail).not_nil!
      deadline = graph_release_index(full.releases, result)
      deadline.should be > creation
      arms = full.branch_releases[wide.result_id]
      requests = AdamasV2::NativeInstanceRootLoanRequests.new(plan, nil)
      # Synthetic donors support middle's origins at offsets 0 and 2.
      # Tail's later request has origins at offsets 1 and 3 and ends earlier.
      last = Array.new(plan.root_slot_count, -1)
      arms.each_value do |drops|
        drops.each_with_index { |slot, offset| last[slot] = offset.even? ? deadline : creation }
      end
      requests.minimum_width_after(first, arms, last).should eq(4)
      # Now each arm fits a different request. Neither fits both.
      arms.values.first.each_with_index { |slot, offset| last[slot] = offset.odd? ? deadline : creation }
      requests.minimum_width_after(first, arms, last).should be_nil
    end
  end

  it "uses physical adjacency across a projected gap and skips a virtual borrower prefix" do
    program = root_loan_factories(virtual_middle_gap: true, virtual_pick_prefix: true) do |io|
      io << "a = owner.middle(1)\nb = owner.pick(1)\nputs(b.read(1))\nputs(a.read(1))\n"
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, OFFSET_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      middle, pick = program.invocations.first(2)
      first = plan.invocation_root_slot(middle.result_id).not_nil!
      result = plan.invocation_root_slot(pick.result_id).not_nil!
      proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
      projection = root_loan_projection(plan, proof)
      projection[first + 1].should be_nil
      projection[first + 2].should eq(projection[first].not_nil! + 1)
      projection[result].should be_nil
      projection[result + 1].should_not be_nil
      full = AdamasV2::NativeInstanceGraphLifetime.analyze(plan).not_nil!
      arms = full.branch_releases[middle.result_id]
      creation = program.instructions.index(pick).not_nil!
      deadline = graph_release_index(full.releases, result + 1)
      deadline.should be > creation
      requests = AdamasV2::NativeInstanceRootLoanRequests.new(plan, projection)
      # The gap, virtual prefix and factory are real. Donor deadlines are synthetic.
      last = Array.new(plan.root_slot_count, -1)
      arms.each_value { |drops| drops.each { |slot| last[slot] = deadline } }
      requests.minimum_width_after(first, arms, last).should eq(2)
      last[arms.values.first.last] = creation
      requests.minimum_width_after(first, arms, last).should be_nil
    end
  end

  it "prices a single later request against the best deadline on every arm" do
    program = root_loan_factories do |io|
      io << "a = owner.wide(1)\nb = owner.pick(0)\nx = Node.new(11)\ny = Node.new(13)\n"
      io << "puts(b.read(1))\nputs(x.read(1))\nputs(y.read(1))\nputs(a.read(1))\n"
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, DEADLINE_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      requests = AdamasV2::NativeInstanceRootLoanRequests.new(plan, nil)
      full = AdamasV2::NativeInstanceGraphLifetime.analyze(plan).not_nil!
      wide, pick = program.invocations.first(2)
      first = plan.invocation_root_slot(wide.result_id).not_nil!
      pair = plan.invocation_root_slot(pick.result_id).not_nil!
      x = plan.construction_root_slot(program.constructions[-2].logical_object_id)
      pair_end = graph_release_index(full.releases, pair)
      x_end = graph_release_index(full.releases, x)
      pair_end.should be < x_end

      # Vary the lender independently of the real request stream. One
      # arm has a single long-lived donor, the other sets the limit.
      arms = full.branch_releases[wide.result_id]
      left, right = arms.values
      last = Array.new(plan.root_slot_count, 0)
      last[left.last] = x_end
      last[right.last] = pair_end - 1
      requests.minimum_width_after(first, arms, last).should be_nil
      last[right.last] = pair_end
      requests.minimum_width_after(first, arms, last).should eq(2)
      requests.minimum_width_after(pair, arms, last).should be_nil
      last[right.last] = x_end
      requests.minimum_width_after(first, arms, last).should eq(1)
      requests.minimum_width_after(x, arms, last).should be_nil
    end
  end

  it "keeps a run's deadline separate from an isolated donor on the same arm" do
    program = root_loan_factories do |io|
      io << "a = owner.wide(1)\nm = owner.middle(0)\nb = owner.pick(0)\n"
      io << "puts(m.read(1))\nputs(b.read(1))\nputs(a.read(1))\n"
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, FRAGMENT_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      requests = AdamasV2::NativeInstanceRootLoanRequests.new(plan, nil)
      full = AdamasV2::NativeInstanceGraphLifetime.analyze(plan).not_nil!
      wide, middle, pick = program.invocations.first(3)
      first = plan.invocation_root_slot(wide.result_id).not_nil!
      middle_end = graph_release_index(full.releases, plan.invocation_root_slot(middle.result_id).not_nil!)
      pair_end = graph_release_index(full.releases, plan.invocation_root_slot(pick.result_id).not_nil!)
      arms = full.branch_releases[wide.result_id].transform_values(&.dup)
      left, right = arms.values
      # Only the wider request ends early enough for these intact runs.
      last = Array.new(plan.root_slot_count, 0)
      last[left.last] = last[right.last] = middle_end
      requests.minimum_width_after(first, arms, last).should eq(4)
      # Model a retained third slot. Only the last slot of each arm
      # lasts long enough, but on the left it stands alone.
      left.delete_at(2)
      last[left.last] = last[right.last] = pair_end
      requests.minimum_width_after(first, arms, last).should be_nil
      last[left[1]] = pair_end
      requests.minimum_width_after(first, arms, last).should eq(2)
    end
  end
end

describe "fragmentation-aware root search reservations" do
  it "reserves a pair across a gap removed by scalar replacement" do
    program = root_loan_factories(virtual_middle_gap: true) do |io|
      io << "a = owner.middle(0)\nb = owner.pick(1)\nf = owner.wide(1)\n"
      io << "puts(f.read(1))\nputs(b.read(1))\nputs(a.read(1))\n"
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, FRAGMENT_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      middle, pick = program.invocations.first(2)
      first = plan.invocation_root_slot(middle.result_id).not_nil!
      pair = plan.invocation_root_slot(pick.result_id).not_nil!
      proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
      projection = root_loan_projection(plan, proof)
      projection[first + 1].should be_nil
      AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: 37).not_nil!.loans.should be_empty
      # After replay (19 + 11), all seven remaining visits are needed
      # for the two projected offsets on both arms.
      schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan, projection: projection, max_choice_visits: 37).not_nil!
      schedule.loans.keys.sort.should eq([pair, pair + 1])
      schedule.loans[pair].donors.values.should contain(first)
      schedule.loans[pair + 1].donors.values.should contain(first + 2)
    end
  end

  it "retains replay credit when alternating donor slots cannot fit a pair" do
    program = root_loan_factories(striped_middle: true) do |io|
      io << "a = owner.middle(1)\np = owner.pick(1)\nf = owner.wide(1)\n"
      io << "puts(f.read(1))\nputs(p.read(1))\nputs(a.read(1))\n"
    end
    middle, pick, wide = program.invocations.first(3)
    old = budget_root_schedule(program, DEADLINE_REUSE_ROOT_POLICY, 30)
    current = budget_root_schedule(program, FRAGMENT_REUSE_ROOT_POLICY, 30)
    old.branch_releases.keys.should eq([middle.result_id])
    current.branch_releases.keys.should eq([middle.result_id, pick.result_id])
    current.branch_releases.has_key?(wide.result_id).should be_false
    current.loans.should be_empty
  end

  it "spends the shared cap on striped replay instead of impossible pair searches" do
    count = 316
    program = root_loan_factories(striped_middle: true) do |io|
      count.times { |i| io << "m#{i} = owner.middle(1)\n" }
      io << "p = owner.pick(1)\nputs(p.read(1))\n"
      count.times { |i| io << "puts(m#{i}.read(1))\n" }
    end
    middles = program.invocations.select { |call| call.method_ir.method.name == "middle" }
    old = budget_root_schedule(program, DEADLINE_REUSE_ROOT_POLICY, 4096)
    current = budget_root_schedule(program, FRAGMENT_REUSE_ROOT_POLICY, 4096)
    # Each middle costs 17 visits. A futile pair reservation would
    # hold another seven visits per completed middle under pressure.
    old.branch_releases.keys.should eq(middles.first(4096 // 24).map(&.result_id))
    current.branch_releases.keys.should eq(middles.first(4096 // 17).map(&.result_id))
    budget_root_schedule(program, FRAGMENT_REUSE_ROOT_POLICY, Int32::MAX).should eq(current)
    old.loans.should be_empty
    current.loans.should be_empty
  end

  it "lends each arm's contiguous pair through the borrower deadline" do
    program = root_loan_factories do |io|
      io << "a = owner.middle(1)\np = owner.pick(1)\nf = owner.wide(1)\n"
      io << "puts(f.read(1))\nputs(p.read(1))\nputs(a.read(1))\n"
    end
    with_last_use_root_policy(PARTIAL_GRAPH_PROFILE, FRAGMENT_REUSE_ROOT_POLICY) do |path|
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      middle, pick, wide = program.invocations.first(3)
      base = plan.invocation_root_slot(pick.result_id).not_nil!
      schedule = AdamasV2::NativeInstanceRootLifetime.analyze(plan, max_choice_visits: 35).not_nil!
      schedule.branch_releases.has_key?(wide.result_id).should be_false
      arms = schedule.branch_releases[middle.result_id]
      2.times do |offset|
        loan = schedule.loans[base + offset]
        loan.result_id.should eq(middle.result_id)
        loan.donors.should eq(arms.transform_values { |drops| drops[offset] })
      end
    end
  end
end

describe "per-offset root search reservations" do
  it "replays more components when only the saved child survives until a two-origin borrower" do
    count = 316
    program = root_loan_factories do |io|
      count.times { |i| io << "m#{i} = owner.middle(1)\ns#{i} = m#{i}.link(0)\n" }
      io << "p = owner.pick(1)\nputs(p.read(1))\n"
      count.times { |i| io << "puts(s#{i}.read(1))\n" }
    end
    middles = program.invocations.select { |call| call.method_ir.method.name == "middle" }
    old = budget_root_schedule(program, FRAGMENT_REUSE_ROOT_POLICY, 4096)
    current = budget_root_schedule(program, OFFSET_REUSE_ROOT_POLICY, 4096)
    # The getter and saved read add six visits to the usual 17. Holding
    # another seven for a pair is futile because only the child lives on.
    old.branch_releases.keys.should eq(middles.first(4096 // 30).map(&.result_id))
    current.branch_releases.keys.should eq(middles.first(4096 // 23).map(&.result_id))
    budget_root_schedule(program, OFFSET_REUSE_ROOT_POLICY, Int32::MAX).should eq(current)
    old.loans.should be_empty
    current.loans.should be_empty
  end

  it "keeps a necessary reservation when both offsets live long enough" do
    program = root_loan_factories do |io|
      io << "a = owner.middle(1)\np = owner.pick(1)\nf = owner.wide(1)\n"
      io << "puts(f.read(1))\nputs(p.read(1))\nputs(a.read(1))\n"
    end
    current = budget_root_schedule(program, OFFSET_REUSE_ROOT_POLICY, 35)
    current.loans.size.should eq(2)
    current.should eq(budget_root_schedule(program, FRAGMENT_REUSE_ROOT_POLICY, 35))
    budget_root_schedule(program, OFFSET_REUSE_ROOT_POLICY, 34).loans.should be_empty
  end
end

describe "arguments computed for constructors" do
  it "seals the operator, operands and source of each field value" do
    project = File.realpath(File.expand_path("fixtures/instance-stack-constructor-arguments", __DIR__))
    _, program = build_instance_program(project, "constructor-arguments")
    computed = AdamasV2::ProjectNativeInstanceIRComputedArgument
    issue = ->(ir : AdamasV2::ProjectNativeInstanceMethodIR, index : Int32, value_id : Int32?, scalar : Int32 | AdamasV2::ProjectNativeInstanceIRComputedArgument | Nil) do
      ops = ir.operations.dup
      op = ops[index]
      ops[index] = AdamasV2::ProjectNativeInstanceIROperation.forge_for_spec(
        op.kind, op.result_id, op.receiver_id, value_id, nil, op.field, nil, op.source, op.initializer, literal: scalar)
      AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, ops)
    end
    writes = program.method_irs.flat_map do |ir|
      ir.operations.each_with_index.select { |op, _| op.kind.initialize_field? }.map { |op, index| {ir, index, op} }.to_a
    end
    sums = writes.compact_map { |ir, index, op| op.initializer_scalar.as?(AdamasV2::ProjectNativeInstanceIRComputedArgument).try { |scalar| {ir, index, scalar} } }
    names = ->(operand : Int32 | AdamasV2::ProjectNativeInstanceIRFormal) do
      operand.is_a?(Int32) ? operand : operand.parameter.not_nil!.name
    end
    settled = sums.select { |ir, _, _| ir.method.name == "settled" }.map { |_, _, scalar| {names.call(scalar.left), scalar.kind.to_s, names.call(scalar.right)} }
    settled.should eq([{"value", "CheckedAddInt32", 5}, {2, "WrappingSubtractInt32", "value"}])
    bindings = sums.map { |_, _, scalar| scalar.core_binding }.uniq!(&.operation)
    bindings.size.should eq(3)
    literals = writes.compact_map { |ir, index, op| op.initializer_scalar.as?(Int32).try { |scalar| {ir, index, scalar} } }
    literals.map { |ir, _, scalar| {ir.method.name, scalar} }.should eq([{"fixed", -41}, {"unused", 1}, {"chosen", 8}, {"constant", 7}])

    sums.each do |ir, index, sealed|
      sealed.class.should eq(computed)
      issue.call(ir, index, nil, sealed)
      other = sums.find! { |_, _, scalar| scalar.source != sealed.source }[2]
      foreign = sums.find! { |owner, _, _| !owner.same?(ir) }[0].formals.last
      wrong = [nil, 7777, other, sealed.copy_with(source: other.source)] of Int32 | AdamasV2::ProjectNativeInstanceIRComputedArgument | Nil
      (ir.formals + [foreign, 7777]).each do |operand|
        wrong << sealed.copy_with(left: operand) unless operand == sealed.left
        wrong << sealed.copy_with(right: operand) unless operand == sealed.right
      end
      wrong << sealed.copy_with(left: sealed.right, right: sealed.left) unless sealed.left == sealed.right
      bindings.each { |binding| wrong << sealed.copy_with(core_binding: binding) unless binding.operation == sealed.core_binding.operation }
      wrong.each { |scalar| expect_raises(ArgumentError) { issue.call(ir, index, nil, scalar) } }
      # A field cannot take a parameter and a computed value at once.
      ir.formals.each_index { |id| expect_raises(ArgumentError) { issue.call(ir, index, id, sealed) } }
    end
    literals.each do |ir, index, sealed|
      issue.call(ir, index, nil, sealed)
      ([nil, sealed + 1] + sums.map(&.[2])).each { |scalar| expect_raises(ArgumentError) { issue.call(ir, index, nil, scalar) } }
      expect_raises(ArgumentError) { issue.call(ir, index, 1, sealed) }
    end
    # Plain parameters and references stay values with an ID.
    writes.each do |ir, index, op|
      next if op.initializer_scalar
      issue.call(ir, index, op.left_id, nil)
      ([7777] + sums.map(&.[2])).each { |scalar| expect_raises(ArgumentError) { issue.call(ir, index, op.left_id, scalar) } }
    end
  end

  it "seals every argument of a call with several arguments" do
    program = build_foreign_graph_variant(<<-CRYSTAL)
      class Pair
        def initialize(@a : ::Int32)
        end

        def raised(times : ::Int32, step : ::Int32) : ::Int32
          left = times
          while left > 0
            @a = @a + step
            left = left &- 1
          end
          @a
        end

        def lowered(times : ::Int32, step : ::Int32) : ::Int32
          left = times
          while left > 0
            @a = @a &- step
            left = left &- 1
          end
          @a
        end

        def fresh(times : ::Int32, step : ::Int32) : ::Int32
          own = ::Pair.new(5)
          own.lowered(1, 2)
          own.raised(times, step &+ 1)
        end
      end

      pair = Pair.new(1)
      puts(pair.fresh(3, 2))
      CRYSTAL
    ir = program.method_irs.find! { |entry| entry.method.name == "fresh" }
    lowered, raised = ir.operations.select(&.kind.call_int32?)
    issue = ->(call : AdamasV2::ProjectNativeInstanceIRCall) do
      ops = ir.operations.map do |op|
        next op unless op.same?(raised)
        AdamasV2::ProjectNativeInstanceIROperation.forge_for_spec(op.kind, op.result_id, op.receiver_id, nil, nil, nil, nil, op.source, call: call)
      end
      AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, ops)
    end
    sealed = raised.scalar_call.not_nil!
    times, sum = sealed.several.not_nil!.to_a
    {times, sum.class}.should eq({ir.formals[1], AdamasV2::ProjectNativeInstanceIRComputedArgument})
    [sealed, sealed.copy_with(several: nil)].each do |call|
      call.argument_at(0).should eq(times)
      expect_raises(IndexError) { call.argument_at(call.argument_count) }
    end
    issue.call(sealed)

    several = ->(arguments : Array(AdamasV2::ProjectNativeInstanceIRScalarArgument)) do
      sealed.copy_with(argument: arguments.first, several: AdamasV2::ProjectNativeInstanceIRScalarArguments.new(arguments))
    end
    step = ir.formals[2]
    # A wrong order, value, source or number of arguments.
    [[sum, times], [step, sum], [3, sum], [times, step], [times, 3], [times], [times, sum, sum]].each do |arguments|
      call = several.call(arguments.map(&.as(AdamasV2::ProjectNativeInstanceIRScalarArgument)))
      expect_raises(ArgumentError) { issue.call(call) }
    end
    [
      sealed.copy_with(several: nil),
      sealed.copy_with(argument: step),
      sealed.copy_with(reference_id: 0),
      sealed.copy_with(target: lowered.scalar_call.not_nil!.target),
      lowered.scalar_call.not_nil!,
    ].each { |call| expect_raises(ArgumentError) { issue.call(call) } }
  end

  it "seals a call without arguments" do
    program = build_foreign_graph_variant(<<-CRYSTAL)
      class Pair
        def initialize(@a : ::Int32)
        end

        def total : ::Int32
          @a
        end

        def total(x : ::Int32) : ::Int32
          @a + x
        end

        def other : ::Int32
          @a
        end

        def fresh(x : ::Int32) : ::Int32
          own = ::Pair.new(x)
          own.other
          own.total(1)
          own.total
        end
      end

      pair = Pair.new(1)
      puts(pair.fresh(3))
      CRYSTAL
    ir = program.method_irs.find! { |entry| entry.method.name == "fresh" }
    other, one, total = ir.operations.select(&.kind.call_int32?)
    issue = ->(replaced : AdamasV2::ProjectNativeInstanceIROperation, call : AdamasV2::ProjectNativeInstanceIRCall) do
      ops = ir.operations.map do |op|
        next op unless op.same?(replaced)
        AdamasV2::ProjectNativeInstanceIROperation.forge_for_spec(op.kind, op.result_id, op.receiver_id, nil, nil, nil, nil, op.source, call: call)
      end
      AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, ops)
    end
    sealed = total.scalar_call.not_nil!
    {sealed.argument, sealed.argument_count}.should eq({nil, 0})
    expect_raises(IndexError) { sealed.argument_at(0) }
    issue.call(total, sealed)

    with_one = one.scalar_call.not_nil!
    values = [1] of AdamasV2::ProjectNativeInstanceIRScalarArgument
    [
      sealed.copy_with(argument: 1),
      sealed.copy_with(several: nil),
      sealed.copy_with(argument: 1, several: nil),
      sealed.copy_with(argument: 1, several: AdamasV2::ProjectNativeInstanceIRScalarArguments.new(values)),
      sealed.copy_with(reference_id: 0),
      sealed.copy_with(target: other.scalar_call.not_nil!.target),
      sealed.copy_with(target: with_one.target),
      with_one,
    ].each { |call| expect_raises(ArgumentError) { issue.call(total, call) } }
    issue.call(one, with_one)
    [
      with_one.copy_with(argument: nil),
      with_one.copy_with(several: sealed.several),
      with_one.copy_with(argument: nil, several: sealed.several),
      with_one.copy_with(target: sealed.target),
      sealed,
    ].each { |call| expect_raises(ArgumentError) { issue.call(one, call) } }
  end

  it "seals a call on self" do
    program = build_foreign_graph_variant(<<-CRYSTAL)
      class Pair
        def initialize(@a : ::Int32)
        end

        def add(x : ::Int32, y : ::Int32) : ::Int32
          @a + x &* y
        end

        def sub(x : ::Int32, y : ::Int32) : ::Int32
          @a - x &* y
        end

        def fresh(x : ::Int32, y : ::Int32) : ::Int32
          own = ::Pair.new(x)
          own.add(x, y)
        end

        def twice(x : ::Int32, y : ::Int32) : ::Int32
          add(x, y) + sub(y, x)
        end
      end

      pair = Pair.new(1)
      puts(pair.twice(3, 4))
      puts(pair.fresh(3, 4))
      CRYSTAL
    ir = program.method_irs.find! { |entry| entry.method.name == "twice" }
    program.method_irs.map(&.method.name).sort!.should eq(["add", "fresh", "sub", "twice"])
    first, second = ir.operations.select(&.kind.call_self?)
    issue = ->(call : AdamasV2::ProjectNativeInstanceIRInnerCall?, kind : SpecInstanceOpKind, receiver : Int32?) do
      ops = ir.operations.map do |op|
        next op unless op.same?(first)
        AdamasV2::ProjectNativeInstanceIROperation.forge_for_spec(kind, op.result_id, receiver, nil, nil, nil, nil, op.source, inner_call: call)
      end
      AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, ops)
    end
    sealed = first.inner_call.not_nil!
    sealed.to_a.should eq([1, 2])
    target = sealed.callee
    issue.call(sealed, SpecInstanceOpKind::CallSelf, 0)
    # A recursive call is sealed before its method has a body.
    incomplete = AdamasV2::ProjectNativeInstanceIRInnerCall.new(AdamasV2::ProjectNativeInstanceIRCallee.new(target.method), [1, 2])
    issue.call(incomplete, SpecInstanceOpKind::CallSelf, 0)
    expect_raises(ArgumentError, "no complete body") { incomplete.target }
    fresh = program.method_irs.find! { |entry| entry.method.name == "fresh" }
    inner_call = AdamasV2::ProjectNativeInstanceIRInnerCall
    [
      nil,
      inner_call.new(target, [2, 1]),
      inner_call.new(target, [1]),
      inner_call.new(target, [1, 2, 2]),
      inner_call.new(target, [0, 2]),
      inner_call.new(second.inner_call.not_nil!.callee, [1, 2]),
      inner_call.new(AdamasV2::ProjectNativeInstanceIRCallee.new(fresh), [1, 2]),
      inner_call.new(AdamasV2::ProjectNativeInstanceIRCallee.new(ir), [1, 2]),
    ].each { |call| expect_raises(ArgumentError) { issue.call(call, SpecInstanceOpKind::CallSelf, 0) } }
    expect_raises(ArgumentError) { issue.call(sealed, SpecInstanceOpKind::CallSelf, 1) }
    expect_raises(ArgumentError) { issue.call(sealed, SpecInstanceOpKind::CallSelf, nil) }
    expect_raises(ArgumentError) { issue.call(sealed, SpecInstanceOpKind::LocalRead, 0) }
  end

  it "seals a call on the object in a field" do
    program = build_foreign_graph_variant(<<-CRYSTAL)
      class Inner
        def initialize(@a : ::Int32)
        end

        def add(x : ::Int32) : ::Int32
          @a &+ x &* 2
        end
      end

      class Outer
        def initialize(@left : ::Inner, @right : ::Inner, @b : ::Int32)
        end

        def add(x : ::Int32) : ::Int32
          @b &+ x &* 2
        end

        def both(x : ::Int32) : ::Int32
          @left.add(x) + @right.add(x) + add(x)
        end
      end

      left = Inner.new(1)
      right = Inner.new(2)
      outer = Outer.new(left, right, 3)
      puts(outer.both(4))
      CRYSTAL
    ir = program.method_irs.find! { |entry| entry.method.name == "both" }
    first, second = ir.operations.select(&.kind.call_field?)
    on_self = ir.operations.find!(&.kind.call_self?)
    left, right = first.field.not_nil!, second.field.not_nil!
    {left.name, right.name}.should eq({"left", "right"})
    kind = SpecInstanceOpKind::CallField
    issue = ->(replaced : AdamasV2::ProjectNativeInstanceIROperation, call : AdamasV2::ProjectNativeInstanceIRInnerCall?, other : SpecInstanceOpKind, receiver : Int32?, field : AdamasV2::ProjectNativeInstanceField?) do
      ops = ir.operations.map do |op|
        next op unless op.same?(replaced)
        AdamasV2::ProjectNativeInstanceIROperation.forge_for_spec(other, op.result_id, receiver, nil, nil, field, nil, op.source, inner_call: call)
      end
      AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, ops)
    end
    sealed = first.inner_call.not_nil!
    own = on_self.inner_call.not_nil!
    issue.call(first, sealed, kind, 0, left)
    issue.call(on_self, own, SpecInstanceOpKind::CallSelf, 0, nil)
    [
      {first, nil, kind, 0, left},
      {first, own, kind, 0, left},
      {first, sealed, kind, 0, right},
      {first, sealed, kind, 0, ir.inventory.resolve_field(ir.method.owner, "b")},
      {first, sealed, kind, 0, nil},
      {first, sealed, kind, 1, left},
      {first, sealed, kind, nil, left},
      {first, sealed, SpecInstanceOpKind::CallSelf, 0, nil},
      {first, sealed, SpecInstanceOpKind::CallSelf, 0, left},
      {first, AdamasV2::ProjectNativeInstanceIRInnerCall.new(sealed.callee, [0]), kind, 0, left},
      {on_self, own, kind, 0, left},
      {on_self, sealed, SpecInstanceOpKind::CallSelf, 0, nil},
    ].each { |entry| expect_raises(ArgumentError) { issue.call(*entry) } }
  end

  # A sealed call cannot switch to a method with another result type, and a
  # method cannot return what a call of another type gave.
  it "seals the result type of a call" do
    program = build_foreign_graph_variant(<<-CRYSTAL)
      class Cell
        def initialize(@a : ::Int32)
        end

        def over?(x : ::Int32) : ::Bool
          @a > x
        end

        def add(x : ::Int32) : ::Int32
          @a &+ x
        end

        def pick(x : ::Int32) : ::Int32
          over?(x) ? add(x) : x
        end
      end

      cell = Cell.new(1)
      puts(cell.pick(4))
      CRYSTAL
    ir = program.method_irs.find! { |entry| entry.method.name == "pick" }
    test, add = ir.operations.select(&.kind.call_self?)
    issue = ->(replaced : AdamasV2::ProjectNativeInstanceIROperation, call : AdamasV2::ProjectNativeInstanceIRInnerCall) do
      ops = ir.operations.map do |op|
        next op unless op.same?(replaced)
        AdamasV2::ProjectNativeInstanceIROperation.forge_for_spec(SpecInstanceOpKind::CallSelf, op.result_id, 0, nil, nil, nil, nil, op.source, inner_call: call)
      end
      AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, ops)
    end
    issue.call(test, test.inner_call.not_nil!)
    issue.call(add, add.inner_call.not_nil!)
    expect_raises(ArgumentError) { issue.call(test, add.inner_call.not_nil!) }
    expect_raises(ArgumentError) { issue.call(add, test.inner_call.not_nil!) }
  end

  # The slot of a Bool local holds 1 or 0. No other Int32 value of the method
  # can take its place, and no local can take the slot of another one.
  it "seals the value and the slot of a Bool local" do
    program = build_foreign_graph_variant(<<-CRYSTAL)
      class Cell
        def initialize(@a : ::Int32)
        end

        def pick(x : ::Int32) : ::Int32
          size = x
          big = @a > x
          low = big
          big && low ? size : 3
        end
      end

      cell = Cell.new(1)
      puts(cell.pick(4))
      CRYSTAL
    ir = program.method_irs.find! { |entry| entry.method.name == "pick" }
    writes = ir.operations.select(&.kind.local_write?)
    # The two arms of the comparison store 1 and 0 before `big` gets a value.
    size, _, _, big, low = writes.first(5)
    {size.local_slot, big.local_slot, low.local_slot}.to_a.uniq.size.should eq(3)
    issue = ->(replaced : AdamasV2::ProjectNativeInstanceIROperation, left : Int32?, slot : Int32?) do
      ops = ir.operations.map do |op|
        next op unless op.same?(replaced)
        AdamasV2::ProjectNativeInstanceIROperation.forge_for_spec(op.kind, op.result_id, op.receiver_id, left, nil, nil, nil, op.source, slot: slot)
      end
      AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, ops)
    end
    writes.each { |write| issue.call(write, write.left_id, write.local_slot) }
    expect_raises(ArgumentError) { issue.call(big, size.left_id, big.local_slot) }
    expect_raises(ArgumentError) { issue.call(low, size.left_id, low.local_slot) }
    expect_raises(ArgumentError) { issue.call(size, big.left_id, size.local_slot) }
    expect_raises(ArgumentError) { issue.call(low, low.left_id, size.local_slot) }
    expect_raises(ArgumentError) { issue.call(big, big.left_id, low.local_slot) }
  end

  # A Bool argument is the value of its own condition. No other value of the
  # caller can take its place, and the main program passes only its literal.
  it "seals the Bool arguments of a call" do
    program = build_foreign_graph_variant(<<-CRYSTAL)
      class Cell
        def initialize(@a : ::Int32)
        end

        def choose(on : ::Bool, x : ::Int32) : ::Int32
          on ? @a : x
        end

        def rest(off : ::Bool, x : ::Int32) : ::Int32
          off ? x : @a
        end

        def pick(f : ::Bool, x : ::Int32, g : ::Bool) : ::Int32
          choose(f, x) &+ rest(g, x)
        end
      end

      cell = Cell.new(1)
      puts(cell.pick(true, 4, false))
      CRYSTAL
    ir = program.method_irs.find! { |entry| entry.method.name == "pick" }
    first, second = ir.operations.select(&.kind.call_self?)
    issue = ->(call : AdamasV2::ProjectNativeInstanceIRInnerCall) do
      ops = ir.operations.map do |op|
        next op unless op.same?(first)
        AdamasV2::ProjectNativeInstanceIROperation.forge_for_spec(op.kind, op.result_id, 0, nil, nil, nil, nil, op.source, inner_call: call)
      end
      AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, ops)
    end
    inner_call = AdamasV2::ProjectNativeInstanceIRInnerCall
    sealed = first.inner_call.not_nil!
    {sealed.to_a, second.inner_call.not_nil!.to_a}.should eq({[1, 2], [3, 2]})
    issue.call(inner_call.new(sealed.callee, [1, 2]))
    [[3, 2], [2, 2], [2, 1], [0, 2], [1, 1], [1, 3], [1]].each do |ids|
      expect_raises(ArgumentError) { issue.call(inner_call.new(sealed.callee, ids)) }
    end
    expect_raises(ArgumentError) { issue.call(inner_call.new(second.inner_call.not_nil!.callee, [1, 2])) }

    call = program.invocations.first
    3.times.map { |index| call.argument_at(index) }.to_a.should eq([1, 4, 0])
    3.times do |index|
      value = call.argument_at(index).as(Int32)
      program.with_factory_operand_for_spec(call, value_index: index, source_index: index, target_index: index)
      [1 &- value, 2, -1].each do |wrong|
        expect_raises(ArgumentError, "receiver call differs from exact source argument") do
          program.with_factory_operand_for_spec(call, value_index: index, source_index: index, target_index: index, replacement: wrong)
        end
      end
    end
  end

  # A Bool field gets the value of its own assignment, and a constructor call
  # gives it 1 or 0 for the literal that stands there.
  it "seals the values of Bool fields" do
    program = build_foreign_graph_variant(<<-CRYSTAL)
      class Cell
        def initialize(@on : ::Bool, @a : ::Int32, @off : ::Bool)
        end

        def pick(x : ::Int32, f : ::Bool) : ::Int32
          @on = f
          @a = x
          @off = @on
          @off ? 1 : 2
        end
      end

      cell = Cell.new(true, 3, false)
      puts(cell.pick(4, false))
      CRYSTAL
    ir = program.method_irs.find! { |entry| entry.method.name == "pick" }
    on, a, off = ir.operations.select(&.kind.field_write?)
    read = ir.operations.find!(&.kind.field_read?)
    issue = ->(replaced : AdamasV2::ProjectNativeInstanceIROperation, left : Int32?, field : AdamasV2::ProjectNativeInstanceField) do
      ops = ir.operations.map do |op|
        next op unless op.same?(replaced)
        AdamasV2::ProjectNativeInstanceIROperation.forge_for_spec(op.kind, op.result_id, op.receiver_id, left, nil, field, nil, op.source)
      end
      AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, ops)
    end
    {on, a, off, read}.each { |op| issue.call(op, op.left_id, op.field.not_nil!) }
    expect_raises(ArgumentError) { issue.call(on, a.left_id, on.field.not_nil!) }
    expect_raises(ArgumentError) { issue.call(a, on.left_id, a.field.not_nil!) }
    expect_raises(ArgumentError) { issue.call(off, on.left_id, off.field.not_nil!) }
    expect_raises(ArgumentError) { issue.call(on, on.left_id, a.field.not_nil!) }
    expect_raises(ArgumentError) { issue.call(on, on.left_id, off.field.not_nil!) }
    expect_raises(ArgumentError) { issue.call(read, nil, a.field.not_nil!) }
    expect_raises(ArgumentError) { issue.call(read, nil, off.field.not_nil!) }

    cell = program.constructions.first
    cell.initial_values.should eq([1, 3, 0])
    sources = cell.argument_sources
    program.with_construction_for_spec(cell.logical_object_id, cell.initial_values, sources)
    forged = [[0, 3, 0], [1, 3, 1], [2, 3, 0], [-1, 3, 0], [1, 1, 0], [3, 1, 0]]
    forged.each do |values|
      expect_raises(ArgumentError) do
        program.with_construction_for_spec(cell.logical_object_id, values.map(&.as(Int32 | AdamasV2::ProjectNativeInstanceRootRef)), sources)
      end
    end
  end

  # `&`, `|`, `^` and `==` take the two Bool values that stand there. An Int32
  # value of the method looks the same in the IR and cannot take their place.
  it "seals the operands of Bool operators" do
    program = build_foreign_graph_variant(<<-CRYSTAL)
      class Cell
        def initialize(@a : ::Int32, @on : ::Bool)
        end

        def pick(x : ::Int32, f : ::Bool, g : ::Bool) : ::Int32
          @on = f ^ g
          f ||= x > 2
          @a & x if f == g
          f ? 1 : 2
        end
      end

      cell = Cell.new(1, true)
      puts(cell.pick(4, false, true))
      CRYSTAL
    ir = program.method_irs.find! { |entry| entry.method.name == "pick" }
    # The values of the parameters follow the receiver, which is 0.
    x, f, g = 1, 2, 3
    mixed = ir.operations.find!(&.kind.bitwise_xor_int32?)
    masked = ir.operations.find!(&.kind.bitwise_and_int32?)
    open, _, equal = ir.operations.select(&.kind.field_if?).first(3)
    late = ir.operations.select(&.kind.local_write?)[3]
    {mixed.right_id, equal.right_id, masked.right_id}.should eq({g, g, x})
    issue = ->(replaced : AdamasV2::ProjectNativeInstanceIROperation, kind : SpecInstanceOpKind, left : Int32?, right : Int32?, jump_if : Bool) do
      ops = ir.operations.map do |op|
        next op unless op.same?(replaced)
        AdamasV2::ProjectNativeInstanceIROperation.forge_for_spec(kind, op.result_id, op.receiver_id, left, right, nil, op.core_binding, op.source, slot: op.local_slot, jump_if: jump_if)
      end
      AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, ops)
    end
    {mixed, masked, open, equal, late}.each { |op| issue.call(op, op.kind, op.left_id, op.right_id, op.jump_if?) }
    expect_raises(ArgumentError) { issue.call(mixed, SpecInstanceOpKind::BitwiseOrInt32, mixed.left_id, g, false) }
    expect_raises(ArgumentError) { issue.call(mixed, mixed.kind, g, mixed.left_id, false) }
    expect_raises(ArgumentError) { issue.call(mixed, mixed.kind, mixed.left_id, x, false) }
    expect_raises(ArgumentError) { issue.call(mixed, mixed.kind, x, g, false) }
    expect_raises(ArgumentError) { issue.call(mixed, mixed.kind, f, g, false) }
    expect_raises(ArgumentError) { issue.call(masked, masked.kind, masked.left_id, g, false) }
    expect_raises(ArgumentError) { issue.call(equal, equal.kind, equal.left_id, x, equal.jump_if?) }
    expect_raises(ArgumentError) { issue.call(equal, equal.kind, g, equal.left_id, equal.jump_if?) }
    # `||=` tests the old value and then stores the new one.
    expect_raises(ArgumentError) { issue.call(open, open.kind, g, open.right_id, open.jump_if?) }
    expect_raises(ArgumentError) { issue.call(open, open.kind, open.left_id, open.right_id, !open.jump_if?) }
    expect_raises(ArgumentError) { issue.call(late, late.kind, open.left_id, nil, false) }
    expect_raises(ArgumentError) { issue.call(late, late.kind, x, nil, false) }
  end

  it "seals the zero fill of an object that a method creates" do
    program = build_foreign_graph_variant(<<-CRYSTAL)
      class Row
        def initialize(@step : ::Int32)
          @cells = StaticArray(::Int32, 4).new(0)
          @marks = StaticArray(::Int32, 4).new(0)
        end

        def at(index : ::Int32) : ::Int32
          @marks[index] = @step
          @cells[index]
        end

        def made(index : ::Int32) : ::Int32
          own = ::Row.new(7)
          own.at(index)
        end
      end

      row = Row.new(1)
      puts(row.made(3))
      CRYSTAL
    ir = program.method_irs.find! { |entry| entry.method.name == "made" }
    step, cells, marks = ir.operations.select(&.kind.initialize_field?)
    own = ir.operations.find!(&.kind.allocate?).result_id.not_nil!
    {step.initializer_scalar, cells.initializer_scalar, cells.left_id, marks.left_id}.should eq({7, nil, nil, nil})
    issue = ->(value : Int32?, scalar : Int32?, field : AdamasV2::ProjectNativeInstanceIROperation, kept : Bool) do
      ops = ir.operations.compact_map do |op|
        next op unless op.same?(cells)
        AdamasV2::ProjectNativeInstanceIROperation.forge_for_spec(op.kind, op.result_id, op.receiver_id, value, nil, field.field, nil, op.source, op.initializer, literal: scalar) if kept
      end
      AdamasV2::ProjectNativeInstanceMethodIR.issue_for_spec(ir, ops)
    end
    issue.call(nil, nil, cells, true)
    # A value, a literal, another array and a missing fill.
    [{0, nil, cells, true}, {1, nil, cells, true}, {own, nil, cells, true}, {nil, 0, cells, true}, {nil, nil, marks, true}, {nil, nil, step, true}, {nil, nil, cells, false}].each do |forged|
      expect_raises(ArgumentError) { issue.call(*forged) }
    end
  end
end
