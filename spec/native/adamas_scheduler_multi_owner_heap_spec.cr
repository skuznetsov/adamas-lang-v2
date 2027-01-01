require "../support/hosted_cleanup"

private module SchedulerMultiOwnerHeapSpec
  PAIR = <<-ADM
    struct Pair(T)
      getter left : T
      getter right : T
      def initialize(@left : T, @right : T)
      end
    end

    ADM

  def self.explain(source : String) : AdamasV2::SchedulerHeapExplanation
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("multi-owner-heap") do |dir|
      root = File.join(dir, "budget.adm")
      File.write(root, source)
      snapshot = AdamasV2::SpecSupport::HostedCleanup.session(dir).run(root_path: root)
      snapshot.readiness.ready_for_semantic_phase?.should be_true, snapshot.diagnostics.first?.try(&.message)
      compiler = AdamasV2::NativeSliceCompiler.new(AdamasV2::SpecSupport.toolchain_manifest_path, scheduler_explain: true)
      result = compiler.compile(snapshot, File.join(dir, "out"), AdamasV2::PinnedCrystalProfileLock::TARGET, "release")
      result.success?.should be_true, result.diagnostic.try(&.message)
      result.explanation.not_nil!.heap.not_nil!
    end
  end
end

describe "scheduler multi-owner ByteBuffer heap bounds" do
  it "retires a matched owner without overwriting a still-live sibling's capacity" do
    source = <<-ADM
      async def build() : Int32 fails AllocationError
        a = try ByteBuffer.new(11)
        extra = 0
        match ByteBuffer.new(17)
        when ok(b) then extra = b.capacity
        else extra = -1
        end
        c = try ByteBuffer.new(29)
        a.capacity + c.capacity + extra
      end

      fun exercise() : Int32
        scope do
          match await build()
          when ok(n) then n
          else -1
          end
        end
      end
      ADM
    report = SchedulerMultiOwnerHeapSpec.explain(source)
    report.peak_bytes.should eq(40_i64)
    report.owner_slots.should eq(2)
  end

  it "keeps a parent sibling live alongside a moved field and the worker allocation" do
    source = SchedulerMultiOwnerHeapSpec::PAIR + <<-ADM
      async def inspect(bytes : ByteBuffer) : Int32
        nested = spawn do
          match ByteBuffer.new(17)
          when ok(child_bytes) then child_bytes.capacity
          else -1
          end
        end
        bytes.capacity + await nested
      end

      async def build() : Int32 fails AllocationError
        scope do
          a = try ByteBuffer.new(11)
          b = try ByteBuffer.new(19)
          p = Pair(ByteBuffer).new(b.move, a.move)
          part = p.left.move
          child = inspect(part.move)
          value = await child
          p.right.capacity
          p.release
          value
        end
      end

      fun exercise() : Int32
        scope do
          match await build()
          when ok(n) then n
          else -1
          end
        end
      end
      ADM

    report = SchedulerMultiOwnerHeapSpec.explain(source)
    report.peak_bytes.should eq(47_i64)
    report.transfers.should eq(1)
  end

  it "preserves the ordered capacities when a whole two-owner struct moves" do
    source = SchedulerMultiOwnerHeapSpec::PAIR + <<-ADM
      async def inspect_pair(pair : Pair(ByteBuffer)) : Int32
        nested = spawn do
          match ByteBuffer.new(7)
          when ok(child_bytes) then child_bytes.capacity
          else -1
          end
        end
        pair.left.capacity + pair.right.capacity + await nested
      end

      async def build() : Int32 fails AllocationError
        scope do
          a = try ByteBuffer.new(11)
          b = try ByteBuffer.new(19)
          p = Pair(ByteBuffer).new(b.move, a.move)
          await inspect_pair(p.move)
        end
      end

      fun exercise() : Int32
        scope do
          match await build()
          when ok(n) then n
          else -1
          end
        end
      end
      ADM

    report = SchedulerMultiOwnerHeapSpec.explain(source)
    report.peak_bytes.should eq(37_i64)
    report.transfers.should eq(2)
  end

  it "bounds repeated launches by task slots, owner slots and the largest capacity" do
    source = SchedulerMultiOwnerHeapSpec::PAIR + <<-ADM
      async def consume(pair : Pair(ByteBuffer)) : Int32
        pair.left.capacity + pair.right.capacity
      end

      async def build(limit : Int32) : Int32 fails AllocationError
        scope do
          i = 0
          while i < limit
            a = try ByteBuffer.new(11)
            b = try ByteBuffer.new(19)
            p = Pair(ByteBuffer).new(b.move, a.move)
            child = consume(p.move)
            i += 1
          end
          0
        end
      end

      fun exercise() : Int32
        scope do
          match await build(2)
          when ok(n) then n
          else -1
          end
        end
      end
      ADM

    report = SchedulerMultiOwnerHeapSpec.explain(source)
    report.peak_bytes.should eq(64_i64 * 2 * 19)
    report.reason.should contain("owner slots")
    report.transfers.should eq(2)
  end
end
