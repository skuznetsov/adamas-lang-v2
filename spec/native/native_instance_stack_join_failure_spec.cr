require "../support/native_instance_arc_product"

private alias JoinFailureProduct = AdamasV2::SpecSupport::ArcProduct

# Mutate only the status producer, leaving the emitted error branches intact.
private def inject_stack_join_failure(ir : String, operation : String) : String
  ir.should_not contain("@GC_")
  ir.should_not contain("@malloc(")
  ir.should_not contain("@free(")
  ir.should_not contain("@adamas_arc_")
  ir.should_not contain("@adamas_atomic_")
  ir.scan(/alloca i8,/).size.should eq(2)
  ir.should contain("%allocated_0 = alloca i8, i64 8, align 8")
  ir.should contain("%allocated_1 = alloca i8, i64 8, align 8")
  main = ir.split("define i32 @main() {", 2).last
  main.should contain("store ptr %allocated_1, ptr %worker_context_receiver_slot, align 8")
  create = "  %thread_create_status = call i32 @pthread_create(ptr %worker_handle, ptr null, ptr @adamas_thread_entry, ptr %joined_thread_context)"
  join = "  %thread_join_status = call i32 @pthread_join(ptr %worker_handle_value, ptr null)"
  create_error = "joined_thread_create_error:\n  call void @exit(i32 1)\n  unreachable"
  join_error = "joined_thread_join_error:\n  call void @exit(i32 1)\n  unreachable"
  {create, join, create_error, join_error}.each { |anchor| main.scan(Regex.new(Regex.escape(anchor))).size.should eq(1) }
  main.should contain("br i1 %thread_create_failed, label %joined_thread_create_error, label %joined_thread_created")
  main.should contain("br i1 %thread_join_failed, label %joined_thread_join_error, label %joined_thread_joined")
  main.index!(create).should be < main.index!(create_error)
  main.index!(create_error).should be < main.index!(join)
  main.index!(join).should be < main.index!(join_error)
  main.index!(join_error).should be < main.index!("joined_thread_joined:")
  main.scan(/load i32, ptr %worker_context_result_slot/).size.should eq(1)
  main.should contain("joined_thread_joined:\n  %worker_joined_result = load i32, ptr %worker_context_result_slot")

  if operation == "create"
    ir.sub(create, "  %thread_create_status = add i32 0, 1")
  else
    # Verify the real worker has stopped before simulating a failed join.
    replacement = <<-IR
      %actual_thread_join_status = call i32 @pthread_join(ptr %worker_handle_value, ptr null)
      %actual_thread_join_failed = icmp ne i32 %actual_thread_join_status, 0
      br i1 %actual_thread_join_failed, label %unexpected_real_join_failure, label %inject_join_failure
    unexpected_real_join_failure:
      call void @exit(i32 77)
      unreachable
    inject_join_failure:
      %thread_join_status = add i32 0, 1
    IR
    ir.sub(join, replacement)
  end
end

describe "ProductCompiler stack joined-thread failures" do
  it "exits before reading the result when create or join reports failure" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("stack-join-failure") do |scratch|
      manifest = JoinFailureProduct.arc_manifest(scratch, "bdwgc-8.2.12-hybrid-stack-v1")
      %w(debug release).each do |mode|
        %w(create join).each do |operation|
          output = File.join(scratch, "#{mode}-#{operation}")
          transform = ->(ir : String) { inject_stack_join_failure(ir, operation) }
          JoinFailureProduct.arc_compile(JoinFailureProduct::ARC_THREAD_FIXTURE, output, manifest, mode,
            AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership, transform: transform)
          result = JoinFailureProduct.arc_run(output)
          result[:code].should eq(1), "#{mode} #{operation}: #{result[:stderr]}"
          result[:stdout].should be_empty
          result[:stderr].should be_empty
        end
      end
    end
  end
end
