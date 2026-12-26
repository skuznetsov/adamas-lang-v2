require "../spec_helper"
require "../support/native_instance_bridge"

private def with_no_alloc_diagnostic_project(root_source : String, &)
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("no-alloc-diagnostic") do |project|
    root = File.join(project, "main.adm")
    File.write(root, root_source)
    snapshot = AdamasV2::CompileSession.new(
      source_provider: AdamasV2::FileSourceProvider.new(project_root: project, workspace_id: "diagnostic", resolution_root_id: "project"),
      unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
      budget: AdamasV2::CompileSessionBudget.new(
        max_units: 2, max_require_edges: 1, max_dependency_depth: 1,
        max_file_bytes: 8192_i64, max_aggregate_bytes: 16384_i64, parse_budget: AdamasV2::ParseBudget.new,
      ),
      experimental_adamas: true,
    ).run(root_path: root)
    snapshot.readiness.ready_for_semantic_phase?.should be_true, snapshot.diagnostics.first?.try(&.message)
    budget = AdamasV2::ProjectNominalIndexBudget.new(
      max_units: 2, max_nodes: 2048_i64, max_require_edges: 1_i64, max_events: 256_i64,
      max_unit_depth: 1, max_ast_depth: 64, max_total_source_bytes: 16384_i64,
    )
    sealed = AdamasV2::ProjectSourceOrigins.seal(snapshot, budget).as(AdamasV2::ProjectSourceOriginsSealed)
    yield sealed.origins, budget
  end
end

describe "no alloc diagnostic ownership" do
  it "retains the failing helper source when a reached helper cannot be proven" do
    with_no_alloc_diagnostic_project(<<-ADM) do |origins, _budget|
      def helper(x : Int32) : Int32
        unknown(x)
      end
      def entry(x : Int32) : Int32 no alloc
        helper(x)
      end
      entry(1)
      ADM
      inventory = AdamasV2::ProjectFunctionInventory.build(origins)
      result = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, origins.root_origin).lower
      unavailable = result.unavailable.not_nil!
      diagnostic = unavailable.diagnostic
      diagnostic.code.no_alloc_unproven?.should be_true, diagnostic.message
      diagnostic.message.should contain("entry -> helper")
      helper = inventory.candidates.find! { |candidate| candidate.name == "helper" }
      span = diagnostic.range.as(AdamasV2::SourceSpan)
      span.validate_for!(helper.origin.revision)
      String.new(helper.origin.revision.bytes[span.start_byte.to_i...span.end_byte.to_i]).should eq("unknown(x)")
      unavailable.caller_origin.same?(helper.origin).should be_true
    end
  end

  it "reports budget exhaustion during contract checking as a graph refusal" do
    with_no_alloc_diagnostic_project(<<-ADM) do |origins, source_budget|
      def dispatch(x : ::Int32) : ::Int32
        x
      end
      def checked(x : Int32) : Int32 no alloc
        x
      end
      dispatch(1)
      ADM
      probe_budget = AdamasV2::ScalarCompileBudget.new
      profile = AdamasV2::ProjectNativeCallGraphShapeProbe.build(origins, probe_budget)
      profile.selected_for_root?(origins.root_origin).should be_true
      profile.no_alloc_count.should eq(1)
      budget = AdamasV2::ScalarCompileBudget.new
      root_span = origins.root_origin.tree.resolve(origins.root_origin.tree.root).span
      budget.consume!(root_span, AdamasV2::ScalarCompileBudget::MAX_ITEMS - probe_budget.used)
      graph = AdamasV2::ProjectNativeCallGraphBuilder.build(origins, source_budget, budget)
      graph.should be_a(AdamasV2::ProjectNativeCallGraphRefused)
      diagnostic = graph.as(AdamasV2::ProjectNativeCallGraphRefused).diagnostic
      diagnostic.code.budget_exceeded?.should be_true, diagnostic.message
      diagnostic.range.as(AdamasV2::SourceSpan).validate_for!(origins.root_origin.revision)
    end
  end
end
