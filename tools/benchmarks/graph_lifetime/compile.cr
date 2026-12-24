require "../../../src/adamas_v2"
require "../../../spec/support/native_instance_bridge"

raise "usage: compile project output manifest elided|counted object_path [ir_path]" unless {5, 6}.includes?(ARGV.size)

GRAPH_LIFETIME_OBJECT = File.expand_path(ARGV[4])
GRAPH_LIFETIME_IR     = ARGV.size == 6 ? File.expand_path(ARGV[5]) : nil

class AdamasV2::LLVMNativeInstanceBackend
  private def run_tool!(name : String, arguments : Array(String)) : Nil
    if name == "llvm_as"
      if path = ::GRAPH_LIFETIME_IR
        File.copy(arguments.first, path)
      end
    end
    previous_def(name, arguments)
    File.copy(arguments.last, ::GRAPH_LIFETIME_OBJECT) if name == "llc"
  end
end

project, output, manifest, mode, _object_path = ARGV.first(5)
optimization = case mode
               when "elided"
                 AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership
               when "counted"
                 AdamasV2::NativeInstanceOptimizationMode::Direct
               else
                 raise "mode must be elided or counted"
               end
configuration = AdamasV2::SpecSupport::NativeInstanceBridge.pinned_environment
session = AdamasV2::CompileSession.new(
  source_provider: AdamasV2::FileSourceProvider.new(project_root: project, workspace_id: "graph-bench", resolution_root_id: "graph-bench-root"),
  unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
  pinned_configuration: configuration,
  budget: AdamasV2::CompileSessionBudget.new(max_units: 8, max_require_edges: 16, max_dependency_depth: 4,
    max_file_bytes: 16_384_i64, max_aggregate_bytes: 65_536_i64, parse_budget: AdamasV2::ParseBudget.new(128, 20_000, 256)),
)
compiler = AdamasV2::ProductCompiler.new(session: session,
  native_compiler: AdamasV2::NativeSliceCompiler.new(manifest, configuration, instance_optimization: optimization))
result = compiler.compile(root_path: File.join(project, "main.cr"), output_directory: output,
  target: AdamasV2::PinnedCrystalProfileLock::TARGET, mode: "release")
raise "product compilation failed: #{result.native_result.try(&.diagnostic).try(&.message)}" unless result.compiled?
executable = result.native_result.not_nil!.executable_path.not_nil!
raise "executable or llc object missing" unless File.file?(executable) && File.file?(GRAPH_LIFETIME_OBJECT)
raise "instance compilation fell back to the collector" unless Dir.children(File.join(output, "bundle")).sort == ["bin"]
puts executable
