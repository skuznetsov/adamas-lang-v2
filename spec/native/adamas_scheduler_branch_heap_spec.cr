require "../support/hosted_cleanup"

private module SchedulerBranchHeapSpec
  WORKERS = <<-ADM
    async def consume(bytes : ByteBuffer) : Int32
      bytes.capacity
    end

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

  def self.report(body : String) : AdamasV2::SchedulerHeapExplanation
    source = <<-ADM
      #{WORKERS}
      fun budget(limit : Int32) : Int32
        scope do
          #{body}
        end
      end
      ADM
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("branch-heap") do |dir|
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

describe "G6f conditional-move ByteBuffer heap bounds" do
  it "retains an owner's capacity at an if join when one continuing arm keeps it" do
    report = SchedulerBranchHeapSpec.report <<-ADM
      match ByteBuffer.new(11)
      when ok(bytes)
        if limit > 0
          child = consume(bytes.move)
          await child
        end
        await hold(13)
      else
        -1
      end
      ADM

    report.peak_bytes.should eq(24_i64)
    report.transfers.should eq(1)
    report.evidence.not_nil!.edits.any? { |edit| edit.owner == "bytes" }.should be_false
  end

  it "drops an owner's capacity at a match join when every arm transfers or releases it" do
    report = SchedulerBranchHeapSpec.report <<-ADM
      match ByteBuffer.new(11)
      when ok(bytes)
        match limit > 0
        when true
          child = consume(bytes.move)
          await child
        when false
          bytes.release
        end
        await hold(13)
      else
        -1
      end
      ADM

    report.peak_bytes.should eq(13_i64)
    report.transfers.should eq(1)
  end

  it "restores both slot identity and pending capacity before a later ok arm" do
    report = SchedulerBranchHeapSpec.report <<-ADM
      match ByteBuffer.new(11)
      when ok(first)
        match ByteBuffer.new(17)
        when AllocationError::OutOfMemory(n)
          first.release
          match ByteBuffer.new(5)
          when ok(retry_buffer) then retry_buffer.capacity
          else -5
          end
        when ok(second)
          match ByteBuffer.new(13)
          when ok(third) then first.capacity + second.capacity + third.capacity
          else -13
          end
        else -17
        end
      else -11
      end
      ADM
    report.owner_slots.should eq(3)
    report.peak_bytes.should eq(41_i64)
  end

  it "reuses a parent slot only after all continuing paths relinquish its original owner" do
    source = <<-ADM
      match ByteBuffer.new(11)
      when ok(bytes)
        if limit > 0
          x = bytes.move
        end
        match ByteBuffer.new(13)
        when ok(fresh) then fresh.capacity
        else -1
        end
      else -1
      end
      ADM
    retained = SchedulerBranchHeapSpec.report(source)
    retained.owner_slots.should eq(2)
    retained.peak_bytes.should eq(24_i64)
    consumed = SchedulerBranchHeapSpec.report(source.sub("x = bytes.move", "x = bytes.move\nelse\nbytes.release"))
    consumed.owner_slots.should eq(1)
    consumed.peak_bytes.should eq(13_i64)
  end
end

describe "G6g heap and slot joins at loop and scope exits" do
  {
    "return or cancel"      => {"scope do\nif limit > 0\nbytes.release\nscope.cancel\nend\nreturn 0\nend", 13, 1},
    "break or zero trips"   => {"while limit > 0\nif limit == 1\nbytes.release\nbreak\nend\nnext\nend", 24, 2},
    "only break exits"      => {"while true\nx = bytes.move\nbreak\nend", 13, 1},
    "only cancel exits"     => {"scope do\nuntil false\nx = bytes.move\nscope.cancel\nend\nend", 13, 1},
    "zero trips"            => {"while limit > 0\nx = bytes.move\nbreak\nend", 24, 2},
    "cancel before move"    => {"scope do\nif limit > 0\nscope.cancel\nend\nx = bytes.move\nend", 24, 2},
    "cancel after move"     => {"scope do\nx = bytes.move\nif limit > 0\nscope.cancel\nend\nend", 13, 1},
    "slot reused locally"   => {"scope do\nbytes.release\nmatch ByteBuffer.new(5)\nwhen ok(tmp) then scope.cancel\nelse scope.cancel\nend\nend", 13, 1},
    "inner loop exit"       => {"scope do\nwhile limit > 0\nbytes.release\nscope.cancel\nend\nbytes.release\nend", 13, 1},
    "cancel or fallthrough" => {"scope do\nif limit > 0\nx = bytes.move\nscope.cancel\nend\nbytes.release\nend", 13, 1},
  }.each do |label, example|
    it "charges the original slot precisely for #{label}" do
      body, peak, slots = example
      report = SchedulerBranchHeapSpec.report <<-ADM
        match ByteBuffer.new(11)
        when ok(bytes)
          #{body}
          match ByteBuffer.new(13)
          when ok(fresh) then fresh.capacity
          else -1
          end
        else -1
        end
        ADM
      report.peak_bytes.should eq(peak.to_i64)
      report.owner_slots.should eq(slots)
    end
  end

  it "drains an inner child before reusing a consumed slot on all exits" do
    report = SchedulerBranchHeapSpec.report <<-ADM
      match ByteBuffer.new(11)
      when ok(bytes)
        scope do
          job = consume(bytes.move)
          if limit > 0
            scope.cancel
          end
          await job
        end
        await hold(13)
      else -1
      end
      ADM
    report.transfers.should eq(1)
    report.peak_bytes.should eq(13_i64)
    report.owner_slots.should eq(1)
  end
end
