require "../support/native_instance_arc_product"
require "../support/native_instance_program"

private alias ForwardedProduct = AdamasV2::SpecSupport::ArcProduct
private alias ForwardedBridge = AdamasV2::SpecSupport::NativeInstanceBridge
private alias ForwardedMode = AdamasV2::NativeInstanceOptimizationMode
private FORWARDED_PROFILE = "bdwgc-8.2.12-hybrid-stack-v1"
private FORWARDED_PROJECT = File.join(__DIR__, "fixtures", "instance-stack-forwarded-arguments")
private FORWARDED_OUTPUT  = "21\n33\n144\n15\n63\n31\n-6\n-4\n-2\n21\n10\n50\n"
# The objects of each method, in the order of their creation.
private FORWARDED_SITES = {
  "triple" => [12], "nested" => [12], "both" => [12], "last" => [12], "through" => [12, 16],
  "limited" => [12, 12, 16], "grow" => [12, 16],
}

private def check_forwarded_ir(ir : String) : Nil
  {"@GC_", "@malloc(", "@free(", "@adamas_arc_", "@adamas_atomic_", "atomicrmw", "@instance_roots", "%result_root"}.each do |forbidden|
    ir.should_not contain(forbidden)
  end
end

describe "ProductCompiler parameters forwarded to nested scalar calls" do
  it "matches Crystal without a collector" do
    ForwardedBridge.with_scratch("stack-forwarded-arguments") do |scratch|
      manifest = ForwardedProduct.arc_manifest(scratch, FORWARDED_PROFILE)
      oracle = ForwardedBridge.run_pinned(FORWARDED_PROJECT)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq(FORWARDED_OUTPUT)
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        inspect = ->(optimized : String) { check_forwarded_ir(optimized) }
        ir = ForwardedProduct.arc_compile(FORWARDED_PROJECT, output, manifest, mode, ForwardedMode::ElideLocalOwnership,
          inspect_optimized: mode == "release" ? inspect : nil)
        check_forwarded_ir(ir)
        methods, main = ir.split("define i32 @main() {", 2)
        main.scan(/ = alloca i8, i64 (\d+), align 8/).map(&.[1].to_i).sort.should eq([12, 12, 16, 16])
        methods.scan(/ = alloca i8, i64 (\d+), align 8/).map(&.[1].to_i).sort
          .should eq(FORWARDED_SITES.reject("grow").values.flatten.sort)
        result = ForwardedProduct.arc_run(output)
        result[:code].should eq(0), "#{mode}: #{result[:stderr]}"
        result[:stdout].should eq(FORWARDED_OUTPUT)
        result[:stderr].should be_empty
      end
    end
  end

  it "matches Crystal with the collector in every optimization mode" do
    ForwardedBridge.with_scratch("collector-forwarded-arguments") do |scratch|
      # Without an allocating call, a method needs none of its objects.
      scalars = FORWARDED_SITES.reject("triple", "both")
      graphs = scalars.reject("through", "limited")
      cases = [
        {"scanned-instance-v1", ForwardedMode::Direct, FORWARDED_SITES},
        {"scanned-instance-v1", ForwardedMode::EmptySchedule, FORWARDED_SITES},
        {"scanned-instance-v1", ForwardedMode::ForwardLocalFields, FORWARDED_SITES},
        {"scanned-instance-v1", ForwardedMode::ElideLocalStores, FORWARDED_SITES},
        {"scanned-instance-v1", ForwardedMode::ScalarReplaceLocalFields, FORWARDED_SITES},
        {"virtual-scalar-locals-v1", ForwardedMode::ScalarReplaceLocalFields, scalars},
        {"virtual-graph-locals-v1", ForwardedMode::ScalarReplaceLocalFields, graphs},
        {"partial-graph-locals-v1", ForwardedMode::ScalarReplaceLocalFields, graphs},
      ]
      cases.each do |profile, optimization, sites|
        manifest = ForwardedProduct.arc_manifest(scratch, "bdwgc-8.2.12-#{profile}")
        %w(debug release).each do |mode|
          label = "#{mode}-#{profile}-#{optimization}"
          output = File.join(scratch, label)
          ir = ForwardedProduct.arc_compile(FORWARDED_PROJECT, output, manifest, mode, optimization, collector: true)
          methods = ir.split("define i32 @main() {", 2).first
          methods.scan(/call ptr @GC_malloc\(i64 (\d+)\)/).map(&.[1].to_i).sort.should eq(sites.values.flatten.sort), label
          result = ForwardedProduct.arc_run(output)
          result[:code].should eq(0), "#{label}: #{result[:stderr]}"
          result[:stdout].should eq(FORWARDED_OUTPUT), label
        end
      end
    end
  end

  it "refuses other names and positions for a parameter" do
    source = File.read(File.join(FORWARDED_PROJECT, "main.cr"))
    argument = "the local allocation call requires a decimal Int32 literal, an Int32 parameter, or one +, &+ or &- of them"
    literal = "the local allocation call requires a decimal Int32 literal"
    ForwardedBridge.with_scratch("forwarded-argument-refusal") do |scratch|
      {
        {"unknown name", "    made.triple(third)\n", "    made.triple(fourth)\n", argument},
        {"local", "    made.triple(third)\n", "    made.triple(made)\n", argument},
        {"product", "    made.triple(third)\n", "    made.triple(third * 1)\n", argument},
        {"field", "    made.triple(third)\n", "    made.triple(@n)\n", argument},
        {"call", "    made.triple(third)\n", "    made.triple(made.third)\n", argument},
        {"reference parameter", "    leaf.nested(value)\n", "    leaf.nested(other)\n", argument},
        {"setter value", "    branch.put(low, 0)\n", "    branch.put(low, value)\n", literal},
        {"getter argument", "    branch.leaf(0).read(second)\n", "    branch.leaf(first).read(second)\n", literal},
      }.each do |label, call, changed, message|
        source.should contain(call)
        project = File.join(scratch, label.tr(" ", "-"))
        Dir.mkdir(project)
        File.write(File.join(project, "main.cr"), source.sub(call, changed))
        output = File.join(project, "out")
        error = expect_raises(Exception, "ARC product compilation failed") do
          ForwardedProduct.arc_compile(project, output, ForwardedProduct.arc_manifest(scratch, FORWARDED_PROFILE), "debug",
            ForwardedMode::ElideLocalOwnership)
        end
        error.message.not_nil!.should contain(message), label
        error.message.not_nil!.includes?(argument).should eq(message == argument), label
        File.exists?(output).should be_false
      end
    end
  end
end
