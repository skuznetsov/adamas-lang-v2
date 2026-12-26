require "../spec_helper"
require "../support/native_instance_bridge"

module AdamasV2
  def self.borrowed_byte_ir_for_spec(program : ProjectScalarProgram) : String
    plan = ProjectScalarEmissionPlan.build(program)
    ScalarLLVMEmitter.new(program.main, false, project_program: program, project_emission_plan: plan).emit
  end

  def self.hosted_export_ir_for_spec(plan : ProjectScalarEmissionPlan) : String
    program = plan.program
    ScalarLLVMEmitter.new(program.main, false, project_program: program, project_emission_plan: plan)
      .emit_export(ScalarOptimizationMode::Direct)
  end
end

private def with_hosted_export_program(source : String, &)
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("hosted-export") do |project|
    root = File.join(project, "main.adm")
    File.write(root, source)
    session = AdamasV2::CompileSession.new(
      source_provider: AdamasV2::FileSourceProvider.new(
        project_root: project, workspace_id: "hosted-export", resolution_root_id: "project",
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

private def validate_export_with_replaced_node!(program : AdamasV2::ProjectScalarProgram, replacement : AdamasV2::ScalarNode, reference = program.export.not_nil!.reference)
  export = program.export.not_nil!
  body = program.resolve(reference)
  tree = body.tree
  nodes = tree.nodes
  nodes[replacement.ref.index.to_i] = replacement
  forged_tree = AdamasV2::ScalarTree.new(
    tree.revision, tree.arena_id, tree.root, tree.local_count, nodes, tree.local_types, tree.local_names,
    language_profile: tree.language_profile, export_kind: tree.export_kind,
    failure_type: tree.failure_type, allows_local_union: tree.allows_local_union?,
  )
  forged_bodies = program.reachable_bodies
  forged_bodies[reference] = AdamasV2::ProjectScalarFunctionBody.issue(
    body.candidate, body.origin, body.source_body_ref, forged_tree, body.parameters,
  )
  AdamasV2::ProjectScalarProgramValidator.validate!(
    program.source_origins, program.inventory, program.root_origin, program.main, program.root_statement_refs,
    forged_bodies, AdamasV2::ScalarCompileBudget.new, export: export)
end

describe "hosted borrowed byte source authority" do
  it "rejects swapped tags for an authored failure and a checked read" do
    source = File.read(File.join(__DIR__, "fixtures/hosted_borrowed_bytes/export.adm"))
    with_hosted_export_program(source) do |program|
      body = program.reachable_bodies.values.find!(&.candidate.fallible?)
      variants = body.tree.nodes.select(&.kind.failure_variant?)
      variants.size.should eq(2)
      variants.each do |variant|
        replacement = AdamasV2::ScalarNode.new(
          variant.ref, variant.kind, variant.span, 1 - variant.value.not_nil!, nil, nil, variant.children,
        )
        expect_raises(ArgumentError, "error variant differs from its exact source declaration") do
          validate_export_with_replaced_node!(program, replacement, body.candidate.reference)
        end
      end
    end
  end

  it "binds the public borrowed wrapper to the root even with a same-signature helper" do
    source = <<-ADAMAS
      enum ReadError
        Short
      end

      def head(bytes : BorrowedBytes, cursor : UInt64) : UInt32 fails ReadError
        try bytes.read_u16_be(bytes.start + ByteCount.new(cursor), ReadError::Short)
      end

      fun read_head(bytes : BorrowedBytes, cursor : UInt64) : UInt32
        _ = handle(head(bytes, cursor), on(ReadError::Short, 0x10000_u32))
        2_u32
      end
      ADAMAS

    with_hosted_export_program(source) do |program|
      plan = AdamasV2::ProjectScalarEmissionPlan.build(program)
      export = program.export.not_nil!
      entry = plan.callable_entries.find! { |callable| callable.reference == export.reference }
      helper = plan.callable_entries.find! { |callable| callable.reference != export.reference }
      entry.parameter_types.should eq(helper.parameter_types)
      entry.result_type.should eq(helper.result_type)

      signature = "define i32 @read_head(ptr %arg0_data, i64 %arg0_extent, i64 %arg1) {"
      ir = AdamasV2.hosted_export_ir_for_spec(plan)
      ir.should contain(signature)
      wrapper = ir.split(signature, 2).last
      wrapper.should contain("call i1 @.#{entry.symbol}(")
      wrapper.should_not contain("call i1 @.#{helper.symbol}(")
    end
  end

  it "lowers each allowed unit operation to checked unsigned arithmetic" do
    source = <<-ADAMAS
      enum ReadError
        Short
      end

      def head(bytes : BorrowedBytes, at : ByteOffset) : UInt32 fails ReadError
        try bytes.read_u16_be(at, ReadError::Short)
      end

      fun adamas_read_u16_be(bytes : BorrowedBytes, cursor : UInt64) : UInt32
        input = bytes
        start = input.start
        at = start + ByteCount.new(cursor)
        used = at - start
        available = input.size
        if used <= available and available - used >= ByteCount.new(2_u64)
          handle(head(input, at), on(ReadError::Short, 0x10000_u32))
        else
          0x10000_u32
        end
      end
      ADAMAS

    with_hosted_export_program(source) do |program|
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

    with_hosted_export_program(source) do |program|
      tree = program.resolve(program.export.not_nil!.reference).tree
      size = tree.nodes.find!(&.kind.borrowed_bytes_size?)
      replacement = AdamasV2::ScalarNode.new(
        size.ref, AdamasV2::ScalarNodeKind::BorrowedBytesStart, size.span, nil, nil, nil, size.children,
      )

      expect_raises(ArgumentError, "export intrinsic kind differs from its source form") do
        validate_export_with_replaced_node!(program, replacement)
      end
    end
  end
end

describe "hosted frame source authority" do
  it "binds the status constant and complete staged operands to their source" do
    source = <<-ADAMAS
      fun adamas_decode_frame(bytes : BorrowedBytes, output : FrameOutput) : FrameStatus
        frame_kind = 7_u32
        kind = 8_u32
        output.stage(frame_kind, 2_u32)
        FrameStatus::TruncatedPayload
      end
      ADAMAS

    with_hosted_export_program(source) do |program|
      tree = program.resolve(program.export.not_nil!.reference).tree
      status = tree.nodes.find!(&.kind.frame_status_literal?)
      forged_status = AdamasV2::ScalarNode.new(
        status.ref, status.kind, status.span, AdamasV2::HostedFrameStatus::Ok.value, nil, nil, status.children,
      )
      expect_raises(ArgumentError, "frame status differs from its exact source constant") do
        validate_export_with_replaced_node!(program, forged_status)
      end

      stage = tree.nodes.find!(&.kind.frame_stage_output?)
      frame_kind = tree.resolve(stage.children[1])
      suffix = AdamasV2::SourceSpan.new(tree.revision, frame_kind.span.start_byte + "frame_".bytesize, frame_kind.span.end_byte)
      kind_slot = tree.local_names.index("kind").not_nil!
      forged_operand = AdamasV2::ScalarNode.new(
        frame_kind.ref, frame_kind.kind, suffix, nil, kind_slot, "kind", [] of AdamasV2::NodeRef,
      )
      expect_raises(ArgumentError, "export intrinsic operands differ from its source call") do
        validate_export_with_replaced_node!(program, forged_operand)
      end
    end
  end
end
