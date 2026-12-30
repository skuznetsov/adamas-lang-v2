require "../spec_helper"

private def scheduler_memory_layout_span : AdamasV2::SourceSpan
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("scheduler-memory-layout", "mem://scheduler-memory-layout/root", "root"),
    "x".to_slice,
  )
  AdamasV2::SourceSpan.new(revision, 0_i64, 1_i64)
end

private def scheduler_memory_layout_llvm(
  run : String = "65536",
  task : String = "256",
  task_capacity : String = "64",
  frame_capacity : String = "64",
  pool : String = "16384",
) : String
  <<-LLVM
    target triple = "x86_64-unknown-linux-gnu"
    target datalayout = "e-m:e-p:64:64-i64:64-n32:64-S128"
    @adamas_layout_run_bytes = dso_local constant i64 #{run}, align 8
    @adamas_layout_task_bytes = dso_local constant i64 #{task}, align 8
    @adamas_layout_task_capacity = dso_local constant i64 #{task_capacity}, align 8
    @adamas_layout_frame_capacity_words = dso_local constant i64 #{frame_capacity}, align 8
    @adamas_layout_pool_bytes = dso_local constant i64 #{pool}, align 8
    LLVM
end

describe AdamasV2::SchedulerMemoryLayout do
  it "parses only the named target constants" do
    llvm = scheduler_memory_layout_llvm("65536", "512", "64", "64", "16384")
    layout = AdamasV2::SchedulerMemoryLayout.from_llvm!(
      llvm,
      llvm,
      scheduler_memory_layout_span,
    )

    layout.run_bytes.should eq(65536)
    layout.task_bytes.should eq(512)
    layout.task_capacity.should eq(64)
    layout.frame_capacity_words.should eq(64)
    layout.pool_bytes.should eq(16384)
  end

  it "refuses missing and unrepresentable metadata" do
    span = scheduler_memory_layout_span
    original = scheduler_memory_layout_llvm
    missing = original.lines.reject(&.starts_with?("@adamas_layout_pool_bytes =")).join("\n")
    expect_raises(Exception, /malformed LLVM metadata/) do
      AdamasV2::SchedulerMemoryLayout.from_llvm!(missing, original, span)
    end

    {scheduler_memory_layout_llvm(run: "8192"), scheduler_memory_layout_llvm(task: "128"),
     scheduler_memory_layout_llvm(task_capacity: "2147483647")}.each do |inconsistent|
      expect_raises(Exception, /malformed LLVM metadata/) do
        AdamasV2::SchedulerMemoryLayout.from_llvm!(inconsistent, original, span)
      end
    end

    oversized = scheduler_memory_layout_llvm(run: "2147483648")
    expect_raises(Exception, /malformed LLVM metadata/) do
      AdamasV2::SchedulerMemoryLayout.from_llvm!(oversized, original, span)
    end

    duplicate = "#{original}\n@adamas_layout_run_bytes = dso_local constant i64 8192, align 8\n"
    expect_raises(Exception, /malformed LLVM metadata/) do
      AdamasV2::SchedulerMemoryLayout.from_llvm!(duplicate, original, span)
    end
  end

  it "refuses a witness from another target" do
    original = scheduler_memory_layout_llvm
    different = original.sub("x86_64-unknown-linux-gnu", "aarch64-unknown-linux-gnu")
    expect_raises(Exception, /target triple differs/) do
      AdamasV2::SchedulerMemoryLayout.from_llvm!(
        different,
        original,
        scheduler_memory_layout_span,
      )
    end

    different_layout = original.sub("e-m:e-p:64:64-i64:64-n32:64-S128", "e-p:32:32")
    expect_raises(Exception, /target datalayout differs/) do
      AdamasV2::SchedulerMemoryLayout.from_llvm!(different_layout, original, scheduler_memory_layout_span)
    end

    missing_layout = original.lines.reject(&.starts_with?("target datalayout =")).join("\n")
    expect_raises(Exception, /missing or ambiguous target datalayout/) do
      AdamasV2::SchedulerMemoryLayout.from_llvm!(missing_layout, original, scheduler_memory_layout_span)
    end

    ambiguous_target = "#{original}\ntarget triple = \"x86_64-unknown-linux-gnu\"\n"
    expect_raises(Exception, /missing or ambiguous target triple/) do
      AdamasV2::SchedulerMemoryLayout.from_llvm!(original, ambiguous_target, scheduler_memory_layout_span)
    end
  end
end
