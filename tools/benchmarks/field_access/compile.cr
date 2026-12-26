require "json"
require "../../../src/adamas_v2"
require "../../../spec/support/native_instance_bridge"
require "../../../spec/support/native_instance_emission_observation"

FIELD_MODE = ENV["ADAMAS_FIELD_MODE"]? || "bump"
raise "unsupported field mode" unless {"bump", "update", "step", "factory", "loops", "arrays"}.includes?(FIELD_MODE)

# Each loop, with the instructions that the emitted method must contain.
LOOP_BODIES = if FIELD_MODE == "arrays"
                {
                  "sum"    => {"icmp ult i32", "load i32"},
                  "follow" => {"icmp ult i32", "load i32"},
                  "tally"  => {"icmp ult i32", "store i32"},
                  "primes" => {"icmp ult i32", "store i32"},
                  "sort"   => {"icmp ult i32", "store i32"},
                }
              else
                {
                  "fibonacci" => {"add i32", "store i32"},
                  "gcd"       => {"sub i32", "icmp sgt i32"},
                  "rows"      => {"@llvm.sadd.with.overflow.i32(", "sub i32"},
                  "walk"      => {"@llvm.sadd.with.overflow.i32(", "store i32"},
                }
              end
# The class with the loops, its field offsets and its size.
LOOP_OWNER = FIELD_MODE == "arrays" ? {"Samples", [4_u64, 1028_u64], 2052_u64} : {"Pair", [4_u64, 8_u64], 12_u64}

# Record the sealed symbol before the backend emits it.
class AdamasV2::SpecSupport::NativeInstanceEmissionObservation
  class_property leaf_symbol : String = ""
  class_property method_symbols = {} of String => String

  def read_plan(plan : AdamasV2::ProjectNativeInstanceEmissionPlan) : Nil
    if FIELD_MODE == "factory"
      {"wrap" => "Holder", "item" => "Holder", "read" => "Node"}.each do |name, owner|
        ir = plan.method_irs.find! { |m| m.method.owner.qualified_name == owner && m.method.name == name }
        klass = plan.class_for(ir.method.owner)
        layout = klass.layout
        id, offsets, size = owner == "Holder" ? {1, [8_u64, 16_u64], 24_u64} : {0, [4_u64, 8_u64], 16_u64}
        unless klass.class_id == id && layout.header_offset_bytes == 0 &&
               layout.field_offsets_bytes == offsets && layout.size_bytes == size && layout.alignment_bytes == 8
          raise "unexpected #{owner} object layout"
        end
        self.class.method_symbols[name] = plan.method_symbol(ir)
      end
      return
    end
    if {"loops", "arrays"}.includes?(FIELD_MODE)
      owner, offsets, size = LOOP_OWNER
      LOOP_BODIES.each_key do |name|
        ir = plan.method_irs.find! { |m| m.method.owner.qualified_name == owner && m.method.name == name }
        klass = plan.class_for(ir.method.owner)
        layout = klass.layout
        unless klass.class_id == 0 && layout.header_offset_bytes == 0 && layout.field_offsets_bytes == offsets && layout.size_bytes == size
          raise "unexpected #{owner} object layout"
        end
        self.class.method_symbols[name] = plan.method_symbol(ir)
      end
      return
    end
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

# Leave both constructors and the runtime selection in the emitted method.
# Only change linkage and names for the common C caller.
private def export_factory(ir : String) : String
  symbols = AdamasV2::SpecSupport::NativeInstanceEmissionObservation.method_symbols
  raise "unexpected heap or ownership operations" if ir.matches?(/@(GC_|malloc\(|free\(|adamas_arc_|adamas_atomic_)|atomicrmw/)
  raise "missing caller storage" unless ir.includes?("alloca i8, i64 24, align 8")
  signatures = {
    "wrap" => {"ptr", "ptr %receiver, ptr %argument, ptr %argument_2, i32 %argument_3, ptr %result_storage, ptr %result_storage_1"},
    "item" => {"ptr", "ptr %receiver, i32 %argument"},
    "read" => {"i32", "ptr %receiver, i32 %argument"},
  }
  signatures.each do |name, (result, args)|
    symbol = symbols[name]
    declaration = "define internal #{result} @#{symbol}(#{args}) {"
    raise "missing factory benchmark method #{name}" unless ir.includes?(declaration)
    body = ir.split(declaration, 2).last.split("\n}", 2).first
    case name
    when "wrap"
      raise "missing runtime choice" unless body.includes?("icmp sgt i32 %argument_3, 0") && body.includes?("select i1")
    when "item"
      raise "missing link read" unless body.includes?("load ptr")
    when "read"
      raise "missing checked read" unless body.includes?("@llvm.sadd.with.overflow.i32(")
    end
    ir = ir.sub(declaration, "define #{result} @#{symbol}(#{args}) {").gsub("@#{symbol}(", "@adamas_#{name}(")
  end
  ir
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

private def export_leaf(ir : String) : String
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

private def export_loops(ir : String) : String
  raise "unexpected heap or ownership operations" if ir.matches?(/@(GC_|malloc\(|free\(|adamas_arc_|adamas_atomic_)|atomicrmw/)
  raise "expected stack allocation" unless ir.includes?("alloca i8, i64 #{LOOP_OWNER[2]}, align 8")
  LOOP_BODIES.each do |name, instructions|
    symbol = AdamasV2::SpecSupport::NativeInstanceEmissionObservation.method_symbols[name]
    declaration = "define internal i32 @#{symbol}(ptr %receiver, i32 %argument) {"
    raise "missing loop method #{name}" unless ir.includes?(declaration)
    body = ir.split(declaration, 2).last.split("\n}", 2).first
    unless body.matches?(/br label %(field_loop_\d+)_head\n\1_end:/) && instructions.all? { |instruction| body.includes?(instruction) }
      raise "expected a loop in #{name}"
    end
    ir = ir.sub(declaration, "define i32 @#{symbol}(ptr %receiver, i32 %argument) {").gsub("@#{symbol}(", "@adamas_#{name}(")
  end
  ir
end

transform = ->(ir : String) do
  case FIELD_MODE
  when "factory"         then export_factory(ir)
  when "loops", "arrays" then export_loops(ir)
  else                        export_leaf(ir)
  end
end
observation = AdamasV2::SpecSupport::NativeInstanceEmissionObservation.new(false, false, transform)
result = observation.capture do
  compiler.compile(root_path: File.join(project, "main.cr"), output_directory: output,
    target: AdamasV2::PinnedCrystalProfileLock::TARGET, mode: "release")
end
raise "product compilation failed: #{result.native_result.try(&.diagnostic).try(&.message)}" unless result.compiled?
if {"factory", "loops", "arrays"}.includes?(FIELD_MODE)
  puts AdamasV2::SpecSupport::NativeInstanceEmissionObservation.method_symbols
else
  puts AdamasV2::SpecSupport::NativeInstanceEmissionObservation.leaf_symbol
end
