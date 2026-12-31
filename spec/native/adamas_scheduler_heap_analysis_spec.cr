require "../support/hosted_cleanup"

private module SchedulerHeapAnalysisSpec
  WORKER = <<-ADM
    async def hold(amount : Int32) : Int32
      match ByteBuffer.new(amount)
      when ok(bytes)
        yield_now()
        bytes.capacity
      else
        -1
      end
    end

    ADM

  def self.report(body : String, workers = WORKER) : AdamasV2::SchedulerHeapExplanation
    source = <<-ADM
      #{workers}
      fun budget(limit : Int32) : Int32
        scope do
          #{body}
        end
      end
      ADM
    explain(source)
  end

  def self.explain(source : String) : AdamasV2::SchedulerHeapExplanation
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("heap-analysis") do |dir|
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

describe "scheduler ByteBuffer peak bounds" do
  it "sums simultaneous calls, specializes each argument and retires settled storage" do
    report = SchedulerHeapAnalysisSpec.report <<-ADM
      n = 11
      a = hold(n)
      b = hold(17)
      results = Task.all_settled(a, b)
      await hold(23)
      ADM
    report.peak_bytes.should eq(28_i64)
    report.sites.map(&.capacity_bytes).should eq([23_i64])
    report.transfers.should eq(0)
  end

  it "reuses a joined worker's capacity and ignores unreachable allocation sites" do
    report = SchedulerHeapAnalysisSpec.report <<-ADM
      first = hold(29)
      observed = first.join
      observed + await hold(31)
      ADM
    report.peak_bytes.should eq(31_i64)
    SchedulerHeapAnalysisSpec.report("yield_now()\n0").sites.should be_empty
  end

  it "keeps a conditionally joined child in the bound" do
    report = SchedulerHeapAnalysisSpec.report <<-ADM
      child = hold(7)
      if limit > 0
        await child
      end
      await hold(13)
      ADM
    report.peak_bytes.should eq(20_i64)
  end

  it "keeps an unscoped grandchild live across a join and copies captured scalar bounds" do
    report = SchedulerHeapAnalysisSpec.report <<-ADM
      n = 41
      child = spawn do
        nested = spawn do
          match ByteBuffer.new(n)
          when ok(bytes)
            bytes.capacity
          else
            -1
          end
        end
        0
      end
      await child
      await hold(13)
      ADM
    report.peak_bytes.should eq(54_i64)
  end

  it "counts a local move once and an incoming owner alongside a worker's child" do
    workers = SchedulerHeapAnalysisSpec::WORKER + <<-ADM
      async def receive_buffer(bytes : ByteBuffer) : Int32
        nested = spawn do
          match ByteBuffer.new(17)
          when ok(child_bytes)
            child_bytes.capacity
          else
            -1
          end
        end
        bytes.capacity + await nested
      end

      ADM
    body = <<-ADM
      match ByteBuffer.new(19)
      when ok(bytes)
        next_owner = bytes.move
        child = receive_buffer(next_owner.move)
        await child
      else
        -1
      end
      ADM
    report = SchedulerHeapAnalysisSpec.report(body, workers)
    report.peak_bytes.should eq(36_i64)
    report.transfers.should eq(1)
  end

  it "keeps immutable capacity facts local to their declaring function" do
    workers = SchedulerHeapAnalysisSpec::WORKER + <<-ADM
      async def other() : Int32
        n = 9
        n
      end

      ADM
    SchedulerHeapAnalysisSpec.report("n = 11\nawait hold(n)", workers).peak_bytes.should eq(11_i64)
  end

  it "refuses to publish partial bounds for recursive task graphs" do
    workers = SchedulerHeapAnalysisSpec::WORKER + <<-ADM
      async def chain(amount : Int32) : Int32
        if amount > 0
          scope do
            await chain(amount - 1)
          end
        else
          scope do
            await hold(8)
          end
        end
      end

      ADM
    report = SchedulerHeapAnalysisSpec.report("await chain(limit)", workers)
    report.peak_bytes.should be_nil
    report.reason.should contain("expansion limit")
  end

  it "does not certify a mutable capacity, even through a worker argument" do
    report = SchedulerHeapAnalysisSpec.report <<-ADM
      n = 2
      if limit > 0
        n = limit
      end
      await hold(n)
      ADM
    report.peak_bytes.should be_nil
    report.sites.first.capacity_bytes.should be_nil
  end

  it "charges a draining loop once and bounds escaping iterations by physical slots" do
    body = <<-ADM
      i = 0
      while i < limit
        scope do
          child = hold(33)
          i += await child
        end
      end
      0
      ADM
    SchedulerHeapAnalysisSpec.report(body).peak_bytes.should eq(33_i64)
    repeated = SchedulerHeapAnalysisSpec.report <<-ADM
      i = 0
      while i < limit
        child = hold(33)
        i += 1
      end
      0
      ADM
    repeated.peak_bytes.should eq(64_i64 * 33)
    repeated.reason.should contain("slots")
  end

  it "distinguishes a serial await from a back edge that can skip its join" do
    direct = SchedulerHeapAnalysisSpec.report <<-ADM
      i = 0
      while i < limit
        i += await hold(33)
      end
      i
      ADM
    direct.peak_bytes.should eq(33_i64)
    skipped = SchedulerHeapAnalysisSpec.report <<-ADM
      i = 0
      while i < limit
        t = hold(33)
        i += 1
        if i == 2
          next
        end
        await t
      end
      i
      ADM
    skipped.peak_bytes.should eq(64_i64 * 33)
  end

  it "charges the requested limit of a short read and keeps the owner live during a launch" do
    source = <<-ADM
      #{SchedulerHeapAnalysisSpec::WORKER}
      async def read_some(feed : BorrowedInt32) : Int32 fails (AllocationError | ReadError)
        bytes = try await feed.read(47)
        scope do
          task = hold(11)
          bytes.size + await task
        end
      end
      fun read_budget(feed : BorrowedInt32) : Int32
        scope do
          match await read_some(feed)
          when ok(n) then n
          else -1
          end
        end
      end
      ADM
    report = SchedulerHeapAnalysisSpec.explain(source)
    report.peak_bytes.should eq(58_i64)
    report.sites.map(&.operation).should eq(["ByteBuffer.new", "read"])
  end

  it "keeps exact reads and loop reuse in the transfer fixture's peak" do
    source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/owned_transfer.adm"))
    report = SchedulerHeapAnalysisSpec.explain(source)
    report.peak_bytes.should eq(9_i64)
    report.transfers.should eq(2)
    report.sites.map(&.capacity_bytes).should eq([9_i64, 2_i64, 5_i64])
  end

  it "widens parallel capacity arithmetic before addition" do
    report = SchedulerHeapAnalysisSpec.report <<-ADM
      a = hold(2147483647)
      b = hold(2147483647)
      await a
      await b
      ADM
    report.peak_bytes.should eq(4294967294_i64)
  end
end
