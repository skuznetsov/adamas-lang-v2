require "spec"
require "json"
require "../../src/adamas_v2"
require "./native_instance_bridge"
require "./toolchain_manifest"

module AdamasV2::SpecSupport::HostedCleanup
  def self.session(directory : String) : AdamasV2::CompileSession
    AdamasV2::CompileSession.new(
      source_provider: AdamasV2::FileSourceProvider.new(
        project_root: directory, workspace_id: "hosted-scope-cleanup", resolution_root_id: "project",
      ),
      unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
      experimental_adamas: true,
      budget: AdamasV2::CompileSessionBudget.new(
        max_units: 1, max_require_edges: 1, max_dependency_depth: 1,
        max_file_bytes: 16_384_i64, max_aggregate_bytes: 16_384_i64,
        parse_budget: AdamasV2::ParseBudget.new,
      ),
    )
  end

  def self.check(mode : String, extension : String, source : String, client : String, *, trap : Bool = false, descriptor : Bool = false) : Nil
    manifest_path = AdamasV2::SpecSupport.toolchain_manifest_path
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("hosted-scope-cleanup") do |directory|
      root = File.join(directory, "main.adm")
      output = File.join(directory, "product")
      File.write(root, source)
      witness = File.join(directory, "witness.c")
      File.write(witness, client)
      product = AdamasV2::ProductCompiler.new(
        session: session(directory), native_compiler: AdamasV2::NativeSliceCompiler.new(manifest_path),
      ).compile(root_path: root, output_directory: output, target: AdamasV2::PinnedCrystalProfileLock::TARGET, mode: mode)
      product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message) ||
                                        product.snapshot.diagnostics.first?.try(&.message)
      paths = product.native_result.not_nil!.export_paths.not_nil!
      manifest = JSON.parse(File.read(manifest_path))
      if descriptor
        File.read(paths[:header_path]).should contain("exclusive descriptor slot")
        nm = File.join(File.dirname(manifest["tools"]["clang"]["path"].as_s), "llvm-nm")
        symbols = IO::Memory.new
        Process.run(nm, ["-u", "-j", paths[:object_path]], output: symbols).success?.should be_true
        symbols.to_s.lines.map(&.strip).sort.should eq(%w(___error _close _read))
      end
      sdk = manifest["sdk"]
      executable = File.join(directory, "witness-#{extension}")
      language = extension == "cpp" ? ["-std=c++17", "-x", "c++"] : ["-std=c11", "-x", "c"]
      arguments = manifest["link_arguments"].as_a.map(&.as_s.sub(/\A-fuse-ld=/, "--ld-path=")) +
                  language + ["-Wall", "-Wextra", "-Werror", "-I", File.dirname(paths[:header_path]),
                              witness, "-x", "none",
                              paths[:object_path], "-o", executable]
      log = IO::Memory.new
      status = Process.run(manifest["tools"]["clang"]["path"].as_s, arguments,
        env: {"DEVELOPER_DIR" => sdk["developer_dir"].as_s, "SDKROOT" => sdk["path"].as_s},
        output: log, error: log)
      status.success?.should be_true, log.to_s
      log = IO::Memory.new
      status = Process.run(executable, output: log, error: log)
      if trap
        status.exit_signal?.should eq(Signal::TRAP), log.to_s
      else
        status.success?.should be_true, "witness exited #{status}: #{log}"
      end
      log.to_s.should eq("")
    end
  end
end
