require "../support/native_instance_arc_product"
require "../support/native_instance_program"

private alias UpdateStackProduct = AdamasV2::SpecSupport::ArcProduct
private UPDATE_PROFILE = "bdwgc-8.2.12-hybrid-stack-v1"
private UPDATE_PROJECT = File.join(__DIR__, "fixtures", "instance-stack-update")
private UPDATE_OUTPUT  = "-2147483648\n-2147483646\n-2147483642\n107\n"

private def check_update_stack(ir : String) : Nil
  ir.should_not contain("@GC_")
  ir.should_not contain("@malloc(")
  ir.should_not contain("@free(")
  ir.should_not contain("@adamas_arc_")
  ir.should_not contain("@adamas_atomic_")
end

describe "ProductCompiler stack scalar updates" do
  it "traps on a checked update before returning the new value" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("stack-update-overflow") do |scratch|
      manifest = UpdateStackProduct.arc_manifest(scratch, UPDATE_PROFILE)
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      source = File.read(File.join(UPDATE_PROJECT, "main.cr"))
      source.includes?("@value &+ delta").should be_true
      File.write(File.join(project, "main.cr"), source.sub("@value &+ delta", "@value + delta"))
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        inspect = ->(optimized : String) do
          optimized.should contain("call void @llvm.trap(")
          nil
        end
        ir = UpdateStackProduct.arc_compile(project, output, manifest, mode,
          AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership,
          expected_allocations: 2, inspect_optimized: mode == "release" ? inspect : nil)
        check_update_stack(ir)
        ir.should match(/call \{ i32, i1 \} @llvm\.sadd\.with\.overflow\.i32\(.*?br i1 .*?store i32 %/m)
        result = UpdateStackProduct.arc_run(output)
        result[:signal].should eq(Signal::TRAP), result[:stderr]
        result[:stdout].should be_empty
      end
    end
  end

  it "allows main to update before and after a joined borrow but refuses a worker write" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("stack-update-join") do |scratch|
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      source = <<-CRYSTAL
        class Counter
          def initialize(@value : ::Int32)
          end

          def advance(delta : ::Int32) : ::Int32
            @value = @value &+ delta
            @value
          end

          def read(delta : ::Int32) : ::Int32
            @value &+ delta
          end
        end

        counter = Counter.new(11)
        same = counter
        puts(same.advance(2))
        result = 0
        ::Thread.new { result = counter.read(5) }.join
        puts(result)
        puts(same.advance(3))
        CRYSTAL
      path = File.join(project, "main.cr")
      File.write(path, source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("13\n18\n16\n")
      stack = UpdateStackProduct.arc_manifest(scratch, UPDATE_PROFILE)
      output = File.join(scratch, "joined")
      inspect = ->(ir : String) { check_update_stack(ir) }
      ir = UpdateStackProduct.arc_compile(project, output, stack, "release",
        AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership, inspect_optimized: inspect)
      check_update_stack(ir)
      ir.should contain("@pthread_join(")
      result = UpdateStackProduct.arc_run(output)
      result[:code].should eq(0), result[:stderr]
      result[:stdout].should eq(oracle[:stdout])
      result[:stderr].should be_empty

      File.write(path, source.sub("counter.read(5)", "counter.advance(5)"))
      expect_raises(Exception, /program rejected: UnsupportedJoinedThreadWorker/) do
        AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "stack-worker-write")
      end
    end
  end

  it "preserves wrapping updates through aliases and keeps separate objects independent" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("stack-update") do |scratch|
      stack = UpdateStackProduct.arc_manifest(scratch, UPDATE_PROFILE)
      arc_scratch = File.join(scratch, "arc-profile")
      Dir.mkdir(arc_scratch)
      arc = UpdateStackProduct.arc_manifest(arc_scratch)
      observer = AdamasV2::SpecSupport::NativeInstanceBridge.compile_probe_host(scratch,
        UpdateStackProduct::ARC_OBSERVER, UpdateStackProduct::ARC_PRODUCT_MANIFEST)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(UPDATE_PROJECT)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq(UPDATE_OUTPUT)

      %w(debug release).each do |mode|
        output = File.join(scratch, "stack-#{mode}")
        inspect = ->(optimized : String) do
          check_update_stack(optimized)
          nil
        end
        ir = UpdateStackProduct.arc_compile(UPDATE_PROJECT, output, stack, mode,
          AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership,
          expected_allocations: 2, inspect_optimized: mode == "release" ? inspect : nil)
        check_update_stack(ir)
        main = ir.split("define i32 @main() {", 2).last
        main.scan(/alloca i8, i64 8, align 8/).size.should eq(2)
        ir.should contain("load i32, ptr ")
        ir.should match(/store i32 %[^,]+, ptr /)
        ir.should match(/add i32 /)
        result = UpdateStackProduct.arc_run(output)
        result[:code].should eq(0), result[:stderr]
        result[:stdout].should eq(oracle[:stdout])
        result[:stderr].should be_empty

        { {stack, AdamasV2::NativeInstanceOptimizationMode::Direct},
         {arc, AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership} }.each do |manifest, optimization|
          heap = File.join(scratch, "heap-#{optimization}-#{mode}")
          transform = ->(original : String) do
            UpdateStackProduct.arc_instrument(original, optimization.direct?, false, local_aliases: 1, second_aliases: 0)
          end
          heap_ir = UpdateStackProduct.arc_compile(UPDATE_PROJECT, heap, manifest, mode, optimization,
            transform: transform, observer: observer)
          heap_ir.should_not contain("alloca i8,")
          result = UpdateStackProduct.arc_run(heap)
          result[:code].should eq(0), result[:stderr]
          result[:stdout].should eq(oracle[:stdout])
          result[:stderr].should be_empty
        end
      end
    end
  end
end
