require "../support/native_instance_arc_product"

private alias StackArcProduct = AdamasV2::SpecSupport::ArcProduct
private STACK_PROFILE = "bdwgc-8.2.12-hybrid-stack-v1"
private STACK_GRAPH   = File.expand_path("../../tools/benchmarks/graph_lifetime", __DIR__)

private def check_stack_graph(ir : String) : Nil
  ir.should_not contain("@GC_")
  ir.should_not contain("@malloc(")
  ir.should_not contain("@free(")
  ir.should_not contain("@adamas_arc_")
  ir.should_not contain("@adamas_atomic_")
  ir.should contain(<<-IR)
    define i32 @main() {
    entry:
      %allocated_0 = alloca i8, i64 8, align 8
      %allocated_1 = alloca i8, i64 16, align 8
      %allocated_2 = alloca i8, i64 16, align 8
    IR
  ir.scan(/alloca i8,/).size.should eq(3)
end

describe "ProductCompiler bounded main stack placement" do
  it "places the shared graph on the stack only when ownership is elided" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("stack-product") do |scratch|
      manifest = StackArcProduct.arc_manifest(scratch, STACK_PROFILE)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(STACK_GRAPH)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("55\n")
      {AdamasV2::NativeInstanceOptimizationMode::Direct, AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership}.each do |optimization|
        %w(debug release).each do |mode|
          output = File.join(scratch, "#{optimization}-#{mode}")
          inspect = if !optimization.direct? && mode == "release"
                      ->(optimized : String) do
                        optimized.scan(/call .*@printf\(/).size.should eq(1), optimized
                        optimized.should match(/@printf\([^\n]*i32 55\)/)
                        optimized.should_not contain("@malloc(")
                        optimized.should_not contain("@free(")
                        optimized.should_not contain("atomicrmw")
                        optimized.should_not contain("alloca ")
                        optimized.should_not contain("store ")
                        nil
                      end
                    end
          ir = StackArcProduct.arc_compile(STACK_GRAPH, output, manifest, mode, optimization,
            expected_allocations: 3, inspect_optimized: inspect)
          if optimization.direct?
            ir.scan(/call ptr @malloc\(i64 /).size.should eq(3)
            ir.should contain("@adamas_arc_retain(")
            ir.should contain("@adamas_arc_release(")
            ir.should_not contain("alloca i8")
          else
            check_stack_graph(ir)
          end
          result = StackArcProduct.arc_run(output)
          result[:code].should eq(0), result[:stderr]
          result[:stdout].should eq(oracle[:stdout])
          result[:stderr].should be_empty
        end
      end
    end
  end

  it "preserves checked arithmetic traps with stack objects" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("stack-overflow") do |scratch|
      manifest = StackArcProduct.arc_manifest(scratch, STACK_PROFILE)
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      source = File.read(File.join(STACK_GRAPH, "main.cr"))
      source.includes?("@value &+ delta").should be_true
      source.includes?("Payload.new(17)").should be_true
      source = source.sub("@value &+ delta", "@value + delta").sub("Payload.new(17)", "Payload.new(2147483647)")
      File.write(File.join(project, "main.cr"), source)
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        inspect = ->(optimized : String) do
          optimized.should contain("call void @llvm.trap(")
          nil
        end
        ir = StackArcProduct.arc_compile(project, output, manifest, mode, AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership,
          expected_allocations: 3, inspect_optimized: mode == "release" ? inspect : nil)
        check_stack_graph(ir)
        ir.should contain("call { i32, i1 } @llvm.sadd.with.overflow.i32(")
        result = StackArcProduct.arc_run(output)
        result[:signal].should eq(Signal::TRAP), result[:stderr]
        result[:stdout].should be_empty
      end
    end
  end

  it "retains counted joined ownership in direct mode and rejects unproved graphs to the collector" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("stack-fallback") do |scratch|
      manifest = StackArcProduct.arc_manifest(scratch, STACK_PROFILE)
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        ir = StackArcProduct.arc_compile(StackArcProduct::ARC_THREAD_FIXTURE, output, manifest, mode,
          AdamasV2::NativeInstanceOptimizationMode::Direct)
        ir.scan(/call ptr @malloc\(i64 /).size.should eq(2)
        ir.should contain("atomicrmw")
        ir.should_not contain("alloca i8")
        result = StackArcProduct.arc_run(output)
        result[:code].should eq(0), result[:stderr]
        result[:stdout].should eq("38\n13\n")
      end
      foreign = File.join(__DIR__, "fixtures", "instance-bridge-foreign-cycle")
      ir = StackArcProduct.arc_compile(foreign, File.join(scratch, "collector"), manifest, "debug",
        AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership, collector: true)
      ir.should contain("@GC_malloc(")
    end
  end
end
