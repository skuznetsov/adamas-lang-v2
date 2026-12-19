require "spec"
require "json"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"
require "../support/native_instance_bridge"

private MATRIX_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private MATRIX_TARGET   = AdamasV2::PinnedCrystalProfileLock::TARGET

private def with_matrix_product(source : String, extension : String = "adm", *, mode : String = "debug", helper : String? = nil, &) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-product-matrix") do |directory|
    root = File.join(directory, "main.#{extension}")
    output = File.join(directory, "product")
    File.write(root, source + "\n")
    File.write(File.join(directory, "helper.cr"), helper) if helper
    session = AdamasV2::CompileSession.new(
      source_provider: AdamasV2::FileSourceProvider.new(
        project_root: directory, workspace_id: "product-matrix", resolution_root_id: "matrix-root"
      ),
      unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
      experimental_adamas: extension == "adm",
      budget: AdamasV2::CompileSessionBudget.new(
        max_units: 5, max_require_edges: 4, max_dependency_depth: 4,
        max_file_bytes: 16_384_i64, max_aggregate_bytes: 65_536_i64,
        parse_budget: AdamasV2::ParseBudget.new
      )
    )
    native = AdamasV2::NativeSliceCompiler.new(MATRIX_MANIFEST)
    product = AdamasV2::ProductCompiler.new(session: session, native_compiler: native).compile(
      root_path: root, output_directory: output, target: MATRIX_TARGET, mode: mode
    )
    unless product.compiled?
      File.exists?(output).should be_false
      File.symlink?(output).should be_false
      Dir.glob(File.join(directory, ".product.adamas-native-*")).should be_empty
    end
    yield product, native, directory
  end
end

private def run_matrix_product(path : String, expected : String) : Nil
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  Process.run(path, output: stdout, error: stderr).success?.should be_true, stderr.to_s
  stdout.to_s.should eq(expected)
  stderr.to_s.should eq("")
end

private def check_matrix_value(source : String, expected : Int32, extension : String = "adm", *, mode : String = "debug", helper : String? = nil) : Nil
  with_matrix_product(source, extension, mode: mode, helper: helper) do |product, native, directory|
    product.snapshot.readiness.ready_for_semantic_phase?.should be_true, product.snapshot.diagnostics.first?.try(&.message)
    product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message)
    run_matrix_product(product.native_result.not_nil!.executable_path.not_nil!, "")
    # The product entry discards the value. Replay the same snapshot with the observing entry.
    harness = native.compile(product.snapshot, File.join(directory, "harness"), MATRIX_TARGET, mode, true)
    harness.success?.should be_true, harness.diagnostic.try(&.message)
    run_matrix_product(harness.executable_path.not_nil!, "VALUE #{expected}\n")
  end
end

describe "ProductCompiler local compound assignment" do
  {
    {"cr", "y = 2\ny += 1\ny", "y = 2\ny = y + 1\ny", 3},
    {"cr", "def change\n y = 2\n y -= 1\n y\nend\nchange()", "def change\n y = 1\n y\nend\nchange()", 1},
    {"adm", "y = 2\ny *= 3\ny", "y = 2\ny = y * 3\ny", 6},
  }.each do |extension, compound, control, expected|
    it "preserves the .#{extension} local update yielding #{expected}" do
      check_matrix_value(control, expected, extension)
      check_matrix_value(compound, expected, extension)
    end
  end

  it "executes a local update inside a hosted function through its C header" do
    source = "fun adamas_compound_probe() : Int32\n y = 2\n y *= 3\n y\nend"
    with_matrix_product(source) do |product, _, directory|
      product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message)
      paths = product.native_result.not_nil!.export_paths.not_nil!
      manifest = JSON.parse(File.read(MATRIX_MANIFEST))
      sdk = manifest["sdk"]
      host = File.join(directory, "host.c")
      File.write(host, <<-'HOST')
        #include <stdio.h>
        #include "scalar_export.h"
        int main(void) { printf("VALUE %d\n", adamas_compound_probe()); return 0; }
        HOST
      executable = File.join(directory, "host")
      arguments = manifest["link_arguments"].as_a.map(&.as_s.sub(/\A-fuse-ld=/, "--ld-path=")) +
                  ["-I", File.dirname(paths[:header_path]), host, paths[:object_path], "-o", executable]
      log = IO::Memory.new
      status = Process.run(manifest["tools"]["clang"]["path"].as_s, arguments,
        env: {"DEVELOPER_DIR" => sdk["developer_dir"].as_s, "SDKROOT" => sdk["path"].as_s},
        output: log, error: log)
      status.success?.should be_true, log.to_s
      run_matrix_product(executable, "VALUE 6\n")
    end
  end

  it "refuses nonlocal targets and unsupported operators without publication" do
    {"factory().depth += 1", "y = 8\ny //= 2\ny"}.each do |source|
      with_matrix_product(source, "cr") do |product|
        product.compiled?.should be_false
        if native = product.native_result
          native.diagnostic.not_nil!.code.invalid_scalar_tree?.should be_false
        else
          product.snapshot.diagnostics.should_not be_empty
        end
      end
    end
  end

  it "resolves an updating helper from a required source file" do
    check_matrix_value("require \"./helper\"\nchange()", 3, "cr",
      helper: "def change\n y = 2\n y += 1\n y\nend\n")
  end
end
