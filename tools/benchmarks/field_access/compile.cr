require "json"
require "../../../src/adamas_v2"
require "../../../spec/support/native_instance_bridge"
require "../../../spec/support/native_instance_emission_observation"

FIELD_MODE = ENV["ADAMAS_FIELD_MODE"]? || "bump"
raise "unsupported field mode" unless {"bump", "update", "step"}.includes?(FIELD_MODE)

# Record the sealed symbol before the backend emits it.
class AdamasV2::SpecSupport::NativeInstanceEmissionObservation
  class_property leaf_symbol : String = ""

  def read_plan(plan : AdamasV2::ProjectNativeInstanceEmissionPlan) : Nil
    owner, method = case FIELD_MODE
                    when "update" then {"Counter", "advance"}
                    when "step"   then {"Counter", "step"}
                    else               {"ThreadCounter", "bump"}
                    end
    leaf = plan.method_irs.find! { |ir| ir.method.owner.qualified_name == owner && ir.method.name == method }
    klass = plan.class_for(leaf.method.owner)
    raise "unexpected class id" unless klass.class_id == 0
    layout = klass.layout
    offsets, size = FIELD_MODE == "step" ? {[4_u64, 8_u64], 12_u64} : {[4_u64], 8_u64}
    raise "unexpected object layout" unless layout.header_offset_bytes == 0 && layout.field_offsets_bytes == offsets && layout.size_bytes == size
    self.class.leaf_symbol = plan.method_symbol(leaf)
  end
end

class AdamasV2::LLVMNativeInstanceBackend
  private def run_tool!(name : String, arguments : Array(String)) : Nil
    previous_def
    # ProductCompiler removes its staging work directory after publishing.
    File.copy(arguments.last, ENV["ADAMAS_FIELD_OBJECT"]) if name == "llc"
  end
end

project, output, manifest = ARGV
configuration = AdamasV2::SpecSupport::NativeInstanceBridge.pinned_environment
session = AdamasV2::CompileSession.new(
  source_provider: AdamasV2::FileSourceProvider.new(project_root: project, workspace_id: "field-bench", resolution_root_id: "field-bench-root"),
  unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
  pinned_configuration: configuration,
  budget: AdamasV2::CompileSessionBudget.new(max_units: 8, max_require_edges: 16, max_dependency_depth: 4,
    max_file_bytes: 16_384_i64, max_aggregate_bytes: 65_536_i64, parse_budget: AdamasV2::ParseBudget.new(128, 20_000, 256)),
)
compiler = AdamasV2::ProductCompiler.new(session: session,
  native_compiler: AdamasV2::NativeSliceCompiler.new(manifest, configuration,
    instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership))
transform = ->(ir : String) do
  symbol = AdamasV2::SpecSupport::NativeInstanceEmissionObservation.leaf_symbol
  declaration = "define internal i32 @#{symbol}(ptr %receiver, i32 %argument) {"
  raise "leaf signature missing" unless ir.includes?(declaration)
  raise "main missing" unless ir.includes?("define i32 @main() {")
  if FIELD_MODE == "step"
    raise "expected stack allocation" unless ir.includes?("alloca i8, i64 12, align 8")
    raise "unexpected heap or collector" if ir.includes?("@malloc(") || ir.includes?("@free(") || ir.includes?("@GC_")
    body = ir.split(declaration, 2).last.split("\n}", 2).first
    unless body.includes?("icmp sgt i32") && body.includes?("@llvm.sadd.with.overflow.i32(") &&
           body.includes?("sub i32") && body.includes?("store i32")
      raise "expected conditional checked addition and wrapping subtraction"
    end
  elsif FIELD_MODE == "update"
    raise "expected stack allocation" unless ir.includes?("alloca i8, i64 8, align 8")
    raise "unexpected heap or collector" if ir.includes?("@malloc(") || ir.includes?("@free(") || ir.includes?("@GC_")
    body = ir.split(declaration, 2).last.split("\n}", 2).first
    raise "expected wrapping field update" unless body.includes?("add i32") && body.includes?("store i32")
  else
    raise "expected compact allocation" unless ir.includes?("call ptr @malloc(i64 8)")
  end
  raise "unexpected ownership operations" if ir.includes?("@adamas_arc_") || ir.includes?("@adamas_atomic_")
  # Export the exact emitted leaf. The runner renames main in the linked object.
  ir.sub(declaration, "define i32 @#{symbol}(ptr %receiver, i32 %argument) {")
    .gsub("@#{symbol}(", "@adamas_#{FIELD_MODE}(")
end
observation = AdamasV2::SpecSupport::NativeInstanceEmissionObservation.new(false, false, transform)
result = observation.capture do
  compiler.compile(root_path: File.join(project, "main.cr"), output_directory: output,
    target: AdamasV2::PinnedCrystalProfileLock::TARGET, mode: "release")
end
raise "product compilation failed: #{result.native_result.try(&.diagnostic).try(&.message)}" unless result.compiled?
puts AdamasV2::SpecSupport::NativeInstanceEmissionObservation.leaf_symbol
