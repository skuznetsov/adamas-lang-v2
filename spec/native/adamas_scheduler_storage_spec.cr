require "../support/hosted_cleanup"

private def scheduler_storage(source : String) : AdamasV2::SchedulerExplanation
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("scheduler-storage") do |dir|
    root = File.join(dir, "main.adm")
    File.write(root, source)
    target = "aarch64-unknown-linux-gnu"
    manifest = File.expand_path("../../tools/native/linux-aarch64.json", __DIR__)
    snapshot = AdamasV2::SpecSupport::HostedCleanup.session(dir, project: true).run(root_path: root, target: target)
    result = AdamasV2::NativeSliceCompiler.new(manifest, scheduler_explain: true)
      .compile(snapshot, File.join(dir, "out"), target, "release")
    result.success?.should be_true, result.diagnostic.try(&.message)
    report = result.explanation.not_nil!
    report.no_alloc?.should be_true
    report
  end
end

describe "static native scheduler storage" do
  it "charges the same nested worker and channel once per activation" do
    report = scheduler_storage(<<-ADM)
      def leaf(queue : Channel(Int32)) : Int32 no alloc
        queue.send(1)
        1
      end

      def worker() : Int32 no alloc
        scope do
          queue = Channel(Int32).new(1)
          child = spawn leaf(queue)
          value = queue.receive
          child.join + value
        end
      end

      fun total() : Int32 no alloc
        scope do
          first = spawn worker()
          second = spawn worker()
          first.join + second.join
        end
      end
      ADM
    report.memory.task_capacity.should eq(5)
    report.memory.pool_bytes.should eq(2 * 4)
  end

  it "charges dynamic capacity at the legal maximum and rounds up the shared read buffer" do
    {"capacity" => 64, "3" => 3}.each do |operand, words|
      report = scheduler_storage(<<-ADM)
        fun pooled(capacity : Int32, feed : BorrowedInt32) : Int32 no alloc
          queue = Channel(Int32).new(#{operand})
          buffer = StaticArray(UInt8, 5).uninitialized
          queue.send(7)
          queue.receive + (await feed.read_into(buffer))
        end
        ADM
      report.memory.pool_bytes.should eq((words + 2) * 4)
    end
  end

  it "sizes fixed buffers in bytes, rounded up to the last pool word" do
    {4096, 4097, 16383, 16384}.each do |capacity|
      report = scheduler_storage(<<-ADM)
        fun wide(feed : BorrowedInt32) : Int32 no alloc
          buffer = StaticArray(UInt8, #{capacity}).uninitialized
          await feed.read_into(buffer)
        end
        ADM
      report.memory.pool_bytes.should eq((capacity + 3) // 4 * 4)
      report.heap.not_nil!.peak_bytes.should eq(0)
    end
  end

  it "keeps a wide channel element even when it is never sent or assigned" do
    fields = Array.new(64) { |i| "@v#{i} : Int32" }.join(", ")
    report = scheduler_storage(<<-ADM)
      struct WideMessage
        def initialize(#{fields})
        end
      end

      fun wide() : Int32 no alloc
        scope do
          queue = Channel(WideMessage).new(1)
          queue.close
        end
        42
      end
      ADM
    report.memory.pool_bytes.should eq(64 * 4)
    report.memory.frame_capacity_words.should eq(64)
    report.frame_words.should be < report.memory.frame_capacity_words
  end

  it "counts repeated launches in a loop condition and restores their descendants' pool limit" do
    report = scheduler_storage(<<-ADM)
      def inspect_item(i : Int32) : Int32 no alloc
        channel = Channel(Int32).new(3)
        channel.close
        i
      end

      fun count_up(count : Int32) : Int32 no alloc
        i = 0
        while spawn(inspect_item(i)).join < count
          i += 1
        end
        i
      end
      ADM
    report.memory.task_capacity.should eq(64)
    report.memory.pool_bytes.should eq(4096 * 4)
    report.memory.frame_capacity_words.should eq(report.frame_words)
  end

  it "counts unscoped launches through the original limit even when each joins before the next" do
    source = <<-ADM
      fun sequential(count : Int32) : Int32 no alloc
        i = 0
        while i < count
          child = spawn do
            1
          end
          i += child.join
        end
        i
      end
      ADM
    scheduler_storage(source).memory.task_capacity.should eq(64)
    client = <<-C
      #include "scalar_export.h"
      int main(void) {
        struct sequential_result out;
        if (sequential(63, &out) || out.value != 63 || out.cleanup) return 1;
        if (sequential(64, &out) != SEQUENTIAL_LIMIT || out.value || out.detail || out.cleanup) return 2;
        return sequential(1, &out) || out.value != 1;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client, scheduler_selectors: [] of Int32)
  end
end
