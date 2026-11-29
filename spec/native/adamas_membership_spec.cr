require "../spec_helper"
require "../support/native_instance_bridge"

module AdamasV2
  def self.membership_project_ir_for_spec(plan : ProjectScalarEmissionPlan) : String
    ScalarLLVMEmitter.new(plan.program.main, false, project_program: plan.program, project_emission_plan: plan).emit
  end
end

private def with_adamas_membership_project(source : String, &)
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-membership") do |project|
    root = File.join(project, "main.adm")
    File.write(root, source)
    session = AdamasV2::CompileSession.new(
      source_provider: AdamasV2::FileSourceProvider.new(
        project_root: project, workspace_id: "adamas-membership", resolution_root_id: "project",
      ),
      unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
      budget: AdamasV2::CompileSessionBudget.new(
        max_units: 8, max_require_edges: 16, max_dependency_depth: 4,
        max_file_bytes: 65_536_i64, max_aggregate_bytes: 65_536_i64,
        parse_budget: AdamasV2::ParseBudget.new,
      ),
      experimental_adamas: true,
    )
    yield session.run(root_path: root)
  end
end

private def lower_adamas_membership(source : String) : AdamasV2::ScalarLoweringResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("adamas-membership-native", "mem://adamas-membership-native", "root"),
    source.to_slice,
  )
  parsed = AdamasV2::Parser.new(revision, language_profile: AdamasV2::SourceLanguageProfile::ExperimentalAdamas).parse
  parsed.status.complete?.should be_true, parsed.issue.try(&.message)
  AdamasV2::ScalarLowerer.new(revision).lower(parsed.tree.not_nil!)
end

