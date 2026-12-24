require "../support/native_instance_arc_product"

private alias JoinedStackProduct = AdamasV2::SpecSupport::ArcProduct
private STACK_JOINED_PROFILE = "bdwgc-8.2.12-hybrid-stack-v1"
private STACK_JOINED_PROJECT = File.join(__DIR__, "fixtures", "instance-stack-joined")
private STACK_JOINED_OUTPUT  = "17\n17\n38\n13\n40\n15\n"

private def check_joined_stack_optimized(ir : String) : Nil
  ir.should_not contain("@GC_")
  ir.should_not contain("@malloc(")
  ir.should_not contain("@free(")
  ir.should_not contain("@adamas_arc_")
  ir.should_not contain("@adamas_atomic_")
  ir.scan(/call i32 @pthread_create\(/).size.should eq(1)
  ir.scan(/call i32 @pthread_join\(/).size.should eq(1)
end

describe "ProductCompiler joined stack graphs" do
  it "keeps cyclic main-frame objects alive through the worker and join" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("stack-joined") do |scratch|
      manifest = JoinedStackProduct.arc_manifest(scratch, STACK_JOINED_PROFILE)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(STACK_JOINED_PROJECT)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq(STACK_JOINED_OUTPUT)

      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        inspect = ->(optimized : String) do
          check_joined_stack_optimized(optimized)
          nil
        end
        ir = JoinedStackProduct.arc_compile(STACK_JOINED_PROJECT, output, manifest, mode,
          AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership,
          expected_allocations: 4, inspect_optimized: mode == "release" ? inspect : nil)
        check_joined_stack_optimized(ir)
        main = ir.split("define i32 @main() {", 2).last
        main.scan(/alloca i8, i64 (\d+), align 8/).map(&.[1].to_i).should eq([8, 8, 24, 24])
        ir.should contain("store ptr %argument, ptr %method_")
        ir.should contain("load ptr, ptr ")
        worker = ir.split("define internal ptr @adamas_thread_entry(", 2).last.split("\n}", 2).first
        worker.should contain("%worker_getter_result = call ptr ")
        worker.should contain("ptr %worker_getter_result")
        result = JoinedStackProduct.arc_run(output)
        result[:code].should eq(0), result[:stderr]
        result[:stdout].should eq(STACK_JOINED_OUTPUT)
        result[:stderr].should be_empty
      end
    end
  end
end
