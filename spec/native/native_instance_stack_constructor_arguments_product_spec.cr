require "../support/native_instance_arc_product"
require "../support/native_instance_program"

private alias InitialProduct = AdamasV2::SpecSupport::ArcProduct
private alias InitialBridge = AdamasV2::SpecSupport::NativeInstanceBridge
private alias InitialMode = AdamasV2::NativeInstanceOptimizationMode
private INITIAL_PROFILE = "bdwgc-8.2.12-hybrid-stack-v1"
private INITIAL_PROJECT = File.join(__DIR__, "fixtures", "instance-stack-constructor-arguments")
private INITIAL_OUTPUT  = "-40\n8\n-5\n-2147483645\n-86\n25\n27\n14\n215\n204\n14\n-52\n60\n-17\n-23\n7\n80\n-30\n61\n-5\n74\n1\n"
# The objects of each method, in the order of their creation.
private INITIAL_SITES = {
  "fixed" => [8], "sum" => [8], "wrap" => [8], "differ" => [8], "constant" => [8], "after" => [8],
  "trimmed" => [8, 8], "chained" => [8], "half" => [12], "unused" => [12, 12], "settled" => [12],
  "turned" => [12], "linked" => [12, 16], "held" => [16], "chosen" => [12, 12, 16],
}
private INITIAL_FACTORIES = {"constant", "after", "trimmed", "turned", "held"}
# Without a collector, the caller of a factory holds its objects.
private INITIAL_HELD     = [8, 8, 8]
private INITIAL_MAIN     = [8, 12, 16] + INITIAL_SITES.select(INITIAL_FACTORIES.to_a).values.flatten
private INITIAL_ARGUMENT = "constructor argument requires the exact typed parameter, an earlier local object of its class, a decimal Int32 literal, or one +, &+ or &- of literals and Int32 parameters"

private def check_initial_ir(ir : String) : Nil
  {"@GC_", "@malloc(", "@free(", "@adamas_arc_", "@adamas_atomic_", "atomicrmw", "@instance_roots", "%result_root"}.each do |forbidden|
    ir.should_not contain(forbidden)
  end
end

