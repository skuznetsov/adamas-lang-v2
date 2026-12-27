require "spec"
require "json"
require "../../src/adamas_v2"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

private SCOPE_CLEANUP_FIXTURES = File.join(__DIR__, "fixtures/hosted_scope_cleanup")
private SCOPE_CLEANUP_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path

private def check_scope_cleanup(mode : String, extension : String, *, source : String? = nil, client : String? = nil, trap : Bool = false) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("hosted-scope-cleanup") do |directory|
    root = File.join(directory, "main.adm")
    output = File.join(directory, "product")
    File.write(root, source || File.read(File.join(SCOPE_CLEANUP_FIXTURES, "hosted_scope_cleanup.adm")))
    witness = File.join(directory, "witness.c")
    File.write(witness, client || File.read(File.join(SCOPE_CLEANUP_FIXTURES, "witness.c")))
    session = AdamasV2::CompileSession.new(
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
    product = AdamasV2::ProductCompiler.new(
      session: session, native_compiler: AdamasV2::NativeSliceCompiler.new(SCOPE_CLEANUP_MANIFEST),
    ).compile(root_path: root, output_directory: output, target: AdamasV2::PinnedCrystalProfileLock::TARGET, mode: mode)
    product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message) ||
                                      product.snapshot.diagnostics.first?.try(&.message)
    paths = product.native_result.not_nil!.export_paths.not_nil!
    manifest = JSON.parse(File.read(SCOPE_CLEANUP_MANIFEST))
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

describe "hosted native scope cleanup" do
  {"debug", "release"}.each do |mode|
    {"c", "cpp"}.each do |extension|
      it "runs the generated header and object from #{extension} in #{mode}" do
        check_scope_cleanup(mode, extension)
      end
    end

    it "preserves a direct unsigned C result through cleanup in #{mode}" do
      source = <<-ADM
        def release(n : UInt64) : Int32
          requires(n > 0_u64)
          0
        end

        fun forward(n : UInt64) : UInt64 no alloc no raise
          defer(release(n))
          return n
        end
        ADM
      client = <<-C
        #include "scalar_export.h"
        int main(void) {
          return forward(UINT64_MAX) != UINT64_MAX;
        }
        C
      check_scope_cleanup(mode, "c", source: source, client: client)
    end

    # A failed read used to return straight from the byte emitter. Compare
    # identical short inputs with and without a deliberately trapping cleanup.
    {
      {"hosted_borrowed_bytes/export.adm", "def read_u16_be", "adamas_read_u16_be(b, 1, 0)"},
      {"hosted_native_frame/frame.adm", "def read_header", "struct decoded_frame out;\n  adamas_decode_frame(b, 1, &out)"},
    }.each do |fixture, entry, call|
      it "runs cleanup on short input in #{fixture} in #{mode}" do
        source = File.read(File.join(__DIR__, "fixtures", fixture))
        client = <<-C
          #include "scalar_export.h"
          #include <sys/resource.h>
          int main(void) {
            const struct rlimit limit = {0, 0};
            if (setrlimit(RLIMIT_CORE, &limit) != 0) return 2;
            const uint8_t b[1] = {0};
            #{call};
            return 0;
          }
          C
        check_scope_cleanup(mode, "c", source: source, client: client)
        signature = source.lines.find(&.starts_with?(entry)).not_nil!
        source = source.sub(signature, <<-ADM)
          def release(n : Int32) : Int32
            requires(n > 0)
            n
          end

          #{signature}
            defer(release(0))
          ADM
        check_scope_cleanup(mode, "c", source: source, client: client, trap: true)
      end
    end
  end
end
