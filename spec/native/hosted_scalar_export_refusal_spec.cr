require "spec"
require "../../src/adamas_v2"
require "../support/native_instance_bridge"

private HOSTED_SCALAR_EXPORT_FIXTURE = File.expand_path("fixtures/hosted_scalar/export.adm", __DIR__)
private HOSTED_SCALAR_EXPORT_MANIFEST = File.expand_path("../../tools/native/toolchain-manifest.json", __DIR__)
private HOSTED_SCALAR_EXPORT_TARGET   = AdamasV2::PinnedCrystalProfileLock::TARGET

private def hosted_scalar_export_session(project_root : String) : AdamasV2::CompileSession
  AdamasV2::CompileSession.new(
    source_provider: AdamasV2::FileSourceProvider.new(
      project_root: project_root,
      workspace_id: "hosted-scalar-export-refusal",
      resolution_root_id: "hosted-scalar-export-refusal-root",
    ),
    unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
    budget: AdamasV2::CompileSessionBudget.new(
      max_units: 4,
      max_require_edges: 4,
      max_dependency_depth: 1,
      max_file_bytes: 16_384_i64,
      max_aggregate_bytes: 32_768_i64,
      parse_budget: AdamasV2::ParseBudget.new(128, 20_000, 256),
    ),
    experimental_adamas: true,
  )
end

describe "hosted scalar export root fun refusal" do
  it "refuses the export keyword before creating native artifacts" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("hosted-scalar-export-refusal") do |project|
      root = File.join(project, "main.adm")
      output = File.join(project, "native-output")
      source = File.read(HOSTED_SCALAR_EXPORT_FIXTURE)
      File.write(root, source)

      result = AdamasV2::ProductCompiler.new(
        session: hosted_scalar_export_session(project),
        native_compiler: AdamasV2::NativeSliceCompiler.new(HOSTED_SCALAR_EXPORT_MANIFEST),
      ).compile(
        root_path: root,
        output_directory: output,
        target: HOSTED_SCALAR_EXPORT_TARGET,
        mode: "debug",
      )

      result.compiled?.should be_false
      result.native_result.should be_nil
      result.snapshot.readiness.should eq(AdamasV2::CompileReadiness::NotReady)
      result.snapshot.parses[result.snapshot.sources.root].status.should eq(AdamasV2::ParseStatus::Unsupported)
      result.snapshot.diagnostics.size.should eq(1)

      diagnostic = result.snapshot.diagnostics.first
      diagnostic.phase.should eq(AdamasV2::CompileDiagnosticPhase::Parse)
      diagnostic.code.should eq(AdamasV2::CompileDiagnosticCode::ParseFailure)
      diagnostic.message.should eq("keyword expression is outside the method expression slice")
      diagnostic.range.should be_a(AdamasV2::SourceSpan)
      span = diagnostic.range.as(AdamasV2::SourceSpan)
      fun_start = source.index("fun adamas_checked_add").not_nil!.to_i64
      span.start_byte.should eq(fun_start)
      span.end_byte.should eq(fun_start + 3)

      Dir.children(project).should eq(["main.adm"])
    end
  end
end