describe "ProductCompiler arguments of constructors in methods" do
  it "matches Crystal without a collector" do
    InitialBridge.with_scratch("stack-constructor-arguments") do |scratch|
      manifest = InitialProduct.arc_manifest(scratch, INITIAL_PROFILE)
      oracle = InitialBridge.run_pinned(INITIAL_PROJECT)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq(INITIAL_OUTPUT)
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        inspect = ->(optimized : String) { check_initial_ir(optimized) }
        ir = InitialProduct.arc_compile(INITIAL_PROJECT, output, manifest, mode, InitialMode::ElideLocalOwnership,
          inspect_optimized: mode == "release" ? inspect : nil)
        check_initial_ir(ir)
        methods, main = ir.split("define i32 @main() {", 2)
        main.scan(/ = alloca i8, i64 (\d+), align 8/).map(&.[1].to_i).sort.should eq(INITIAL_MAIN.sort)
        methods.scan(/ = alloca i8, i64 (\d+), align 8/).map(&.[1].to_i).sort
          .should eq((INITIAL_SITES.reject(INITIAL_FACTORIES.to_a).values.flatten + INITIAL_HELD).sort)
        result = InitialProduct.arc_run(output)
        result[:code].should eq(0), "#{mode}: #{result[:stderr]}"
        result[:stdout].should eq(INITIAL_OUTPUT)
        result[:stderr].should be_empty
      end
    end
  end

  it "matches Crystal with the collector in every optimization mode" do
    InitialBridge.with_scratch("collector-constructor-arguments") do |scratch|
      # Without an allocating call, a method needs none of its objects.
      scalars = INITIAL_SITES.reject("fixed", "sum", "wrap", "differ", "half", "unused", "settled")
      graphs = scalars.reject("linked", "chosen")
      cases = [
        {"scanned-instance-v1", InitialMode::Direct, INITIAL_SITES},
        {"scanned-instance-v1", InitialMode::EmptySchedule, INITIAL_SITES},
        {"scanned-instance-v1", InitialMode::ForwardLocalFields, INITIAL_SITES},
        {"scanned-instance-v1", InitialMode::ElideLocalStores, INITIAL_SITES},
        {"scanned-instance-v1", InitialMode::ScalarReplaceLocalFields, INITIAL_SITES},
        {"virtual-scalar-locals-v1", InitialMode::ScalarReplaceLocalFields, scalars},
        {"virtual-graph-locals-v1", InitialMode::ScalarReplaceLocalFields, graphs},
        {"partial-graph-locals-v1", InitialMode::ScalarReplaceLocalFields, graphs},
      ]
      cases.each do |profile, optimization, sites|
        manifest = InitialProduct.arc_manifest(scratch, "bdwgc-8.2.12-#{profile}")
        %w(debug release).each do |mode|
          label = "#{mode}-#{profile}-#{optimization}"
          output = File.join(scratch, label)
          ir = InitialProduct.arc_compile(INITIAL_PROJECT, output, manifest, mode, optimization, collector: true)
          methods = ir.split("define i32 @main() {", 2).first
          methods.scan(/call ptr @GC_malloc\(i64 (\d+)\)/).map(&.[1].to_i).sort.should eq(sites.values.flatten.sort), label
          result = InitialProduct.arc_run(output)
          result[:code].should eq(0), "#{label}: #{result[:stderr]}"
          result[:stdout].should eq(INITIAL_OUTPUT), label
        end
      end
    end
  end

  it "traps on an overflow in the argument alone" do
    source = File.read(File.join(INITIAL_PROJECT, "main.cr"))
    InitialBridge.with_scratch("constructor-argument-overflow") do |scratch|
      builds = {
        {"hybrid-stack-v1", InitialMode::ElideLocalOwnership, "debug"},
        {"hybrid-stack-v1", InitialMode::ElideLocalOwnership, "release"},
        {"scanned-instance-v1", InitialMode::Direct, "debug"},
        {"partial-graph-locals-v1", InitialMode::ScalarReplaceLocalFields, "release"},
      }
      # Each wrapped sum would let the rest of the method finish. The optimizer
      # removes the object of all but the last three.
      {
        {"single", "counter.sum(5)", "counter.sum(2147483647)"},
        {"unread field", "pair.half(7, 30)", "pair.half(2147483647, 1)"},
        {"unused object", "pair.unused(8, 9)", "pair.unused(2147483640, 9)"},
        {"link", "::Branch.new(value + 30, pair)", "::Branch.new(value + 2147483647, pair)"},
        {"factory", "counter.after(70)", "counter.after(2147483640)"},
        {"dropped object", "counter.trimmed(33)", "counter.trimmed(1073741824)"},
        {"nested factory", "made.trimmed(value)", "made.trimmed(1073741824)"},
      }.each do |label, call, changed|
        source.scan(call).size.should eq(1), label
        project = File.join(scratch, label.tr(" ", "-"))
        Dir.mkdir(project)
        File.write(File.join(project, "main.cr"), source.sub(call, changed))
        oracle = InitialBridge.run_pinned(project)
        oracle[:success].should be_false, label
        oracle[:stderr].should contain("Arithmetic overflow (OverflowError)")
        builds.each do |profile, optimization, mode|
          manifest = InitialProduct.arc_manifest(scratch, "bdwgc-8.2.12-#{profile}")
          output = File.join(project, "#{profile}-#{mode}")
          InitialProduct.arc_compile(project, output, manifest, mode, optimization, collector: profile != "hybrid-stack-v1",
            inspect_optimized: ->(optimized : String) { optimized.should contain("call void @llvm.trap(") })
          InitialProduct.arc_run(output)[:signal].should eq(Signal::TRAP), "#{label}-#{profile}-#{mode}"
        end
      end
    end
  end

  it "refuses other operators, operands and positions" do
    source = File.read(File.join(INITIAL_PROJECT, "main.cr"))
    # The check for macro calls takes a star in an argument for a splat.
    star = "native macro lookup encountered an unknown source scope"
    InitialBridge.with_scratch("constructor-argument-refusal") do |scratch|
      {
        {"checked subtraction", "::Counter.new(value + 1)", "::Counter.new(value - 1)", INITIAL_ARGUMENT},
        {"product", "::Counter.new(value + 10)", "::Counter.new(value * 10)", star},
        {"comparison", "::Counter.new(value + 10)", "::Counter.new(value > 10)", INITIAL_ARGUMENT},
        {"three operands", "::Pair.new(value + 5, 2 &- value)", "::Pair.new(value + 5 + 1, 2)", INITIAL_ARGUMENT},
        {"nested sum", "::Pair.new(value + 5, 2 &- value)", "::Pair.new(5, 2 &- (value + 1))", INITIAL_ARGUMENT},
        {"unknown name", "::Counter.new(value + 1)", "::Counter.new(other + 1)", INITIAL_ARGUMENT},
        {"field", "::Counter.new(value + 1)", "::Counter.new(@n + 1)", INITIAL_ARGUMENT},
        {"earlier object", "::Pair.new(first, second)", "::Pair.new(first + spare, second)", INITIAL_ARGUMENT},
        {"scalar call", "::Pair.new(first, second)", "::Pair.new(spare.left(1), second)", INITIAL_ARGUMENT},
        {"reference parameter", "::Branch.new(value &- 6, other)", "::Branch.new(value &- other, other)", INITIAL_ARGUMENT},
        {"computed reference", "::Branch.new(value &- 6, other)", "::Branch.new(value &- 6, value + 1)", INITIAL_ARGUMENT},
        {"literal reference", "::Branch.new(value &- 6, other)", "::Branch.new(value &- 6, 0)", INITIAL_ARGUMENT},
        {"wide operand", "::Counter.new(value + 1)", "::Counter.new(value + 2147483648)", INITIAL_ARGUMENT},
        {"wide literal", "::Counter.new(-41)", "::Counter.new(-2147483649)", "constructor literal must fit Int32"},
        {"extra argument", "::Counter.new(value + 1)", "::Counter.new(value + 1, 2)", "method allocation requires ::Counter.new(value)"},
        {"unused parameters", "::Counter.new(first &- second)", "::Counter.new(3 &- 4)",
         "multiple scalar formals require a local reference choice or a forwarded parameter"},
      }.each do |label, call, changed, message|
        source.scan(call).size.should eq(1), label
        project = File.join(scratch, label.tr(" ", "-"))
        Dir.mkdir(project)
        File.write(File.join(project, "main.cr"), source.sub(call, changed))
        output = File.join(project, "out")
        error = expect_raises(Exception, "ARC product compilation failed") do
          InitialProduct.arc_compile(project, output, InitialProduct.arc_manifest(scratch, INITIAL_PROFILE), "debug",
            InitialMode::ElideLocalOwnership)
        end
        error.message.not_nil!.should contain(message), "#{label}: #{error.message}"
        File.exists?(output).should be_false
      end
    end
  end
end
