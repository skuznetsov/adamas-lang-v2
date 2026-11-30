require "spec"
require "../../src/adamas_v2"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

private HOSTED_SCALAR_EXPORT_FIXTURE  = File.expand_path("fixtures/hosted_scalar/export.adm", __DIR__)
private HOSTED_SCALAR_EXPORT_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private HOSTED_SCALAR_EXPORT_TARGET   = AdamasV2::PinnedCrystalProfileLock::TARGET

private def hosted_scalar_export_session(project_root : String, experimental_adamas : Bool) : AdamasV2::CompileSession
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
    experimental_adamas: experimental_adamas,
  )
end

private def compile_hosted_scalar_export(
  project : String,
  filename : String,
  source : String,
  experimental_adamas : Bool = true,
) : AdamasV2::ProductCompileResult
  root = File.join(project, filename)
  File.write(root, source)

  result = AdamasV2::ProductCompiler.new(
    session: hosted_scalar_export_session(project, experimental_adamas),
    native_compiler: AdamasV2::NativeSliceCompiler.new(HOSTED_SCALAR_EXPORT_MANIFEST),
  ).compile(
    root_path: root,
    output_directory: File.join(project, "native-output"),
    target: HOSTED_SCALAR_EXPORT_TARGET,
    mode: "debug",
  )

  result.compiled?.should be_false
  Dir.children(project).sort.should eq([filename])
  result
end

describe "hosted scalar export refusal" do
  it "requires opting into the Adamas root profile" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("hosted-scalar-export-refusal") do |project|
      result = compile_hosted_scalar_export(project, "main.adm", File.read(HOSTED_SCALAR_EXPORT_FIXTURE), false)
      result.native_result.should be_nil
      result.snapshot.readiness.should eq(AdamasV2::CompileReadiness::NotReady)
    end
  end

  it "keeps root fun outside the Crystal profile even when the Adamas switch is on" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("hosted-scalar-export-crystal") do |project|
      source = File.read(HOSTED_SCALAR_EXPORT_FIXTURE)
      result = compile_hosted_scalar_export(project, "main.cr", source)
      result.native_result.should be_nil
      result.snapshot.parses[result.snapshot.sources.root].status.should eq(AdamasV2::ParseStatus::Unsupported)

      diagnostic = result.snapshot.diagnostics.first
      diagnostic.phase.should eq(AdamasV2::CompileDiagnosticPhase::Parse)
      diagnostic.code.should eq(AdamasV2::CompileDiagnosticCode::ParseFailure)
      span = diagnostic.range.as(AdamasV2::SourceSpan)
      fun_start = source.index("fun adamas_checked_add").not_nil!.to_i64
      span.start_byte.should eq(fun_start)
      span.end_byte.should eq(fun_start + 3)
    end
  end

  {
    "Bool parameter"       => {"fun flag(value : Bool) : Int32; 1; end", "requires Int32 parameters and result"},
    "Bool result"          => {"fun flag() : Bool; true; end", "requires Int32 parameters and result"},
    "pointer parameter"    => {"fun read(value : Pointer(UInt8)) : Int32; 1; end", "requires Int32 parameters and result"},
    "second export"        => {"fun first() : Int32; 1; end\nfun second() : Int32; 2; end", "requires exactly one root fun"},
    "top-level expression" => {"fun value() : Int32; 1; end\nvalue()", "admits only the export and scalar def helpers"},
    "reserved main"        => {"fun main() : Int32; 1; end", "distinct from main"},
    "reserved prefix"      => {"fun _name() : Int32; 1; end", "starting with a letter"},
  }.each do |label, (source, message)|
    it "refuses a #{label} without publishing either artifact" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("hosted-scalar-export-invalid") do |project|
        result = compile_hosted_scalar_export(project, "main.adm", source)
        result.snapshot.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
        diagnostic = result.native_result.not_nil!.diagnostic.not_nil!
        diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
        diagnostic.message.should contain(message)
        diagnostic.range.should be_a(AdamasV2::SourceSpan)
      end
    end
  end
end