describe "Adamas membership scalar lowering" do
  it "lowers a negated literal-list membership predicate" do
    lowered = lower_adamas_membership("1 not in [1, 2]")
    lowered.success?.should be_true, lowered.diagnostic.try(&.message)
    tree = lowered.tree.not_nil!
    tree.result_type.bool?.should be_true
  end

  it "rejects a Bool value at the left operand before LLVM emission" do
    ["true in [1]", "true not in [1]"].each do |source|
      result = lower_adamas_membership(source)
      result.tree.should be_nil
      diagnostic = result.diagnostic.not_nil!
      diagnostic.code.invalid_type?.should be_true
      diagnostic.range.not_nil!.start_byte.should eq(0)
      diagnostic.range.not_nil!.end_byte.should eq(4)
    end
  end

  it "authenticates signed literals, list separators, and the mode in scalar IR" do
    source = "-2147483648 in [ # first\n  -2147483648,\n  0x7fff_ffff, # last\n]\n"
    lowered = lower_adamas_membership(source)
    lowered.success?.should be_true, lowered.diagnostic.try(&.message)
    tree = lowered.tree.not_nil!
    nodes = tree.nodes
    membership = nodes.find!(&.kind.in_int32_list?)
    nodes[membership.ref.index.to_i32] = AdamasV2::ScalarNode.new(
      membership.ref, AdamasV2::ScalarNodeKind::InHalfOpenRange, membership.span, nil, nil, nil, membership.children,
    )
    expect_raises(ArgumentError, "scalar membership operands do not match the authored range or list") do
      AdamasV2::ScalarTree.new(tree.revision, tree.arena_id, tree.root, tree.local_count, nodes)
    end
  end

  it "rejects forged scalar membership polarity against the authored operator" do
    [
      {"1 in [1]", AdamasV2::ScalarNodeKind::NotInInt32List},
      {"1 not in [1]", AdamasV2::ScalarNodeKind::InInt32List},
      {"1 in (0...2)", AdamasV2::ScalarNodeKind::NotInHalfOpenRange},
      {"1 not in (0...2)", AdamasV2::ScalarNodeKind::InHalfOpenRange},
    ].each do |source, forged_kind|
      lowered = lower_adamas_membership(source)
      lowered.success?.should be_true, lowered.diagnostic.try(&.message)
      tree = lowered.tree.not_nil!
      nodes = tree.nodes
      membership = nodes.find!(&.kind.membership?)
      nodes[membership.ref.index.to_i32] = AdamasV2::ScalarNode.new(
        membership.ref, forged_kind, membership.span, nil, nil, nil, membership.children,
      )
      expect_raises(ArgumentError, "scalar membership operands do not match the authored range or list") do
        AdamasV2::ScalarTree.new(tree.revision, tree.arena_id, tree.root, tree.local_count, nodes)
      end
    end
  end

  it "publishes and emits one evaluation of a typed call for both polarities and forms" do
    [
      {"in", "(1...10)", AdamasV2::ScalarNodeKind::InHalfOpenRange, ["sge", "slt"], [1, 10], false},
      {"in", "[1, 3, 5]", AdamasV2::ScalarNodeKind::InInt32List, ["eq", "eq", "eq"], [1, 3, 5], false},
      {"not in", "(1...10)", AdamasV2::ScalarNodeKind::NotInHalfOpenRange, ["sge", "slt"], [1, 10], true},
      {"not in", "[1, 3, 5]", AdamasV2::ScalarNodeKind::NotInInt32List, ["eq", "eq", "eq"], [1, 3, 5], true},
    ].each do |operator, rhs, kind, predicates, constants, negated|
      source = <<-ADAMAS
        def answer() : Int32
          1
        end

        if answer() #{operator} #{rhs}
          true
        else
          false
        end
        ADAMAS

      with_adamas_membership_project(source) do |snapshot|
        snapshot.readiness.ready_for_semantic_phase?.should be_true, snapshot.diagnostics.first?.try(&.message)
        budget = AdamasV2::ProjectNominalIndexBudget.new(
          max_units: 8, max_nodes: 512_i64, max_require_edges: 16_i64, max_events: 128_i64,
          max_unit_depth: 4, max_ast_depth: 64, max_total_source_bytes: 65_536_i64,
        )
        origins = AdamasV2::ProjectSourceOrigins.seal(snapshot, budget).as(AdamasV2::ProjectSourceOriginsSealed).origins
        inventory = AdamasV2::ProjectFunctionInventory.build(origins)
        lowered = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, origins.root_origin).lower
        lowered.success?.should be_true, lowered.unavailable.try(&.diagnostic.message)
        plan = AdamasV2::ProjectScalarEmissionPlan.build(lowered.program.not_nil!)
        main = plan.program.main
        main.result_type.bool?.should be_true
        main.nodes.count(&.kind.function_call?).should eq(1)
        predicate = main.nodes.find! { |node| node.kind == kind }
        main.value_type(predicate.ref).bool?.should be_true
        operands = predicate.children.map { |ref| main.resolve(ref) }
        operands.first.kind.function_call?.should be_true
        operands.skip(1).map(&.value).should eq(constants)

        ir = AdamasV2.membership_project_ir_for_spec(plan)
        call_output = "%callout#{operands.first.ref.index}"
        ir.lines.count { |line| line.includes?(" = call i1 ") && line.includes?("ptr #{call_output})") }.should eq(1)
        load = ir.lines.find! { |line| line.includes?(" = load i32, ptr #{call_output},") }
        value = load.split(" = ").first.strip
        comparisons = ir.lines.select(&.includes?(" = icmp ")).map(&.strip)
        comparisons.map { |line| line.split(" = ", 2).last }.should eq(
          predicates.zip(constants).map { |operation, constant| "icmp #{operation} i32 #{value}, #{constant}" }
        )

        complements = ir.lines.select(&.includes?(" = xor i1 "))
        if negated
          complements.size.should eq(1)
          complements.first.should end_with(", true")
          final_membership_operation = ir.lines.rindex do |line|
            line.includes?(" = icmp ") || line.includes?(" = and i1 ") || line.includes?(" = or i1 ")
          end
          complement_index = ir.lines.index(complements.first).not_nil!
          complement_index.should be > final_membership_operation.not_nil!
        else
          complements.should be_empty
        end
      end
    end
  end
end
