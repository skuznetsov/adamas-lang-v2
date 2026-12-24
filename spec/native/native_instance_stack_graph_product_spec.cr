require "../support/native_instance_arc_product"

private alias CycleArcProduct = AdamasV2::SpecSupport::ArcProduct
private CYCLE_PROFILE = "bdwgc-8.2.12-hybrid-stack-v1"
private CYCLE_PROJECT = File.join(__DIR__, "fixtures", "instance-stack-cycle")
private CYCLE_OUTPUT  = "17\n17\n12\n38\n13\n72\n"

describe "ProductCompiler stack graphs with reference updates" do
  it "preserves self links, a mutual cycle and a saved reference across rewiring" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("stack-cycle") do |scratch|
      stack = CycleArcProduct.arc_manifest(scratch, CYCLE_PROFILE)
      arc_scratch = File.join(scratch, "arc-profile")
      Dir.mkdir(arc_scratch)
      arc = CycleArcProduct.arc_manifest(arc_scratch)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(CYCLE_PROJECT)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq(CYCLE_OUTPUT)

      %w(debug release).each do |mode|
        output = File.join(scratch, "stack-#{mode}")
        inspect = ->(optimized : String) do
          optimized.should_not contain("@malloc(")
          optimized.should_not contain("@free(")
          optimized.should_not contain("@GC_")
          optimized.should_not contain("atomicrmw")
          nil
        end
        ir = CycleArcProduct.arc_compile(CYCLE_PROJECT, output, stack, mode,
          AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership,
          expected_allocations: 6, inspect_optimized: mode == "release" ? inspect : nil)
        ir.should_not contain("@GC_")
        ir.should_not contain("@malloc(")
        ir.should_not contain("@free(")
        ir.should_not contain("@adamas_arc_")
        ir.should_not contain("@adamas_atomic_")
        main = ir.split("define i32 @main() {", 2).last
        main.scan(/alloca i8,/).size.should eq(6)
        main.scan(/store ptr /).size.should be >= 6
        result = CycleArcProduct.arc_run(output)
        result[:code].should eq(0), result[:stderr]
        result[:stdout].should eq(CYCLE_OUTPUT)
        result[:stderr].should be_empty
        ir.should contain("store ptr %argument, ptr %method_")
        ir.scan(/load ptr, ptr /).size.should eq(2)

        { {stack, AdamasV2::NativeInstanceOptimizationMode::Direct},
         {arc, AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership} }.each_with_index do |(manifest, optimization), index|
          fallback = File.join(scratch, "collector-#{index}-#{mode}")
          fallback_ir = CycleArcProduct.arc_compile(CYCLE_PROJECT, fallback, manifest, mode, optimization, collector: true)
          fallback_ir.should contain("@GC_malloc(")
          result = CycleArcProduct.arc_run(fallback)
          result[:code].should eq(0), result[:stderr]
          result[:stdout].should eq(CYCLE_OUTPUT)
          result[:stderr].should be_empty
        end
      end
    end
  end
end
