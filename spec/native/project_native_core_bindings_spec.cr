require "spec"
require "../../src/adamas_v2"
require "../support/native_instance_bridge"

private BASIC_FIXTURE_ROOT  = File.realpath(File.expand_path("fixtures/instance-bridge-basic", __DIR__))
private CELL_CORE_PROJECT   = BASIC_FIXTURE_ROOT
private PUTS_SHADOW_PROJECT = File.realpath(File.join(BASIC_FIXTURE_ROOT, "puts-shadow"))

private def core_inventory_budget : AdamasV2::ProjectNominalIndexBudget
  AdamasV2::ProjectNominalIndexBudget.new(
    max_units: 8,
    max_nodes: 20_000_i64,
    max_require_edges: 16_i64,
    max_events: 20_000_i64,
    max_unit_depth: 4,
    max_ast_depth: 256,
    max_total_source_bytes: 65_536_i64,
  )
end

private def core_origins(project : String) : AdamasV2::ProjectSourceOrigins
  provider = AdamasV2::FileSourceProvider.new(
    project_root: project,
    workspace_id: "native-core-binding",
    resolution_root_id: "native-core-binding-root",
  )
  session = AdamasV2::CompileSession.new(
    source_provider: provider,
    unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
    budget: AdamasV2::CompileSessionBudget.new(
      max_units: 8,
      max_require_edges: 16,
      max_dependency_depth: 4,
      max_file_bytes: 16_384_i64,
      max_aggregate_bytes: 65_536_i64,
      parse_budget: AdamasV2::ParseBudget.new,
    ),
  )
  parsed = session.run(root_path: File.expand_path("main.cr", project))
  unless parsed.readiness == AdamasV2::CompileReadiness::ReadyForSemanticPhase
    detail = parsed.diagnostics.map { |d| "#{d.phase}/#{d.code}: #{d.message}" }.join("\n")
    raise "compile session is not ready: #{detail}"
  end
  parsed.diagnostic_count.should eq(0)
  sealed = AdamasV2::ProjectSourceOrigins.seal(parsed, core_inventory_budget)
  sealed.should be_a(AdamasV2::ProjectSourceOriginsSealed)
  sealed.as(AdamasV2::ProjectSourceOriginsSealed).origins
end

private def core_inventory(origins : AdamasV2::ProjectSourceOrigins) : AdamasV2::ProjectNativeInstanceInventory
  result = AdamasV2::ProjectNativeInstanceInventory.build(origins, core_inventory_budget)
  result.should be_a(AdamasV2::ProjectNativeInstanceInventoryBuilt)
  result.as(AdamasV2::ProjectNativeInstanceInventoryBuilt).inventory
end

private def pinned_core_environment : AdamasV2::PinnedCrystalSourceEnvironment
  AdamasV2::SpecSupport::NativeInstanceBridge.pinned_environment
end

