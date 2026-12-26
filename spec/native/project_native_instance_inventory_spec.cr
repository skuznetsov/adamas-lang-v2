require "spec"
require "../../src/adamas_v2"
require "../support/native_instance_bridge"

private BASIC_FIXTURE_ROOT            = File.realpath(File.expand_path("fixtures/instance-bridge-basic", __DIR__))
private CELL_PROJECT                  = BASIC_FIXTURE_ROOT
private IDENTITY_PROJECT              = File.realpath(File.join(BASIC_FIXTURE_ROOT, "identity"))
private REOPEN_PROJECT                = File.realpath(File.join(BASIC_FIXTURE_ROOT, "reopen"))
private ROOT_INT32_REOPEN_PROJECT     = File.realpath(File.join(BASIC_FIXTURE_ROOT, "root-int32-reopening"))
private DUPLICATE_METHOD_PROJECT      = File.realpath(File.join(BASIC_FIXTURE_ROOT, "duplicate-method"))
private MULTIPLE_INITIALIZERS_PROJECT = File.realpath(File.join(BASIC_FIXTURE_ROOT, "multiple-initializers"))

private def native_instance_budget : AdamasV2::ProjectNominalIndexBudget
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

private def capture_instance_project(project : String, root : String) : AdamasV2::ProjectSourceOrigins
  provider = AdamasV2::FileSourceProvider.new(
    project_root: project,
    workspace_id: "native-instance-inventory",
    resolution_root_id: "native-instance-inventory-root",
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
  parsed = session.run(root_path: File.expand_path(root, project))
  unless parsed.readiness == AdamasV2::CompileReadiness::ReadyForSemanticPhase
    detail = parsed.diagnostics.map do |diagnostic|
      "#{diagnostic.phase}/#{diagnostic.code}: #{diagnostic.message} (#{diagnostic.detail_code})"
    end.join("\n")
    raise "compile session is not ready: #{detail}"
  end
  parsed.diagnostic_count.should eq(0)
  result = AdamasV2::ProjectSourceOrigins.seal(parsed, native_instance_budget)
  result.should be_a(AdamasV2::ProjectSourceOriginsSealed)
  result.as(AdamasV2::ProjectSourceOriginsSealed).origins
end

describe "project native instance inventory" do
  it "binds Cell field, method parameters, and receiver-first ABI to the captured two-file closure" do
    origins = capture_instance_project(CELL_PROJECT, "main.cr")
    origins.origin_count.should eq(2)
    origins.require_edge_count.should eq(1)

    result = AdamasV2::ProjectNativeInstanceInventory.build(origins, native_instance_budget)
    result.should be_a(AdamasV2::ProjectNativeInstanceInventoryBuilt)
    inventory = result.as(AdamasV2::ProjectNativeInstanceInventoryBuilt).inventory
    inventory.classes.size.should eq(1)

    klass = inventory.class_for_path(["Cell"]).not_nil!
    klass.type_key.qualified_name.should eq("Cell")
    klass.fields.map(&.name).should eq(["value"])
    klass.fields.first.value_type.kind.int32?.should be_true

    initializer = inventory.resolve_method(klass.type_key, "initialize", 1).not_nil!
    expect_raises(ArgumentError) { inventory.resolve_method(klass.type_key, "initialize", -1) }
    initializer.result_type.kind.should eq(AdamasV2::ProjectNativeInstanceTypeKind::NoValue)
    initializer.parameters.map(&.name).should eq(["value"])
    initializer.parameters.first.instance_variable.should be_true

    initialization = AdamasV2::ProjectNativeInstanceInitializerLowerer.lower(inventory, klass)
    initialization.should be_a(AdamasV2::ProjectNativeInstanceInitializerBuilt)
    initializer_ir = initialization.as(AdamasV2::ProjectNativeInstanceInitializerBuilt).ir
    initializer_ir.formals.map(&.value_id).should eq([0, 1])
    initializer_ir.formals.map(&.value_type.kind).should eq([
      AdamasV2::ProjectNativeInstanceTypeKind::Reference,
      AdamasV2::ProjectNativeInstanceTypeKind::Int32,
    ])
    initializer_ir.field_writes.map(&.field.name).should eq(["value"])
    initializer_ir.field_writes.map(&.receiver_id).should eq([0])
    initializer_ir.field_writes.map(&.value_id).should eq([1])

    add = inventory.resolve_method(klass.type_key, "add", 1).not_nil!
    add.result_type.kind.should eq(AdamasV2::ProjectNativeInstanceTypeKind::Int32)
    add.parameters.map(&.name).should eq(["delta"])
    add.physical_parameter_types.map(&.kind).should eq([
      AdamasV2::ProjectNativeInstanceTypeKind::Reference,
      AdamasV2::ProjectNativeInstanceTypeKind::Int32,
    ])
    add.physical_parameter_types.first.nominal_key.should eq(klass.type_key)

    lowered = AdamasV2::ProjectNativeInstanceMethodLowerer.lower(inventory, add)
    lowered.should be_a(AdamasV2::ProjectNativeInstanceIRRejected)
    lowered.as(AdamasV2::ProjectNativeInstanceIRRejected).code.should eq("UnresolvedOperatorBinding")

    second_snapshot = AdamasV2::ProjectNativeInstanceInventory.build(origins, native_instance_budget)
      .as(AdamasV2::ProjectNativeInstanceInventoryBuilt).inventory
    second_key = second_snapshot.class_for_path(["Cell"]).not_nil!.type_key
    klass.type_key.same_type?(second_key).should be_false
    foreign_lowering = AdamasV2::ProjectNativeInstanceMethodLowerer.lower(second_snapshot, add)
    foreign_lowering.should be_a(AdamasV2::ProjectNativeInstanceIRRejected)
    foreign_lowering.as(AdamasV2::ProjectNativeInstanceIRRejected).code.should eq("ForeignMethod")
  end

  it "keeps equal short class names distinct by canonical qualified owner" do
    origins = capture_instance_project(IDENTITY_PROJECT, "main.cr")
    result = AdamasV2::ProjectNativeInstanceInventory.build(origins, native_instance_budget)
    result.should be_a(AdamasV2::ProjectNativeInstanceInventoryBuilt)
    inventory = result.as(AdamasV2::ProjectNativeInstanceInventoryBuilt).inventory

    left = inventory.class_for_path(["Left", "Cell"]).not_nil!
    right = inventory.class_for_path(["Right", "Cell"]).not_nil!
    left.type_key.qualified_name.should eq("Left::Cell")
    right.type_key.qualified_name.should eq("Right::Cell")
    left.type_key.same_type?(right.type_key).should be_false
    inventory.resolve_field(left.type_key, "value").not_nil!.owner.same_type?(left.type_key).should be_true
    inventory.resolve_field(right.type_key, "value").not_nil!.owner.same_type?(right.type_key).should be_true
  end

  it "refuses same-path class contributions until reopen semantics are merged" do
    origins = capture_instance_project(REOPEN_PROJECT, "main.cr")
    result = AdamasV2::ProjectNativeInstanceInventory.build(origins, native_instance_budget)
    result.should be_a(AdamasV2::ProjectNativeInstanceInventoryRejected)
    result.as(AdamasV2::ProjectNativeInstanceInventoryRejected).code.should eq("ClassReopeningUnsupported")
  end

  it "refuses a root Int32 reopening from another required source unit" do
    origins = capture_instance_project(ROOT_INT32_REOPEN_PROJECT, "main.cr")
    origins.origin_count.should eq(3)
    result = AdamasV2::ProjectNativeInstanceInventory.build(origins, native_instance_budget)
    result.should be_a(AdamasV2::ProjectNativeInstanceInventoryRejected)
    result.as(AdamasV2::ProjectNativeInstanceInventoryRejected).code.should eq("BuiltinTypeReopeningUnsupported")
  end

  it "refuses source declarations that claim any pinned prelude name" do
    source = <<-CRYSTAL
      class Cell
        def initialize(@value : ::Int32)
        end

        def bump(delta : ::Int32) : ::Int32
          @value + delta
        end
      end

      cell = Cell.new(1)
      puts(cell.bump(2))
      CRYSTAL
    names = AdamasV2::OwnerContextProfile.root_registrations.map(&.name).select(&.matches?(/\A[A-Z]\w*\z/))
    names.size.should eq(122)
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("prelude-names") do |scratch|
      build = ->(text : String) do
        File.write(File.join(scratch, "main.cr"), text)
        AdamasV2::ProjectNativeInstanceInventory.build(capture_instance_project(scratch, "main.cr"), native_instance_budget)
      end
      claims = names.map { |name| "class #{name}\n  def initialize(@value : ::Int32)\n  end\nend\n" }
      claims << "module Crystal\n  class Added\n  end\nend\n"
      claims << "class Object\n  def added(value : ::Int32) : ::Int32\n    value\n  end\nend\n"
      claims.each do |claim|
        result = build.call(claim + source)
        result.should be_a(AdamasV2::ProjectNativeInstanceInventoryRejected), claim
        result.as(AdamasV2::ProjectNativeInstanceInventoryRejected).code.should eq("BuiltinTypeReopeningUnsupported"), claim
      end
      # Equal short names and near misses stay project types.
      member = "  def initialize(@value : ::Int32)\n  end\n"
      {"class Objects\n#{member}end\n", "module Local\n  class Object\n#{member}  end\nend\n"}.each do |control|
        build.call(control + source).should be_a(AdamasV2::ProjectNativeInstanceInventoryBuilt), control
      end
    end
  end

  it "covers prelude reopenings that Crystal rejects" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("prelude-pin") do |scratch|
      tail = "class Cell\n  def initialize(@value : ::Int32)\n  end\n\n  def bump(delta : ::Int32) : ::Int32\n    @value + delta\n  end\nend\ncell = Cell.new(1)\nputs(cell.bump(2))\n"
      {"Local" => true, "Object" => false, "Reference" => false, "Box" => false}.each do |name, accepted|
        File.write(File.join(scratch, "main.cr"), "class #{name}\n  def initialize(@value : ::Int32)\n  end\nend\n#{tail}")
        AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(scratch)[:success].should eq(accepted), name
      end
    end
  end

  it "refuses duplicate method resolution keys instead of selecting a source definition implicitly" do
    origins = capture_instance_project(DUPLICATE_METHOD_PROJECT, "main.cr")
    result = AdamasV2::ProjectNativeInstanceInventory.build(origins, native_instance_budget)
    result.should be_a(AdamasV2::ProjectNativeInstanceInventoryRejected)
    result.as(AdamasV2::ProjectNativeInstanceInventoryRejected).code.should eq("DuplicateMethodResolutionKey")
  end

  it "refuses multiple initializer arities before constructing implicit field writes" do
    origins = capture_instance_project(MULTIPLE_INITIALIZERS_PROJECT, "main.cr")
    result = AdamasV2::ProjectNativeInstanceInventory.build(origins, native_instance_budget)
    result.should be_a(AdamasV2::ProjectNativeInstanceInventoryRejected)
    result.as(AdamasV2::ProjectNativeInstanceInventoryRejected).code.should eq("MultipleInitializersUnsupported")
  end

  it "refuses an unused method forall even when its concrete scalar signature fits the native lane" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-forall") do |project|
      File.write(File.join(project, "main.cr"), <<-CR)
        class GenericMethodProbe
          def read(value : ::Int32) : ::Int32 forall T
            value
          end
        end
        CR

      pin = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      pin[:success].should be_true, pin[:stderr]

      origins = capture_instance_project(project, "main.cr")
      result = AdamasV2::ProjectNativeInstanceInventory.build(origins, native_instance_budget)
      result.should be_a(AdamasV2::ProjectNativeInstanceInventoryRejected)
      rejected = result.as(AdamasV2::ProjectNativeInstanceInventoryRejected)
      rejected.code.should eq("GenericMethodUnsupported")
    end
  end

  it "lets a factory pass an earlier object, but no later one, to a constructor" do
    # No program can create the first Cell, so lower the methods directly.
    source = <<-CRYSTAL
      class Cell
        def initialize(@n : ::Int32, @prev : ::Cell)
        end

        def grow(prev : ::Cell, n : ::Int32) : ::Cell
          first = ::Cell.new(n, prev)
          second = ::Cell.new(2, first)
          second
        end

        def drop(prev : ::Cell, n : ::Int32) : ::Cell
          first = ::Cell.new(n, prev)
          second = ::Cell.new(2, first)
          first
        end

        def early(prev : ::Cell, n : ::Int32) : ::Cell
          first = ::Cell.new(n, second)
          second = ::Cell.new(2, prev)
          second
        end
      end
      CRYSTAL
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-constructor-argument") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      origins = capture_instance_project(File.realpath(scratch), "main.cr")
      inventory = AdamasV2::ProjectNativeInstanceInventory.build(origins, native_instance_budget)
        .as(AdamasV2::ProjectNativeInstanceInventoryBuilt).inventory
      key = inventory.class_for_path(["Cell"]).not_nil!.type_key
      grow, drop, early = %w(grow drop early).map do |name|
        AdamasV2::ProjectNativeInstanceMethodLowerer.lower(inventory, inventory.resolve_method(key, name, 2).not_nil!)
      end
      # The result publishes the objects that it holds, but not its holders.
      {grow => [true, true], drop => [true, false]}.each do |lowered, published|
        ir = lowered.as(AdamasV2::ProjectNativeInstanceIRBuilt).ir
        facts = AdamasV2::ProjectNativeInstanceEscapeAnalysis.query_all(ir, max_operations: 64)
        facts.map(&.escape.escapes_to_caller?).should eq(published)
        facts.map(&.escape.no_escape?).should eq(published.map { |value| !value })
      end
      early.should be_a(AdamasV2::ProjectNativeInstanceIRRejected)
      early.as(AdamasV2::ProjectNativeInstanceIRRejected).message
        .should eq("constructor argument requires the exact typed parameter, an earlier local object of its class, a decimal Int32 literal, or one +, &+ or &- of literals and Int32 parameters")
    end
  end
end
