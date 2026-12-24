require "../support/native_instance_arc_product"

private alias HeapUpdateProduct = AdamasV2::SpecSupport::ArcProduct
private HEAP_UPDATE_PROJECT = File.join(__DIR__, "fixtures", "instance-heap-update")
private HEAP_UPDATE_OUTPUT  = "-2147483648\n-2147483646\n-2147483643\n-2147483642\n-2147483637\n107\n"

private def check_heap_update(ir : String, counted : Bool) : Nil
  ir.should_not contain("@GC_")
  ir.should_not contain("alloca i8,")
  ir.scan(/call ptr @malloc\(i64 /).size.should eq(3)
  ir.scan(/call i32 @pthread_create\(/).size.should eq(1)
  ir.scan(/call i32 @pthread_join\(/).size.should eq(1)
  ir.should contain("load i32, ptr ")
  ir.should match(/store i32 %[^,]+, ptr /)
  ir.should contain("add i32 ")
  if counted
    # The holder is published. Its immutable child stays alive through the edge.
    ir.should contain("@adamas_atomic_retain(ptr %allocated_2)")
    ir.should contain("@adamas_atomic_release(ptr %worker_receiver)")
    ir.should contain("@adamas_arc_release(ptr %allocated_0)")
    ir.should_not contain("@adamas_atomic_release(ptr %allocated_0)")
    ir.should contain("atomicrmw")
  else
    ir.should_not contain("@adamas_arc_")
    ir.should_not contain("@adamas_atomic_")
    ir.should_not contain("atomicrmw")
    ir.scan(/call void @free\(ptr %allocated_\d+\)/).size.should eq(3)
  end
end

describe "ProductCompiler heap scalar updates" do
  it "preserves updates through aliases and a published immutable reference edge" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("heap-update") do |scratch|
      manifest = HeapUpdateProduct.arc_manifest(scratch)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(HEAP_UPDATE_PROJECT)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq(HEAP_UPDATE_OUTPUT)

      {AdamasV2::NativeInstanceOptimizationMode::Direct, AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership}.each do |optimization|
        %w(debug release).each do |mode|
          output = File.join(scratch, "#{optimization}-#{mode}")
          ir = HeapUpdateProduct.arc_compile(HEAP_UPDATE_PROJECT, output, manifest, mode, optimization, expected_allocations: 3)
          check_heap_update(ir, optimization.direct?)
          result = HeapUpdateProduct.arc_run(output)
          result[:code].should eq(0), result[:stderr]
          result[:stdout].should eq(oracle[:stdout])
          result[:stderr].should be_empty
        end
      end
    end
  end

  it "traps checked overflow before publishing the graph" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("heap-update-overflow") do |scratch|
      manifest = HeapUpdateProduct.arc_manifest(scratch)
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      source = File.read(File.join(HEAP_UPDATE_PROJECT, "main.cr"))
      source.includes?("@value = @value &+ delta").should be_true
      File.write(File.join(project, "main.cr"), source.sub("@value = @value &+ delta", "@value = @value + delta"))
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_false
      oracle[:stderr].should contain("OverflowError")
      oracle[:stdout].should be_empty

      {AdamasV2::NativeInstanceOptimizationMode::Direct, AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership}.each do |optimization|
        output = File.join(scratch, optimization.to_s)
        inspect = ->(optimized : String) do
          optimized.should contain("call void @llvm.trap(")
          nil
        end
        ir = HeapUpdateProduct.arc_compile(project, output, manifest, "release", optimization,
          expected_allocations: 3, inspect_optimized: inspect)
        ir.should contain("call { i32, i1 } @llvm.sadd.with.overflow.i32(")
        ir.should_not contain("@GC_")
        result = HeapUpdateProduct.arc_run(output)
        result[:signal].should eq(Signal::TRAP), result[:stderr]
        result[:stdout].should be_empty
      end
    end
  end
end
