require "../support/native_instance_arc_product"

private alias CallerArgumentsProduct = AdamasV2::SpecSupport::ArcProduct
private CALLER_ARGUMENTS_PROFILE = "bdwgc-8.2.12-hybrid-stack-v1"
private CALLER_MIXED_FIXTURE     = File.join(__DIR__, "fixtures", "instance-bridge-factory-mixed-arguments")
private CALLER_MIXED_OUTPUT      = "23\n12\n33\n74\n17\n13\n75\n16\n29\n19\n17\n37\n43\n78\n47\n41\n"
private CALLER_COMPUTED_FIXTURE  = File.join(__DIR__, "fixtures", "instance-bridge-factory-computed-arguments")
private CALLER_COMPUTED_OUTPUT   = "0\n22\n16\n13\n12\n13\n17\n"

private def check_caller_argument_product_ir(
  ir : String,
  object_bytes : Int32,
  result_count : Int32,
  expected_shapes : Array(Array(String)),
  *,
  self_link : Bool,
) : Nil
  ir.should_not contain("@GC_")
  ir.should_not contain("@malloc(")
  ir.should_not contain("@free(")
  ir.should_not contain("@adamas_arc_")
  ir.should_not contain("@adamas_atomic_")
  ir.should_not contain("@instance_roots")
  ir.should_not contain("%result_root")

  slots = ir.scan(/%factory_result_(\d+) = alloca i8, i64 #{object_bytes}, align 8/).map(&.[1])
  slots.size.should eq(result_count)
  slots.uniq.size.should eq(result_count)
  calls = ir.scan(/call void @(instance_method_\d+)\([^\n]*ptr %factory_result_(\d+)\)/)
  calls.map(&.[2]).should eq(slots)

  symbols = calls.map(&.[1]).uniq
  definitions = ir.scan(/define internal void @(instance_method_\d+)\(([^)]*)\) \{\nentry:\n[^}]*\}/)
    .select { |definition| symbols.includes?(definition[1]) }
  definitions.size.should eq(symbols.size)
  shapes = definitions.map do |definition|
    arguments = definition[2].split(", ").map(&.split.first)[1..]
    arguments.pop.should eq("ptr") # caller-owned result storage
    definition[0].should_not contain("alloca i8")
    definition[0].includes?("store ptr %result_storage,").should eq(self_link)
    arguments
  end
  expected_shapes.each { |shape| shapes.should contain(shape) }
end

private def check_caller_argument_product(
  fixture : String,
  expected : String,
  object_bytes : Int32,
  result_count : Int32,
  expected_shapes : Array(Array(String)),
  *,
  self_link : Bool,
) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("caller-argument-factory") do |scratch|
    manifest = CallerArgumentsProduct.arc_manifest(scratch, CALLER_ARGUMENTS_PROFILE)
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(fixture)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq(expected)
    %w(debug release).each do |mode|
      output = File.join(scratch, "elided-#{mode}")
      inspect = ->(optimized : String) do
        optimized.should_not contain("@GC_")
        optimized.should_not contain("@malloc(")
        optimized.should_not contain("@free(")
        optimized.should_not contain("atomicrmw")
        nil
      end
      ir = CallerArgumentsProduct.arc_compile(fixture, output, manifest, mode,
        AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership,
        inspect_optimized: mode == "release" ? inspect : nil)
      check_caller_argument_product_ir(ir, object_bytes, result_count, expected_shapes, self_link: self_link)
      result = CallerArgumentsProduct.arc_run(output)
      result[:code].should eq(0), result[:stderr]
      result[:stdout].should eq(oracle[:stdout])
      result[:stderr].should be_empty
    end
  end
end

describe "ProductCompiler caller-owned factory storage with mixed arguments" do
  it "preserves typed mixed formals, reordered fields, self links and saved getter identity" do
    check_caller_argument_product(CALLER_MIXED_FIXTURE, CALLER_MIXED_OUTPUT, 40, 4,
      [["ptr", "i32", "ptr", "i32"], ["ptr", "i32"], ["i32", "ptr"]], self_link: true)
  end

  it "keeps computed scalar arguments ordered around saved references" do
    check_caller_argument_product(CALLER_COMPUTED_FIXTURE, CALLER_COMPUTED_OUTPUT, 40, 1,
      [["i32", "ptr", "i32", "ptr", "i32"]], self_link: false)
  end

  it "matches nominally different arguments to reordered fields with different layouts" do
    fixture = File.join(__DIR__, "fixtures", "instance-caller-nominal")
    check_caller_argument_product(fixture, "72\n39\n14\n", 24, 1,
      [["ptr", "i32", "ptr"]], self_link: false)
  end

  it "traps in a computed argument even when its field is never read" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("caller-argument-overflow") do |scratch|
      manifest = CallerArgumentsProduct.arc_manifest(scratch, CALLER_ARGUMENTS_PROFILE)
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      source = File.read(File.join(CALLER_COMPUTED_FIXTURE, "main.cr"))
        .sub("puts(alias_factory.replace(replacement, 0))", "")
        .sub("state.mark(2) + 3", "state.mark(2) + 2147483647")
        .sub("puts(made.second(0))", "")
      source.should_not contain("made.second(")
      File.write(File.join(project, "main.cr"), source)
      %w(debug release).each do |mode|
        inspect = ->(optimized : String) do
          optimized.should contain("call void @llvm.trap(")
          nil
        end
        output = File.join(scratch, mode)
        ir = CallerArgumentsProduct.arc_compile(project, output, manifest, mode,
          AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership,
          inspect_optimized: mode == "release" ? inspect : nil)
        check_caller_argument_product_ir(ir, 40, 1, [["i32", "ptr", "i32", "ptr", "i32"]], self_link: false)
        result = CallerArgumentsProduct.arc_run(output)
        result[:signal].should eq(Signal::TRAP), result[:stderr]
        result[:stdout].should be_empty
      end
    end
  end

  it "retains collector-backed results under the older hybrid ARC profile" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("caller-argument-factory-fallback") do |scratch|
      manifest = CallerArgumentsProduct.arc_manifest(scratch)
      output = File.join(scratch, "fallback")
      ir = CallerArgumentsProduct.arc_compile(CALLER_MIXED_FIXTURE, output, manifest, "debug",
        AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership, collector: true)
      ir.should contain("@GC_malloc(")
      ir.should contain("%result_root")
      ir.should_not contain("%factory_result_")
      ir.should_not contain("%result_storage")
      result = CallerArgumentsProduct.arc_run(output)
      result[:code].should eq(0), result[:stderr]
      result[:stdout].should eq(CALLER_MIXED_OUTPUT)
      result[:stderr].should be_empty
    end
  end
end
