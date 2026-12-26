require "../support/native_instance_arc_product"
require "../support/native_instance_program"

private alias ComputedProduct = AdamasV2::SpecSupport::ArcProduct
private alias ComputedBridge = AdamasV2::SpecSupport::NativeInstanceBridge
private alias ComputedMode = AdamasV2::NativeInstanceOptimizationMode
private COMPUTED_PROFILE = "bdwgc-8.2.12-hybrid-stack-v1"
private COMPUTED_PROJECT = File.join(__DIR__, "fixtures", "instance-stack-computed-arguments")
private COMPUTED_OUTPUT  = "145\n-17\n190\n-2147483645\n18\n139\n37\n1075\n123\n31\n-6\n-4\n-2\n31\n50\n"
# The objects of each method, in the order of their creation.
private COMPUTED_SITES = {
  "fixed" => [12], "sums" => [12], "differ" => [12], "wrap" => [12], "triple" => [12], "nested" => [12],
  "build" => [12], "factory" => [12], "joined" => [12, 16], "join" => [16], "tagged" => [16],
  "through" => [12, 16], "limited" => [12, 12, 16],
}
# Without a collector, a method also holds the objects of the factories that it calls.
private COMPUTED_HELD      = [12, 12, 16, 16]
private COMPUTED_FACTORIES = {"build", "join"}
private COMPUTED_ARGUMENT  = "a decimal Int32 literal, an Int32 parameter, or one +, &+ or &- of them"

private def check_computed_ir(ir : String) : Nil
  {"@GC_", "@malloc(", "@free(", "@adamas_arc_", "@adamas_atomic_", "atomicrmw", "@instance_roots", "%result_root"}.each do |forbidden|
    ir.should_not contain(forbidden)
  end
end

