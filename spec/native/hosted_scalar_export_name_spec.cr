require "../spec_helper"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

private def compile_scalar_export_name(project : String, source : String) : AdamasV2::NativeCompileResult
  entry = File.join(project, "main.adm")
  File.write(entry, source)
  snapshot = AdamasV2::CompileSession.new(
    source_provider: AdamasV2::FileSourceProvider.new(
      project_root: project,
      workspace_id: "scalar-export-name",
      resolution_root_id: "scalar-export-name-root",
    ),
    unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
    budget: AdamasV2::CompileSessionBudget.new(
      max_units: 1, max_require_edges: 1, max_dependency_depth: 1,
      max_file_bytes: 512_i64, max_aggregate_bytes: 512_i64,
      parse_budget: AdamasV2::ParseBudget.new(128, 256, 32),
    ),
    experimental_adamas: true,
  ).run(root_path: entry)
  snapshot.readiness.ready_for_semantic_phase?.should be_true, snapshot.diagnostics.first?.try(&.message)

  AdamasV2::NativeSliceCompiler.new(AdamasV2::SpecSupport.toolchain_manifest_path).compile(
    snapshot, File.join(project, "out"), AdamasV2::PinnedCrystalProfileLock::TARGET,
  )
end

describe "hosted scalar C export names" do
  {
    {"abs", "value : Int32", "value", "conflicts with a keyword or standard declaration in C11"},
    {"assert", "", "4", "expands to a macro in C11"},
    {"read", "", "4", "is already exported by macOS libSystem"},
    {"delete", "", "4", "conflicts with a keyword or standard declaration in C++17"},
    {"typeof", "", "4", "conflicts with a keyword or standard declaration in GNU C17"},
    {"typeof_unqual", "", "4", "conflicts with a keyword or standard declaration in C23"},
    {"requires", "", "4", "conflicts with a keyword or standard declaration in C++20"},
    {"char8_t", "", "4", "conflicts with a keyword or standard declaration in C++20"},
  }.each do |name, parameters, body, reason|
    it "refuses #{name} at the export name before publication" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("hosted-scalar-export-name") do |project|
        source = "fun #{name}(#{parameters}) : Int32; #{body}; end\n"
        result = compile_scalar_export_name(project, source)
        result.success?.should be_false
        result.export_paths.should be_nil
        diagnostic = result.diagnostic.not_nil!
        diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
        diagnostic.message.should eq("scalar C export name '#{name}' #{reason}")
        span = diagnostic.range.as(AdamasV2::SourceSpan)
        span.start_byte.should eq(4)
        span.end_byte.should eq(4 + name.bytesize)
        Dir.children(project).should eq(["main.adm"])
      end
    end
  end

  it "publishes the paired artifacts for a neutral name" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("hosted-scalar-export-name-neutral") do |project|
      result = compile_scalar_export_name(project, "fun adamas_hosted_name_control() : Int32; 4; end\n")
      result.success?.should be_true, result.diagnostic.try(&.message)
      paths = result.export_paths.not_nil!
      File.file?(paths[:object_path]).should be_true
      File.read(paths[:header_path]).should contain("int32_t adamas_hosted_name_control(void);")
      Dir.children(File.join(project, "out")).sort.should eq(["scalar_export.h", "scalar_export.o"])
    end
  end
end
