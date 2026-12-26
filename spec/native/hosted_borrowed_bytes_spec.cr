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

private HOSTED_FRAME_FIXTURES = File.join(__DIR__, "fixtures/hosted_native_frame")

private def with_frame_header_body(&) : Nil
  with_hosted_export_program(File.read(File.join(HOSTED_FRAME_FIXTURES, "frame.adm"))) do |program|
    body = program.reachable_bodies.values.find! { |candidate| candidate.tree.nodes.any?(&.kind.take_u16_be?) }
    yield program, body
  end
end

private def replaced_scalar_node(node : AdamasV2::ScalarNode, *, kind = node.kind, slot = node.local_slot, name = node.name, children = node.children, span = node.span) : AdamasV2::ScalarNode
  AdamasV2::ScalarNode.new(node.ref, kind, span, node.value, slot, name, children)
end

describe "hosted byte view with a remainder" do
  it "decodes the frame header without checked position arithmetic" do
    with_frame_header_body do |program, body|
      body.tree.nodes.count(&.kind.take_u16_be?).should eq(2)
      ir = AdamasV2.borrowed_byte_ir_for_spec(program)
      ir.scan("bytes.take.").should_not be_empty
      ir.should_not match(/ call .*with\.overflow/)
    end
    with_hosted_export_program(File.read(File.join(HOSTED_FRAME_FIXTURES, "overflow_after_stage.adm"))) do |program|
      AdamasV2.borrowed_byte_ir_for_spec(program).should match(/ call .*with\.overflow/)
    end
  end

  it "rejects a tree that reads a view after its take" do
    with_frame_header_body do |program, body|
      nodes = body.tree.nodes
      size = nodes.find!(&.kind.borrowed_bytes_size?)
      read = body.tree.resolve(size.children.first)
      first_view = body.tree.resolve(nodes.find!(&.kind.take_u16_be?).children.first)
      forged = replaced_scalar_node(read, slot: first_view.local_slot, name: first_view.name)
      expect_raises(ArgumentError) { validate_export_with_replaced_node!(program, forged, body.candidate.reference) }
    end
  end

  # Each remainder name starts with a view name, so a forged read of that view
  # still matches its source bytes and only the take order can reject it.
  it "rejects a tree that reads either name of the input after the first take" do
    source = <<-ADM
      enum ReadError
        Short
      end

      def join(bytes : BorrowedBytes, copy : BorrowedBytes) : UInt32 fails ReadError
        first, bytes_rest = try bytes.take_u16_be(ReadError::Short)
        second, copy_rest = try bytes_rest.take_u16_be(ReadError::Short)
        if copy_rest.size == ByteCount.new(0_u64)
          first
        else
          second
        end
      end

      fun join_words(bytes : BorrowedBytes) : UInt32
        handle(join(bytes, bytes), on(ReadError::Short, 0x10001_u32))
      end
      ADM
    with_hosted_export_program(source) do |program|
      body = program.reachable_bodies.values.find! { |candidate| candidate.tree.nodes.any?(&.kind.take_u16_be?) }
      names = body.tree.local_names
      size = body.tree.nodes.find!(&.kind.borrowed_bytes_size?)
      read = body.tree.resolve(size.children.first)
      read.name.should eq("copy_rest")
      validate_export_with_replaced_node!(program, replaced_scalar_node(read), body.candidate.reference)

      span = AdamasV2::SourceSpan.new(body.tree.revision, read.span.start_byte, read.span.start_byte + "copy".bytesize)
      forged = replaced_scalar_node(read, slot: names.index!("copy"), name: "copy", span: span)
      expect_raises(ArgumentError, "a view cannot be read after its take") do
        validate_export_with_replaced_node!(program, forged, body.candidate.reference)
      end

      last = body.tree.nodes.select(&.kind.take_u16_be?).max_by(&.span.start_byte)
      receiver = body.tree.resolve(last.children.first)
      span = AdamasV2::SourceSpan.new(body.tree.revision, receiver.span.start_byte, receiver.span.start_byte + "bytes".bytesize)
      forged = replaced_scalar_node(receiver, slot: names.index!("bytes"), name: "bytes", span: span)
      expect_raises(ArgumentError, "a view can be taken only once") do
        validate_export_with_replaced_node!(program, forged, body.candidate.reference)
      end
    end
  end

  it "rejects a take in a loop that changes the name of its remainder" do
    source = <<-ADM
      enum ReadError
        Short
      end

      def last(bytes : BorrowedBytes) : UInt32 fails ReadError
        word, rest = try bytes.take_u16_be(ReadError::Short)
        _, rest_tail = try rest.take_u16_be(ReadError::Short)
        while rest_tail.size > ByteCount.new(0_u64)
          word, rest_tail = try rest_tail.take_u16_be(ReadError::Short)
        end
        word
      end

      fun last_word(bytes : BorrowedBytes) : UInt32
        handle(last(bytes), on(ReadError::Short, 0x10001_u32))
      end
      ADM
    with_hosted_export_program(source) do |program|
      ir = AdamasV2.borrowed_byte_ir_for_spec(program)
      # Only the take of the input can meet a null pointer.
      ir.scan(/icmp eq ptr %\S+, null/).size.should eq(1)
      ir.scan("bytes.take.").size.should be > 3

      body = program.reachable_bodies.values.find! { |candidate| candidate.tree.nodes.any?(&.kind.take_u16_be?) }
      names = body.tree.local_names
      take = body.tree.nodes.select(&.kind.take_u16_be?).max_by(&.span.start_byte)
      take.local_slot.should eq(names.index!("rest_tail"))
      validate_export_with_replaced_node!(program, replaced_scalar_node(take), body.candidate.reference)

      forged = replaced_scalar_node(take, slot: names.index!("rest"), name: "rest")
      expect_raises(ArgumentError, "a take in a loop must keep its name") do
        validate_export_with_replaced_node!(program, forged, body.candidate.reference)
      end
      receiver = body.tree.resolve(take.children.first)
      span = AdamasV2::SourceSpan.new(body.tree.revision, receiver.span.start_byte, receiver.span.start_byte + "rest".bytesize)
      forged = replaced_scalar_node(receiver, slot: names.index!("rest"), name: "rest", span: span)
      expect_raises(ArgumentError, "a take in a loop must keep its name") do
        validate_export_with_replaced_node!(program, forged, body.candidate.reference)
      end
      statement = body.tree.nodes.find!(&.kind.while?)
      condition = body.tree.resolve(statement.children.first)
      forged = replaced_scalar_node(statement, children: [statement.children.last, condition.ref])
      expect_raises(ArgumentError) { validate_export_with_replaced_node!(program, forged, body.candidate.reference) }
    end
  end

  it "rejects a take whose targets differ from the source" do
    with_frame_header_body do |program, body|
      nodes = body.tree.nodes
      takes = nodes.select(&.kind.take_u16_be?)
      takes.size.should eq(2)
      statement = nodes.find! { |node| node.kind.assign? && node.children.first == takes.first.ref }
      {
        replaced_scalar_node(takes.last, slot: nil, name: nil),
        replaced_scalar_node(takes.first, slot: takes.last.local_slot, name: takes.last.name),
        replaced_scalar_node(statement, kind: AdamasV2::ScalarNodeKind::DiscardAssign, slot: nil, name: nil),
        replaced_scalar_node(takes.last, children: takes.first.children),
      }.each do |forged|
        expect_raises(ArgumentError) { validate_export_with_replaced_node!(program, forged, body.candidate.reference) }
      end
      validate_export_with_replaced_node!(program, replaced_scalar_node(takes.last), body.candidate.reference)
    end
  end
end