describe "ProductCompiler arguments computed in methods" do
  it "matches Crystal without a collector" do
    ComputedBridge.with_scratch("stack-computed-arguments") do |scratch|
      manifest = ComputedProduct.arc_manifest(scratch, COMPUTED_PROFILE)
      oracle = ComputedBridge.run_pinned(COMPUTED_PROJECT)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq(COMPUTED_OUTPUT)
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        inspect = ->(optimized : String) { check_computed_ir(optimized) }
        ir = ComputedProduct.arc_compile(COMPUTED_PROJECT, output, manifest, mode, ComputedMode::ElideLocalOwnership,
          inspect_optimized: mode == "release" ? inspect : nil)
        check_computed_ir(ir)
        methods, main = ir.split("define i32 @main() {", 2)
        main.scan(/ = alloca i8, i64 (\d+), align 8/).map(&.[1].to_i).sort.should eq([12, 12, 16])
        methods.scan(/ = alloca i8, i64 (\d+), align 8/).map(&.[1].to_i).sort
          .should eq((COMPUTED_SITES.reject(COMPUTED_FACTORIES.to_a).values.flatten + COMPUTED_HELD).sort)
        result = ComputedProduct.arc_run(output)
        result[:code].should eq(0), "#{mode}: #{result[:stderr]}"
        result[:stdout].should eq(COMPUTED_OUTPUT)
        result[:stderr].should be_empty
      end
    end
  end

  it "matches Crystal with the collector in every optimization mode" do
    ComputedBridge.with_scratch("collector-computed-arguments") do |scratch|
      # Without an allocating call, a method needs none of its objects.
      scalars = COMPUTED_SITES.reject("fixed", "sums", "differ", "wrap", "triple")
      graphs = scalars.reject("through", "limited")
      cases = [
        {"scanned-instance-v1", ComputedMode::Direct, COMPUTED_SITES},
        {"scanned-instance-v1", ComputedMode::EmptySchedule, COMPUTED_SITES},
        {"scanned-instance-v1", ComputedMode::ForwardLocalFields, COMPUTED_SITES},
        {"scanned-instance-v1", ComputedMode::ElideLocalStores, COMPUTED_SITES},
        {"scanned-instance-v1", ComputedMode::ScalarReplaceLocalFields, COMPUTED_SITES},
        {"virtual-scalar-locals-v1", ComputedMode::ScalarReplaceLocalFields, scalars},
        {"virtual-graph-locals-v1", ComputedMode::ScalarReplaceLocalFields, graphs},
        {"partial-graph-locals-v1", ComputedMode::ScalarReplaceLocalFields, graphs},
      ]
      cases.each do |profile, optimization, sites|
        manifest = ComputedProduct.arc_manifest(scratch, "bdwgc-8.2.12-#{profile}")
        %w(debug release).each do |mode|
          label = "#{mode}-#{profile}-#{optimization}"
          output = File.join(scratch, label)
          ir = ComputedProduct.arc_compile(COMPUTED_PROJECT, output, manifest, mode, optimization, collector: true)
          methods = ir.split("define i32 @main() {", 2).first
          methods.scan(/call ptr @GC_malloc\(i64 (\d+)\)/).map(&.[1].to_i).sort.should eq(sites.values.flatten.sort), label
          result = ComputedProduct.arc_run(output)
          result[:code].should eq(0), "#{label}: #{result[:stderr]}"
          result[:stdout].should eq(COMPUTED_OUTPUT), label
        end
      end
    end
  end

  it "traps on an overflow in the argument alone" do
    source = File.read(File.join(COMPUTED_PROJECT, "main.cr"))
    ComputedBridge.with_scratch("computed-argument-overflow") do |scratch|
      builds = {
        {"hybrid-stack-v1", ComputedMode::ElideLocalOwnership, "debug"},
        {"hybrid-stack-v1", ComputedMode::ElideLocalOwnership, "release"},
        {"scanned-instance-v1", ComputedMode::Direct, "debug"},
        {"partial-graph-locals-v1", ComputedMode::ScalarReplaceLocalFields, "release"},
      }
      # Each wrapped sum would let the rest of the method finish.
      {
        {"leaf", "made.add(first &- second)", "made.add(first + second)", "leaf.differ(4, 20)", "leaf.differ(1, 2147483647)"},
        {"ignored", "made.fixed(first + second)", "made.fixed(first + second)", "leaf.nested(3, 9)", "leaf.nested(1073741824, 1073741824)"},
        {"linked", "read(first + second)", "read(first + second)", "root.through(60, 3)", "root.through(2147483647, 1)"},
        {"factory", "2147483647 &+ value)", "2147483647 + value)", "root.tagged(leaf, 40)", "root.tagged(leaf, 5)"},
        {"literals", "made.add(4 + 5)", "made.add(4 + 2147483647)", "leaf.sums(-20)", "leaf.sums(-20)"},
      }.each do |label, argument, checked, call, changed|
        {argument, call}.each { |text| source.scan(text).size.should eq(1), "#{label}: #{text}" }
        project = File.join(scratch, label)
        Dir.mkdir(project)
        File.write(File.join(project, "main.cr"), source.sub(argument, checked).sub(call, changed))
        oracle = ComputedBridge.run_pinned(project)
        oracle[:success].should be_false, label
        oracle[:stderr].should contain("Arithmetic overflow (OverflowError)")
        builds.each do |profile, optimization, mode|
          manifest = ComputedProduct.arc_manifest(scratch, "bdwgc-8.2.12-#{profile}")
          output = File.join(project, "#{profile}-#{mode}")
          ComputedProduct.arc_compile(project, output, manifest, mode, optimization, collector: profile != "hybrid-stack-v1",
            inspect_optimized: ->(optimized : String) { optimized.should contain("call void @llvm.trap(") })
          ComputedProduct.arc_run(output)[:signal].should eq(Signal::TRAP), "#{label}-#{profile}-#{mode}"
        end
      end
    end
  end

  it "refuses other operators, operands and positions" do
    source = File.read(File.join(COMPUTED_PROJECT, "main.cr"))
    argument = "the local allocation call requires #{COMPUTED_ARGUMENT}"
    factory = "a factory argument requires a decimal Int32 literal, an Int32 parameter, one +, &+ or &- of them, or an object of the parameter's class"
    literal = "the local allocation call requires a decimal Int32 literal"
    unused = "multiple scalar formals require a local reference choice or a forwarded parameter"
    ComputedBridge.with_scratch("computed-argument-refusal") do |scratch|
      {
        {"checked subtraction", "made.add(value + 1)\n    made.add(2", "made.add(value - 1)\n    made.add(2", argument},
        {"product", "made.add(2 + value)", "made.add(2 * value)", argument},
        {"comparison", "made.add(2 + value)", "made.add(2 > value)", argument},
        {"three operands", "made.add(4 + 5)", "made.add(value + 4 + 5)", argument},
        {"nested sum", "made.add(4 + 5)", "made.add(4 + (value + 5))", argument},
        {"unknown name", "made.add(4 + 5)", "made.add(4 + other)", argument},
        {"object", "made.add(4 + 5)", "made.add(4 + made)", argument},
        {"left object", "made.add(4 + 5)", "made.add(made + 4)", argument},
        {"field", "made.add(4 + 5)", "made.add(@n + 5)", argument},
        {"reference parameter", "leaf.add(value + 3)", "leaf.add(other + 3)", argument},
        {"factory product", "made.build(20 &- value)", "made.build(20 * value)", factory},
        {"factory object", "made.build(20 &- value)", "made.build(20 &- seed)", factory},
        {"computed reference", "twig.join(value + 1, other,", "twig.join(value + 1, value + 1,", factory},
        {"setter value", "pair.put(leaf, 0)", "pair.put(leaf, value + 1)", literal},
        {"getter argument", "pair.leaf(0).read(value + 4)", "pair.leaf(0 + 1).read(value + 4)", literal},
        {"unused parameters", "made.add(first &- second)\n    made.read(10 &- first)", "made.add(1 + 2)\n    made.read(3 &- 4)", unused},
      }.each do |label, call, changed, message|
        source.scan(call).size.should eq(1), label
        project = File.join(scratch, label.tr(" ", "-"))
        Dir.mkdir(project)
        File.write(File.join(project, "main.cr"), source.sub(call, changed))
        output = File.join(project, "out")
        error = expect_raises(Exception, "ARC product compilation failed") do
          ComputedProduct.arc_compile(project, output, ComputedProduct.arc_manifest(scratch, COMPUTED_PROFILE), "debug",
            ComputedMode::ElideLocalOwnership)
        end
        error.message.not_nil!.should contain(message), "#{label}: #{error.message}"
        error.message.not_nil!.includes?(argument).should eq(message == argument), label
        File.exists?(output).should be_false
      end
    end
  end
end
