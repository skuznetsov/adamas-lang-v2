require "../support/native_instance_arc_product"

private alias ConditionalStackProduct = AdamasV2::SpecSupport::ArcProduct
private CONDITIONAL_STACK_PROFILE = "bdwgc-8.2.12-hybrid-stack-v1"
private CONDITIONAL_STACK_PROJECT = File.join(__DIR__, "fixtures", "instance-bridge-field-calls")

private def check_conditional_stack(ir : String, *, local : Bool = true) : Nil
  ir.should_not contain("@GC_")
  ir.should_not contain("@malloc(")
  ir.should_not contain("@free(")
  ir.should_not contain("@adamas_arc_")
  ir.should_not contain("@adamas_atomic_")
  methods = ir.scan(/define internal i32 [^\n]+\{\nentry:\n(?:(?!\n\}).)*/m).map(&.[0])
  locals = methods.select { |body| body.includes?("alloca i8, i64 12, align 8") }
  locals.size.should eq(local ? 1 : 0), ir
  ir.should_not contain("%result_root")
  branches = methods.select { |body| body.matches?(/br i1 %field_if_\d+_condition, label %field_if_\d+_then, label %field_if_\d+_else/) }
  branches.size.should eq(1), ir
  branches.first.should contain("@llvm.sadd.with.overflow.i32(")
  branches.first.should match(/sub i32 /)
end

describe "ProductCompiler stack conditional updates" do
  it "keeps all three nested paths through aliases on the counted and elided heap" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("nested-heap") do |scratch|
      project = File.join(__DIR__, "fixtures", "instance-nested-update")
      manifest = ConditionalStackProduct.arc_manifest(scratch)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("13\n-1\n3\n")
      {AdamasV2::NativeInstanceOptimizationMode::Direct, AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership}.each do |optimization|
        output = File.join(scratch, optimization.to_s)
        ir = ConditionalStackProduct.arc_compile(project, output, manifest, "release", optimization, expected_allocations: 1)
        ir.should_not contain("@GC_")
        ir.scan(/ = icmp sgt i32 /).size.should eq(2)
        ir.includes?("@adamas_arc_retain(").should eq(optimization.direct?)
        result = ConditionalStackProduct.arc_run(output)
        result[:code].should eq(0), result[:stderr]
        result[:stdout].should eq(oracle[:stdout])
        result[:stderr].should be_empty
      end
    end
  end

  it "preserves both branches and the separate returned field across local and main calls" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("conditional-stack") do |scratch|
      manifest = ConditionalStackProduct.arc_manifest(scratch, CONDITIONAL_STACK_PROFILE)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(CONDITIONAL_STACK_PROJECT)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("13\n-4\n40\n40\n6\n42\n")
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        inspect = ->(ir : String) do
          ir.should_not contain("@GC_")
          ir.should_not contain("@malloc(")
          ir.should_not contain("@free(")
          nil
        end
        ir = ConditionalStackProduct.arc_compile(CONDITIONAL_STACK_PROJECT, output, manifest, mode,
          AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership,
          inspect_optimized: mode == "release" ? inspect : nil)
        check_conditional_stack(ir)
        result = ConditionalStackProduct.arc_run(output)
        result[:code].should eq(0), result[:stderr]
        result[:stdout].should eq(oracle[:stdout])
        result[:stderr].should be_empty
      end

      output = File.join(scratch, "direct")
      ir = ConditionalStackProduct.arc_compile(CONDITIONAL_STACK_PROJECT, output, manifest, "debug",
        AdamasV2::NativeInstanceOptimizationMode::Direct, collector: true)
      ir.should contain("@GC_malloc(")
      result = ConditionalStackProduct.arc_run(output)
      result[:code].should eq(0), result[:stderr]
      result[:stdout].should eq(oracle[:stdout])
    end
  end

  it "traps on a discarded checked update and leaves the untaken arm unevaluated" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("conditional-stack-overflow") do |scratch|
      manifest = ConditionalStackProduct.arc_manifest(scratch, CONDITIONAL_STACK_PROFILE)
      definitions = File.read(File.join(CONDITIONAL_STACK_PROJECT, "main.cr")).split("owner = Counter.new", 2).first
      {
        "overflow" => {"owner = Counter.new(0, 40)\nputs(owner.local(2147483647))\n", nil},
        # The checked addition of -2 would overflow here if the then arm ran.
        "untaken" => {"owner = Counter.new(-2147483647, 40)\nputs(owner.step(-2))\nputs(owner.read(1))\n", "40\n-2147483644\n"},
        # The else subtraction wraps, and shift subsequently wraps as well.
        "wrapping" => {"owner = Counter.new(-2147483648, 40)\nputs(owner.local(-2147483647))\n", "-2147483647\n"},
      }.each do |label, (main, expected)|
        project = File.join(scratch, label)
        Dir.mkdir(project)
        File.write(File.join(project, "main.cr"), definitions + main)
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        if expected
          oracle[:success].should be_true, oracle[:stderr]
          oracle[:stdout].should eq(expected)
        else
          oracle[:success].should be_false
          oracle[:stderr].should contain("OverflowError")
        end
        %w(debug release).each do |mode|
          output = File.join(scratch, "#{label}-#{mode}")
          inspect = ->(ir : String) do
            ir.should_not contain("@GC_")
            ir.should_not contain("@malloc(")
            ir.should_not contain("@free(")
            nil
          end
          ir = ConditionalStackProduct.arc_compile(project, output, manifest, mode,
            AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership,
            inspect_optimized: mode == "release" ? inspect : nil)
          check_conditional_stack(ir, local: label != "untaken")
          result = ConditionalStackProduct.arc_run(output)
          if expected
            result[:code].should eq(0), result[:stderr]
            result[:stdout].should eq(expected)
            result[:stderr].should be_empty
          else
            result[:signal].should eq(Signal::TRAP), result[:stderr]
            result[:stdout].should be_empty
          end
        end
      end
    end
  end
end
