require "../support/native_instance_arc_product"

private alias MethodStackProduct = AdamasV2::SpecSupport::ArcProduct
private METHOD_STACK_PROFILE = "bdwgc-8.2.12-hybrid-stack-v1"
private METHOD_STACK_PROJECT = File.join(__DIR__, "fixtures", "instance-method-stack")

private def check_method_stack(ir : String) : Nil
  ir.should_not contain("@GC_")
  ir.should_not contain("@malloc(")
  ir.should_not contain("@free(")
  ir.should_not contain("@adamas_arc_")
  ir.should_not contain("@adamas_atomic_")
  methods = ir.scan(/define internal i32 [^\n]+\{\nentry:\n(?:(?!\n\}).)*/m).map(&.[0])
  allocating = methods.select { |body| body.scan(/alloca i8, i64 12, align 8/).size == 2 }
  allocating.size.should eq(1), ir
  allocating.first.should_not contain("%result_root")
end

describe "ProductCompiler method-local bounded stack placement" do
  it "uses distinct per-invocation slots for aliased scalar locals" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("method-stack-product") do |scratch|
      manifest = MethodStackProduct.arc_manifest(scratch, METHOD_STACK_PROFILE)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(METHOD_STACK_PROJECT)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("11\n21\n-2147483648\n")
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        inspect = ->(ir : String) do
          ir.should_not contain("@GC_")
          ir.should_not contain("@malloc(")
          ir.should_not contain("@free(")
          nil
        end
        ir = MethodStackProduct.arc_compile(METHOD_STACK_PROJECT, output, manifest, mode,
          AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership,
          inspect_optimized: mode == "release" ? inspect : nil)
        check_method_stack(ir)
        result = MethodStackProduct.arc_run(output)
        result[:code].should eq(0), result[:stderr]
        result[:stdout].should eq(oracle[:stdout])
        result[:stderr].should be_empty
      end
    end
  end

  {"final", "discarded"}.each do |leaf|
    it "preserves a checked overflow in the #{leaf} leaf" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("method-stack-overflow") do |scratch|
        manifest = MethodStackProduct.arc_manifest(scratch, METHOD_STACK_PROFILE)
        project = File.join(scratch, "project")
        Dir.mkdir(project)
        source = File.read(File.join(METHOD_STACK_PROJECT, "main.cr"))
        if leaf == "discarded"
          # The unused result must trap before the final call, which fits.
          source = source.sub("second = ::Counter.new(7, value)", "second = ::Counter.new(value, 7)")
          source = source.sub("2147483647", "2147483646")
        end
        source.includes?("@value &+ delta").should be_true
        File.write(File.join(project, "main.cr"), source.sub("@value &+ delta", "@value + delta"))
        %w(debug release).each do |mode|
          inspect = ->(optimized : String) do
            optimized.should contain("call void @llvm.trap(")
            nil
          end
          output = File.join(scratch, mode)
          ir = MethodStackProduct.arc_compile(project, output, manifest, mode,
            AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership,
            inspect_optimized: mode == "release" ? inspect : nil)
          check_method_stack(ir)
          ir.should contain("call { i32, i1 } @llvm.sadd.with.overflow.i32(")
          result = MethodStackProduct.arc_run(output)
          result[:signal].should eq(Signal::TRAP), result[:stderr]
        end
      end
    end
  end

  it "keeps direct and old-profile method allocations on the collector" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("method-stack-fallback") do |scratch|
      stack_dir = File.join(scratch, "stack")
      arc_dir = File.join(scratch, "arc")
      Dir.mkdir(stack_dir)
      Dir.mkdir(arc_dir)
      stack = MethodStackProduct.arc_manifest(stack_dir, METHOD_STACK_PROFILE)
      arc = MethodStackProduct.arc_manifest(arc_dir)
      [{stack, AdamasV2::NativeInstanceOptimizationMode::Direct},
       {arc, AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership}].each_with_index do |(manifest, optimization), index|
        output = File.join(scratch, "fallback-#{index}")
        ir = MethodStackProduct.arc_compile(METHOD_STACK_PROJECT, output, manifest, "debug", optimization, collector: true)
        ir.should contain("@GC_malloc(")
        result = MethodStackProduct.arc_run(output)
        result[:code].should eq(0), result[:stderr]
        result[:stdout].should eq("11\n21\n-2147483648\n")
      end
    end
  end

  it "keeps two-field results live across calls alongside private method locals" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("method-stack-caller") do |scratch|
      stack = MethodStackProduct.arc_manifest(scratch, METHOD_STACK_PROFILE)
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      source = File.read(File.join(METHOD_STACK_PROJECT, "main.cr"))
      source = source.sub("  def compute", "  def create(value : ::Int32) : ::Counter\n    made = ::Counter.new(value, 7)\n    made\n  end\n\n  def tag(delta : ::Int32) : ::Int32\n    @tag &+ delta\n  end\n\n  def compute")
      source += "fresh = owner.create(30)\nsaved = fresh\nother = owner.create(40)\nputs(saved.read(1))\nputs(other.read(2))\nputs(saved.tag(0))\n"
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("11\n21\n-2147483648\n31\n42\n7\n")
      inspect = ->(optimized : String) do
        optimized.should_not contain("@GC_")
        optimized.should_not contain("@malloc(")
        optimized.should_not contain("@free(")
        nil
      end
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        ir = MethodStackProduct.arc_compile(project, output, stack, mode,
          AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership,
          inspect_optimized: mode == "release" ? inspect : nil)
        check_method_stack(ir)
        slots = ir.scan(/%factory_result_(\d+) = alloca i8, i64 12, align 8/)
        slots.map(&.[1]).uniq.size.should eq(2)
        ir.should contain("ptr %result_storage")
        ir.should_not contain("%result_root")
        result = MethodStackProduct.arc_run(output)
        result[:code].should eq(0), result[:stderr]
        result[:stdout].should eq(oracle[:stdout])
        result[:stderr].should be_empty
      end
    end
  end
end
