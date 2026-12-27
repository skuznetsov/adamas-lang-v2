require "../spec_helper"
require "../support/native_instance_bridge"

module AdamasV2
  def self.borrowed_int32_ir_for_spec(program : ProjectScalarProgram) : String
    plan = ProjectScalarEmissionPlan.build(program)
    ScalarLLVMEmitter.new(program.main, false, project_program: program, project_emission_plan: plan)
      .emit_export(ScalarOptimizationMode::Direct)
  end
end

private alias SlotType = AdamasV2::ScalarValueType

describe "borrowed Int32 C ABI" do
  it "admits exactly one leading exclusive slot and scalar integer arguments" do
    abi = AdamasV2::ScalarCExportABI.capture(
      [SlotType::BorrowedInt32, SlotType::Int32, SlotType::UInt64], SlotType::Int32,
    ).not_nil!
    abi.kind.should eq(AdamasV2::ScalarExportKind::BorrowedInt32)
    abi.each_parameter do |type, access, index|
      if index == 0
        type.should eq(SlotType::BorrowedInt32)
        access.should eq(AdamasV2::ScalarCExportABI::BorrowAccess::ExclusiveInt32)
      else
        access.should be_nil
      end
    end
  end

  it "refuses misplaced, repeated, or returned borrowed slots and non-Int32 results" do
    [
      {[SlotType::Int32, SlotType::BorrowedInt32], SlotType::Int32},
      {[SlotType::BorrowedInt32, SlotType::BorrowedInt32], SlotType::Int32},
      {[SlotType::BorrowedInt32], SlotType::BorrowedInt32},
      {[SlotType::BorrowedInt32], SlotType::UInt64},
      {[SlotType::BorrowedInt32, SlotType::Bool], SlotType::Int32},
    ].each do |parameters, result|
      AdamasV2::ScalarCExportABI.capture(parameters, result).should be_nil
    end
  end
end

private def slot_lower(source : String, &)
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("borrowed-int32") do |project|
    root = File.join(project, "main.adm")
    File.write(root, source)
    session = AdamasV2::CompileSession.new(
      source_provider: AdamasV2::FileSourceProvider.new(project_root: project, workspace_id: "slot", resolution_root_id: "project"),
      unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
      budget: AdamasV2::CompileSessionBudget.new(
        max_units: 1, max_require_edges: 1, max_dependency_depth: 1,
        max_file_bytes: 4096_i64, max_aggregate_bytes: 4096_i64, parse_budget: AdamasV2::ParseBudget.new,
      ),
      experimental_adamas: true,
    )
    snapshot = session.run(root_path: root)
    snapshot.readiness.ready_for_semantic_phase?.should be_true
    budget = AdamasV2::ProjectNominalIndexBudget.new(
      max_units: 1, max_nodes: 512_i64, max_require_edges: 1_i64, max_events: 128_i64,
      max_unit_depth: 1, max_ast_depth: 64, max_total_source_bytes: 4096_i64,
    )
    origins = AdamasV2::ProjectSourceOrigins.seal(snapshot, budget).as(AdamasV2::ProjectSourceOriginsSealed).origins
    inventory = AdamasV2::ProjectFunctionInventory.build(origins)
    yield AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, origins.root_origin).lower
  end
end

describe "borrowed Int32 source" do
  it "passes a slot to a helper and emits a null check and volatile access" do
    slot_lower(<<-ADAMAS) do |lowered|
      def write(slot : BorrowedInt32, n : Int32) : Int32 no alloc no raise
        slot.store(n)
        slot.load()
      end
      fun observe(slot : BorrowedInt32, n : Int32) : Int32 no alloc no raise
        write(slot, n)
      end
      ADAMAS
      lowered.success?.should be_true, lowered.unavailable.try(&.diagnostic.message)
      program = lowered.program.not_nil!
      ir = AdamasV2.borrowed_int32_ir_for_spec(program)
      ir.should contain("icmp eq ptr %arg0, null")
      ir.should contain("call void @llvm.trap()")
      ir.should contain("store volatile i32")
      ir.should contain("load volatile i32")
    end
  end

  it "rejects slot aliases" do
    slot_lower(<<-ADAMAS) do |lowered|
      fun observe(slot : BorrowedInt32) : Int32
        alias_slot = slot
        alias_slot.load()
      end
      ADAMAS
      lowered.success?.should be_false
    end
  end
end

describe "borrowed Int32 boundaries" do
  {
    "ordinary scalar programs" => <<-ADAMAS,
      def read(slot : BorrowedInt32) : Int32
        slot.load()
      end
      1
      ADAMAS
    "returned handles" => <<-ADAMAS,
      def keep(slot : BorrowedInt32) : BorrowedInt32
        slot
      end
      fun observe(slot : BorrowedInt32) : Int32
        keep(slot).load()
      end
      ADAMAS
    "duplicate helper slots" => <<-ADAMAS,
      def read(a : BorrowedInt32, b : BorrowedInt32) : Int32
        a.load()
      end
      fun observe(slot : BorrowedInt32) : Int32
        read(slot, slot)
      end
      ADAMAS
    "a mutable handle in a match guard" => <<-ADAMAS,
      def check(slot : BorrowedInt32) : Bool
        slot.store(0)
        true
      end
      fun observe(slot : BorrowedInt32, mode : Int32) : Int32
        match mode
        when 1 if check(slot) then 1
        else 0
        end
      end
      ADAMAS
    "a borrowed byte view captured until exit" => <<-ADAMAS,
      def release(bytes : BorrowedBytes) : Int32
        0
      end
      fun observe(bytes : BorrowedBytes) : UInt32
        defer(release(bytes))
        0_u32
      end
      ADAMAS
    "non-integer writes" => <<-ADAMAS,
      fun observe(slot : BorrowedInt32) : Int32
        slot.store(true)
        slot.load()
      end
      ADAMAS
    "integer conversions" => <<-ADAMAS,
      fun observe(slot : BorrowedInt32) : Int32
        slot.to_i()
      end
      ADAMAS
    "misplaced export slots" => <<-ADAMAS,
      fun observe(n : Int32, slot : BorrowedInt32) : Int32
        slot.load()
      end
      ADAMAS
  }.each do |name, source|
    it "rejects #{name}" do
      slot_lower(source) do |lowered|
        lowered.success?.should be_false
      end
    end
  end
end
