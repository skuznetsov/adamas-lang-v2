require "../spec_helper"
require "../support/native_instance_bridge"

module AdamasV2
  def self.borrowed_byte_ir_for_spec(program : ProjectScalarProgram) : String
    plan = ProjectScalarEmissionPlan.build(program)
    ScalarLLVMEmitter.new(program.main, false, project_program: program, project_emission_plan: plan).emit
  end
end

private def with_borrowed_byte_program(source : String, &)
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("hosted-borrowed-bytes") do |project|
    root = File.join(project, "main.adm")
    File.write(root, source)
    session = AdamasV2::CompileSession.new(
      source_provider: AdamasV2::FileSourceProvider.new(
        project_root: project, workspace_id: "hosted-borrowed-bytes", resolution_root_id: "project",
      ),
      unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
      budget: AdamasV2::CompileSessionBudget.new(
        max_units: 1, max_require_edges: 1, max_dependency_depth: 1,
        max_file_bytes: 4096_i64, max_aggregate_bytes: 4096_i64,
        parse_budget: AdamasV2::ParseBudget.new,
      ),
      experimental_adamas: true,
    )
    snapshot = session.run(root_path: root)
    snapshot.readiness.ready_for_semantic_phase?.should be_true, snapshot.diagnostics.first?.try(&.message)
    budget = AdamasV2::ProjectNominalIndexBudget.new(
      max_units: 1, max_nodes: 512_i64, max_require_edges: 1_i64, max_events: 128_i64,
      max_unit_depth: 1, max_ast_depth: 64, max_total_source_bytes: 4096_i64,
    )
    origins = AdamasV2::ProjectSourceOrigins.seal(snapshot, budget).as(AdamasV2::ProjectSourceOriginsSealed).origins
    inventory = AdamasV2::ProjectFunctionInventory.build(origins)
    lowered = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, origins.root_origin).lower
    lowered.success?.should be_true, lowered.unavailable.try(&.diagnostic.message)
    yield lowered.program.not_nil!
  end
end

describe "hosted borrowed byte source authority" do
  it "lowers each allowed unit operation to checked unsigned arithmetic" do
    source = <<-ADAMAS
      fun adamas_read_u16_be(bytes : BorrowedBytes, cursor : UInt64) : UInt32
        input = bytes
        start = input.start
        at = start + ByteCount.new(cursor)
        used = at - start
        available = input.size
        if used <= available and available - used >= ByteCount.new(2_u64)
          input.read_u16_be(at, 0x10000_u32)
        else
          0x10000_u32
        end
      end
      ADAMAS

    with_borrowed_byte_program(source) do |program|
      tree = program.resolve(program.export.not_nil!.reference).tree
      tree.local_types.should eq([
        AdamasV2::ScalarValueType::BorrowedBytes, AdamasV2::ScalarValueType::UInt64,
        AdamasV2::ScalarValueType::BorrowedBytes, AdamasV2::ScalarValueType::ByteOffset,
        AdamasV2::ScalarValueType::ByteOffset, AdamasV2::ScalarValueType::ByteCount,
        AdamasV2::ScalarValueType::ByteCount,
      ])
      ir = AdamasV2.borrowed_byte_ir_for_spec(program)
      ir.lines.count(&.includes?("call { i64, i1 } @llvm.uadd.with.overflow.i64")).should eq(1)
      ir.lines.count(&.includes?("call { i64, i1 } @llvm.usub.with.overflow.i64")).should eq(2)
      ir.should contain("icmp ule i64")
      ir.should contain("icmp uge i64")
    end
  end

  it "rejects replacing a size query with a start query at the same source span" do
    source = <<-ADAMAS
      fun adamas_read_u16_be(bytes : BorrowedBytes) : UInt32
        _ = bytes.size
        1_u32
      end
      ADAMAS

    with_borrowed_byte_program(source) do |program|
      export = program.export.not_nil!
      body = program.resolve(export.reference)
      tree = body.tree
      nodes = tree.nodes
      size = nodes.find!(&.kind.borrowed_bytes_size?)
      nodes[size.ref.index.to_i] = AdamasV2::ScalarNode.new(
        size.ref, AdamasV2::ScalarNodeKind::BorrowedBytesStart, size.span, nil, nil, nil, size.children,
      )
      forged_tree = AdamasV2::ScalarTree.new(
        tree.revision, tree.arena_id, tree.root, tree.local_count, nodes, tree.local_types, tree.local_names,
        language_profile: tree.language_profile, borrowed_bytes: true,
      )
      forged_bodies = program.reachable_bodies
      forged_bodies[export.reference] = AdamasV2::ProjectScalarFunctionBody.issue(
        body.candidate, body.origin, body.source_body_ref, forged_tree, body.parameters,
      )

      expect_raises(ArgumentError, "borrowed intrinsic kind differs from its source call") do
        AdamasV2::ProjectScalarProgramValidator.validate!(
          program.source_origins, program.inventory, program.root_origin, program.main, program.root_statement_refs,
          forged_bodies, AdamasV2::ScalarCompileBudget.new, export: export)
      end
    end
  end
end
