require "../spec_helper"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

private def compile_scalar_export_name(project : String, source : String,
                                       manifest_path = AdamasV2::SpecSupport.toolchain_manifest_path) : AdamasV2::NativeCompileResult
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

  AdamasV2::NativeSliceCompiler.new(manifest_path).compile(
    snapshot, File.join(project, "out"), AdamasV2::PinnedCrystalProfileLock::TARGET,
  )
end

private def hosted_scalar_test_manifest(scratch : String, clang : String) : String
  manifest = JSON.parse(File.read(AdamasV2::SpecSupport.toolchain_manifest_path))
  clang_tool = manifest["tools"]["clang"].as_h
  clang_tool["path"] = JSON::Any.new(clang)
  clang_tool["sha256"] = JSON::Any.new(Digest::SHA256.hexdigest(File.read(clang)))
  manifest_dir = File.join(scratch, "tools", "native")
  oracle_dir = File.join(scratch, "tools", "oracle")
  FileUtils.mkdir_p(manifest_dir)
  FileUtils.mkdir_p(oracle_dir)
  File.copy(File.expand_path("../../tools/oracle/oracle-manifest.json", __DIR__), File.join(oracle_dir, "oracle-manifest.json"))
  manifest_path = File.join(manifest_dir, "toolchain-manifest.json")
  File.write(manifest_path, manifest.to_json)
  manifest_path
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

  it "reports the first dialect failure and drains later checks before removing staging" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("hosted-scalar-header-order") do |scratch|
      clang = File.join(scratch, "clang")
      File.write(clang, <<-'SH')
        #!/bin/sh
        if [ "$1" = "--version" ]; then
          echo 'clang version 22.1.8'
          exit 0
        fi

        wait_for_marker() {
          attempts=0
          until [ -f "$1" ]; do
            [ "$attempts" -lt 100 ] || exit 78
            /bin/sleep 0.05
            attempts=$((attempts + 1))
          done
        }

        for arg do
          case "$arg" in
            -std=*) dialect=${arg#-std=} ;;
            */scalar_export_header_check.c) probe=$arg ;;
          esac
        done
        /bin/cat >/dev/null
        case "$dialect" in
          c++23)
            printf '%s\n' 'scalar_export_name:1:1: error: scalar export name expands to a macro' >&2
            : > "$0.cxx23"
            exit 1 ;;
          c11)
            wait_for_marker "$0.cxx23"
            printf '%s\n' 'scalar_export_name:1:1: error: conflicting C11 declaration' >&2
            : > "$0.c11"
            exit 1 ;;
          c++20)
            wait_for_marker "$0.c11"
            /bin/sleep 0.2
            [ -f "$probe" ] || exit 79
            : > "$0.cxx20" ;;
        esac
        SH
      File.chmod(clang, 0o755)
      manifest_path = hosted_scalar_test_manifest(scratch, clang)

      project = File.join(scratch, "project")
      Dir.mkdir(project)
      result = compile_scalar_export_name(project, "fun adamas_hosted_name_control() : Int32; 4; end\n", manifest_path)
      result.success?.should be_false
      result.export_paths.should be_nil
      diagnostic = result.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax), diagnostic.message
      diagnostic.message.should eq("scalar C export name 'adamas_hosted_name_control' conflicts with a keyword or standard declaration in C11")
      File.file?("#{clang}.cxx20").should be_true
      Dir.children(project).should eq(["main.adm"])
    end
  end

  it "reports a backend failure when manifested Clang cannot execute a header probe" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("hosted-scalar-header-exec-failure") do |scratch|
      clang = File.join(scratch, "clang")
      File.write(clang, <<-'SH')
        #!/bin/sh
        if [ "$1" = "--version" ]; then
          echo 'clang version 22.1.8'
          /bin/chmod a-x "$0"
          exit 0
        fi
        exit 78
        SH
      File.chmod(clang, 0o755)
      manifest_path = hosted_scalar_test_manifest(scratch, clang)

      project = File.join(scratch, "project")
      Dir.mkdir(project)
      name = "adamas_hosted_name_exec_failure"
      result = compile_scalar_export_name(project, "fun #{name}() : Int32; 4; end\n", manifest_path)
      File.info(clang).permissions.to_i.should eq(0o644)
      result.success?.should be_false
      result.export_paths.should be_nil
      diagnostic = result.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::BackendFailure)
      diagnostic.message.should eq("cannot check scalar C export name '#{name}' with the manifested toolchain")
      span = diagnostic.range.as(AdamasV2::SourceSpan)
      span.start_byte.should eq(4)
      span.end_byte.should eq(4 + name.bytesize)
      Dir.children(project).should eq(["main.adm"])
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