describe "pinned native core bindings" do
  it "binds checked and wrapping Int32 operators plus the free puts definition to locked source captures" do
    origins = core_origins(CELL_CORE_PROJECT)
    inventory = core_inventory(origins)
    built = AdamasV2::ProjectNativeCoreBindingSet.build(pinned_core_environment, inventory)
    built.should be_a(AdamasV2::ProjectNativeCoreBindingsBuilt)
    bindings = built.as(AdamasV2::ProjectNativeCoreBindingsBuilt).bindings

    checked = bindings.checked_int32_add_for(inventory).not_nil!
    checked.operation.should eq(AdamasV2::ProjectNativeCoreBindingOperation::Int32CheckedAdd)
    checked.effect.should eq(AdamasV2::ProjectNativeCoreEffect::RaisesOverflow)
    checked.overflow_lowering.should eq(AdamasV2::ProjectNativeCoreOverflowLowering::TrapUntilExceptionRuntime)
    checked.semantic_signature.should eq("::Int32#+(other : ::Int32) : ::Int32")
    checked.source_sha256.should eq("62fe263764198ee4be5ca4a3f5f723686fb233ce2201212927aa911093de80cf")
    checked.source_sha256s.should eq([
      "62fe263764198ee4be5ca4a3f5f723686fb233ce2201212927aa911093de80cf",
      "a55cda18887f1354fc5279f0310fc3de63f6b64b07ecda456f822b4403d81c10",
    ])
    checked.profile_commit.should eq("73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef")

    wrapping = bindings.wrapping_int32_add_for(inventory).not_nil!
    wrapping.operation.should eq(AdamasV2::ProjectNativeCoreBindingOperation::Int32WrappingAdd)
    wrapping.effect.should eq(AdamasV2::ProjectNativeCoreEffect::Pure)
    wrapping.semantic_signature.should eq("::Int32#&+(other : ::Int32) : ::Int32")
    wrapping.should_not be(checked)

    wrapping_subtract = bindings.wrapping_int32_subtract_for(inventory).not_nil!
    wrapping_subtract.operation.should eq(AdamasV2::ProjectNativeCoreBindingOperation::Int32WrappingSubtract)
    wrapping_subtract.effect.should eq(AdamasV2::ProjectNativeCoreEffect::Pure)
    wrapping_subtract.overflow_lowering.should eq(AdamasV2::ProjectNativeCoreOverflowLowering::NotApplicable)
    wrapping_subtract.semantic_signature.should eq("::Int32#&-(other : ::Int32) : ::Int32")
    wrapping_subtract.source_sha256s.should eq([
      "62fe263764198ee4be5ca4a3f5f723686fb233ce2201212927aa911093de80cf",
      "a55cda18887f1354fc5279f0310fc3de63f6b64b07ecda456f822b4403d81c10",
    ])
    wrapping_subtract.should_not be(checked)
    wrapping_subtract.should_not be(wrapping)

    puts_definition = bindings.root_puts_definition_for(inventory).not_nil!
    puts_definition.operation.should eq(AdamasV2::ProjectNativeCoreBindingOperation::RootFreePutsDefinition)
    puts_definition.effect.should eq(AdamasV2::ProjectNativeCoreEffect::WritesStdout)
    puts_definition.semantic_signature.should contain("call-site specialization is unresolved")
    puts_definition.source_sha256.should eq("305cdae6784e26b44c926490fbb51f0ba7492cd3de758d5aa05b258edffe5d73")

    klass = inventory.class_for_path(["Cell"]).not_nil!
    add = inventory.resolve_method(klass.type_key, "add", 1).not_nil!
    lowered = AdamasV2::ProjectNativeInstanceMethodLowerer.lower(inventory, add, bindings)
    lowered.should be_a(AdamasV2::ProjectNativeInstanceIRBuilt)
    ir = lowered.as(AdamasV2::ProjectNativeInstanceIRBuilt).ir
    addition = ir.operations[1]
    addition.kind.should eq(AdamasV2::ProjectNativeInstanceIROperationKind::CheckedAddInt32)
    addition.core_binding.should eq(checked)
    addition.left_id.should eq(2)
    addition.right_id.should eq(1)

    other_inventory = core_inventory(origins)
    bindings.checked_int32_add_for(other_inventory).should be_nil
    bindings.wrapping_int32_subtract_for(other_inventory).should be_nil
  end

  it "binds Int32 array reads and writes to the pinned index rule" do
    origins = core_origins(File.realpath(File.expand_path("fixtures/instance-array-fields", __DIR__)))
    inventory = core_inventory(origins)
    bindings = AdamasV2::ProjectNativeCoreBindingSet.build(pinned_core_environment, inventory).as(AdamasV2::ProjectNativeCoreBindingsBuilt).bindings
    bindings.int32_array_source_for?(inventory).should be_true
    static_array = "d5ccfb1e00ec7d2bc4aa840ed0e994b787e1499ed2f8ec7defa5a1b5e24d9344"
    indexable = "cc658c7c0be1827fbb8bf364d80ce5bce68859404c5c397db0be90fc044a47c8"
    mutable = "21e66af00153c1052dbd75f53a76dec9dac9fd8f540dfb540ad98960802c54de"
    read = bindings.int32_array_read_for(inventory).not_nil!
    read.operation.should eq(AdamasV2::ProjectNativeCoreBindingOperation::Int32ArrayRead)
    read.semantic_signature.should eq("::StaticArray(::Int32, N)#[](index : ::Int32) : ::Int32")
    read.source_sha256s.should eq([static_array, indexable])
    write = bindings.int32_array_write_for(inventory).not_nil!
    write.operation.should eq(AdamasV2::ProjectNativeCoreBindingOperation::Int32ArrayWrite)
    write.semantic_signature.should eq("::StaticArray(::Int32, N)#[]=(index : ::Int32, value : ::Int32) : ::Int32")
    write.source_sha256s.should eq([static_array, indexable, mutable])
    [read, write].each do |binding|
      binding.effect.should eq(AdamasV2::ProjectNativeCoreEffect::RaisesIndexError)
      binding.overflow_lowering.should eq(AdamasV2::ProjectNativeCoreOverflowLowering::TrapUntilExceptionRuntime)
    end

    other = core_inventory(origins)
    bindings.int32_array_source_for?(other).should be_false
    bindings.int32_array_read_for(other).should be_nil
    bindings.int32_array_write_for(other).should be_nil
  end

  it "binds Int32 division to the pinned definitions of Int" do
    origins = core_origins(CELL_CORE_PROJECT)
    inventory = core_inventory(origins)
    bindings = AdamasV2::ProjectNativeCoreBindingSet.build(pinned_core_environment, inventory).as(AdamasV2::ProjectNativeCoreBindingsBuilt).bindings
    other = core_inventory(origins)
    {
      {"//", AdamasV2::ProjectNativeCoreBindingOperation::Int32FloorDivide},
      {"%", AdamasV2::ProjectNativeCoreBindingOperation::Int32FloorModulo},
    }.each do |spelling, operation|
      binding = bindings.int32_operator_for(inventory, spelling).not_nil!
      binding.operation.should eq(operation)
      binding.semantic_signature.should eq("::Int32##{spelling}(other : ::Int32) : ::Int32")
      binding.source_sha256s.should eq([
        "724c2a98c24ddb251a9c05a928c5d0f387834262483badda37a496228e4416ed",
        "62fe263764198ee4be5ca4a3f5f723686fb233ce2201212927aa911093de80cf",
        "a55cda18887f1354fc5279f0310fc3de63f6b64b07ecda456f822b4403d81c10",
      ])
      binding.effect.should eq(AdamasV2::ProjectNativeCoreEffect::RaisesDivisionError)
      binding.overflow_lowering.should eq(AdamasV2::ProjectNativeCoreOverflowLowering::TrapUntilExceptionRuntime)
      binding.authorized_for?(inventory, operation).should be_true
      bindings.int32_operator_for(other, spelling).should be_nil
    end
  end

  it "refuses a user root-scope puts definition before binding the pinned free definition" do
    origins = core_origins(PUTS_SHADOW_PROJECT)
    inventory = core_inventory(origins)
    result = AdamasV2::ProjectNativeCoreBindingSet.build(pinned_core_environment, inventory)
    result.should be_a(AdamasV2::ProjectNativeCoreBindingsRejected)
    result.as(AdamasV2::ProjectNativeCoreBindingsRejected).code.should eq("RootFreePutsShadowUnsupported")
  end

  it "refuses a direct enum macro for while constructing core bindings" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-core-binding-macro-for") do |project|
      File.write(File.join(project, "main.cr"), <<-CR)
        enum MacroForCoreBinding
          {% for item in items %}Hidden = item{% end %}
        end
        CR

      origins = core_origins(project)
      tree = origins.origins.first.not_nil!.tree
      enum_node = tree.nodes.find(&.kind.enum_def?).not_nil!
      enum_body = tree.resolve(enum_node.children.last)
      enum_body.kind.should eq(AdamasV2::SyntaxNodeKind::EnumBody)
      enum_body.children.map { |ref| tree.resolve(ref).kind }.should eq([
        AdamasV2::SyntaxNodeKind::MacroTemplateFor,
      ])

      inventory = core_inventory(origins)
      result = AdamasV2::ProjectNativeCoreBindingSet.build(pinned_core_environment, inventory)
      result.should be_a(AdamasV2::ProjectNativeCoreBindingsRejected)
      result.as(AdamasV2::ProjectNativeCoreBindingsRejected).code.should eq("UnexpandedCompileTimeEffect")
    end
  end

  it "refuses enum annotation effects while constructing core bindings" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-core-binding-enum-annotation") do |project|
      File.write(File.join(project, "main.cr"), <<-CR)
        enum AnnotatedCoreBinding
          @[Deprecated("outside native closure")]
          Ready = 1
        end
        CR

      origins = core_origins(project)
      tree = origins.origins.first.not_nil!.tree
      enum_node = tree.nodes.find(&.kind.enum_def?).not_nil!
      enum_body = tree.resolve(enum_node.children.last)
      enum_body.kind.should eq(AdamasV2::SyntaxNodeKind::EnumBody)
      enum_body.children.map { |ref| tree.resolve(ref).kind }.should eq([
        AdamasV2::SyntaxNodeKind::Annotation,
        AdamasV2::SyntaxNodeKind::EnumMember,
      ])

      inventory = core_inventory(origins)
      result = AdamasV2::ProjectNativeCoreBindingSet.build(pinned_core_environment, inventory)
      result.should be_a(AdamasV2::ProjectNativeCoreBindingsRejected)
      result.as(AdamasV2::ProjectNativeCoreBindingsRejected).code.should eq("UnexpandedCompileTimeEffect")
    end
  end
end
