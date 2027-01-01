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

  def self.report(body : String, extra : String = "") : AdamasV2::SchedulerHeapExplanation
    source = <<-ADM
      #{WORKERS}#{extra}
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

private def refill_report(body : String, result : String = "p.left.capacity + p.right.capacity")
  worker = <<-ADM
    struct Pair(T)
      getter left : T
      getter right : T
      def initialize(@left : T, @right : T)
      end
    end
    async def refill(limit : Int32) : Int32 fails AllocationError
      scope do
        p = Pair(ByteBuffer).new((try ByteBuffer.new(11)), (try ByteBuffer.new(17)))
        i = 0
        #{body}
        #{result}
      end
    end
    ADM
  SchedulerBranchHeapSpec.report("match await refill(limit)\nwhen ok(n) then n\nelse -1\nend", worker)
end

describe "G6h heap bounds after a field refill" do
  it "accounts for a larger field at the top of the next iteration even with an immediate join" do
    report = refill_report <<-ADM
      while i < limit
        tmp = try ByteBuffer.new(40)
        tmp.release
        await consume(p.left.move)
        p.left = try ByteBuffer.new(29)
        i += 1
      end
      ADM
    report.peak_bytes.should eq(86_i64)
    report.owner_slots.should eq(3)
    report.transfers.should eq(1)
  end

  it "keeps both generations live while the old owner is in a local" do
    report = refill_report <<-ADM
      while i < limit
        old = p.left.move
        p.left = try ByteBuffer.new(29)
        i += 1
      end
      ADM
    report.peak_bytes.should eq(75_i64)
    report.owner_slots.should eq(3)
  end

  it "includes the replacement after the loop and preserves unknown capacities" do
    loop_body = <<-ADM
      while i < limit
        p.left.release
        p.left = try ByteBuffer.new(29)
        i += 1
      end
      fresh = try ByteBuffer.new(5)
      ADM
    refill_report(loop_body).peak_bytes.should eq(51_i64)
    refill_report(loop_body.sub("new(29)", "new(limit)")).peak_bytes.should be_nil
  end

  it "propagates the new capacity across scope cancellation and branch restoration" do
    report = refill_report <<-ADM
      scope do
        if limit > 0
          p.left.release
          p.left = try ByteBuffer.new(29)
          scope.cancel
        end
      end
      fresh = try ByteBuffer.new(41)
      ADM
    report.peak_bytes.should eq(87_i64)
  end

  it "resolves a cyclic exchange between two fields without introducing an extra allocation" do
    report = refill_report <<-ADM
      while i < limit
        tmp = p.left.move
        p.left = p.right.move
        p.right = tmp.move
        i += 1
      end
      fresh = try ByteBuffer.new(5)
      ADM
    report.peak_bytes.should eq(39_i64)
    report.sites.size.should eq(3)
  end

  it "removes the empty field and its sibling on whole release" do
    report = refill_report(<<-ADM, "fresh.capacity")
      p.left.release
      p.left = try ByteBuffer.new(19)
      p.left.release
      p.release
      fresh = try ByteBuffer.new(41)
      ADM
    report.peak_bytes.should eq(41_i64)
  end

  it "needs no extra descriptor for a direct release and fresh allocation" do
    report = refill_report("p.left.release\np.left = try ByteBuffer.new(29)")
    report.owner_slots.should eq(2)
    report.peak_bytes.should eq(46_i64)
  end
end

private def subtree_report(body : String, result : String = "w.item.left.capacity + w.item.right.capacity")
  workers = <<-ADM
    struct Pair(T)
      getter left : T
      getter right : T
      def initialize(@left : T, @right : T)
      end
    end
    struct Box(T)
      getter item : T
      def initialize(@item : T)
      end
    end
    async def take(item : Pair(ByteBuffer)) : Int32
      item.left.capacity + item.right.capacity
    end
    async def replace(limit : Int32) : Int32 fails AllocationError
      scope do
        pair = Pair(ByteBuffer).new((try ByteBuffer.new(11)), (try ByteBuffer.new(17)))
        w = Box(Pair(ByteBuffer)).new(pair.move)
        i = 0
        #{body}
        #{result}
      end
    end
    ADM
  SchedulerBranchHeapSpec.report("match await replace(limit)\nwhen ok(n) then n\nelse -1\nend", workers)
end

describe "G6i nested replacement heap accounting" do
  it "retains both generations through the last constructor argument" do
    report = subtree_report <<-ADM
      while i < limit
        old = w.item.left.move
        w.item = Pair(ByteBuffer).new((try ByteBuffer.new(23)), (try ByteBuffer.new(29)))
        i += 1
      end
      ADM
    # On trip two the old 23 and 29 are both live with both new buffers.
    report.peak_bytes.should eq(104_i64)
    report.owner_slots.should eq(5)
    report.sites.size.should eq(4)
  end

  it "widens both fields across a branch and removes all staged slots at commit" do
    body = <<-ADM
      while i < limit
        tmp = try ByteBuffer.new(50)
        tmp.release
        if i == 0
          w.item.left.release
          w.item = Pair(ByteBuffer).new((try ByteBuffer.new(23)), (try ByteBuffer.new(29)))
        end
        i += 1
      end
      ADM
    report = subtree_report(body)
    report.peak_bytes.should eq(102_i64)
    report.owner_slots.should eq(4)
    subtree_report(body.sub("new(29)", "new(limit)")).peak_bytes.should be_nil
  end

  it "performs a whole transfer with a fresh replacement and no stale capacity" do
    report = subtree_report(<<-ADM, "n + tmp.capacity")
      w.item.left.release
      w.item = Pair(ByteBuffer).new((try ByteBuffer.new(23)), (try ByteBuffer.new(13)))
      n = await take(w.item.move)
      tmp = try ByteBuffer.new(59)
      ADM
    report.transfers.should eq(2)
    report.peak_bytes.should eq(59_i64)
  end

  it "keeps move cycles finite when a replacement consumes a survivor" do
    report = subtree_report <<-ADM
      while i < limit
        old = w.item.left.move
        w.item = Pair(ByteBuffer).new(w.item.right.move, old.move)
        i += 1
      end
      tail = try ByteBuffer.new(31)
      ADM
    report.peak_bytes.should eq(65_i64)
    report.sites.size.should eq(3)
  end
end

describe "G6j root replacement budgets" do
  it "retains the previous generation when staging a replacement in a loop" do
    body = <<-ADM
      while i < limit
        old = p.move
        p = Pair(ByteBuffer).new((try ByteBuffer.new(23)), (try ByteBuffer.new(29)))
        i += 1
      end
      ADM
    report = refill_report(body)
    report.peak_bytes.should eq(104_i64)
    report.owner_slots.should eq(6)
    refill_report(body.sub("new(29)", "new(limit)")).peak_bytes.should be_nil
  end

  it "does not reserve the first binding just because a sibling declares the same name" do
    report = refill_report(<<-ADM, "n")
      n = 0
      if limit > 0
        same = p.move
        old = same.move
        n = old.left.capacity
      else
        same = p.move
        n = same.right.capacity
      end
      ADM
    report.owner_slots.should eq(2)
    report.peak_bytes.should eq(28_i64)
  end
end

describe "G6j release and move budgets" do
  it "charges the old generation in a worker until join" do
    body = <<-ADM
      job = take(w.item.move)
      replacement = Pair(ByteBuffer).new((try ByteBuffer.new(5)), (try ByteBuffer.new(7)))
      w = Box(Pair(ByteBuffer)).new(replacement.move)
      n = await job
      ADM
    # Keep the original field capacities larger, so the old generation
    # dominates even when the write index widens each leaf.
    report = subtree_report(body, "n + w.item.left.capacity")
    report.peak_bytes.should eq(40_i64)
    report.transfers.should eq(2)
  end

  it "clears both generations before an unrelated allocation" do
    report = refill_report(<<-ADM, "tail.capacity")
      p.release
      p = Pair(ByteBuffer).new((try ByteBuffer.new(23)), (try ByteBuffer.new(29)))
      p.release
      tail = try ByteBuffer.new(59)
      ADM
    report.peak_bytes.should eq(59_i64)
    report.owner_slots.should eq(4)
  end

  it "only charges the initial payloads during a repeated permutation" do
    body = <<-ADM
      while i < limit
        old = p.left.move
        p = Pair(ByteBuffer).new(p.right.move, old.move)
        i += 1
      end
      ADM
    report = refill_report(body)
    report.peak_bytes.should eq(28_i64)
    report.sites.size.should eq(2)
    # A later allocation observes both widened capacities.
    refill_report(body + "\ntail = try ByteBuffer.new(31)").peak_bytes.should eq(65_i64)
  end
end

describe "G6k conditional root heap accounting" do
  it "charges possible survivors during staging and forgets them at commit" do
    body = <<-ADM
      if limit > 0
        old = p.left.move
      else
        old = p.right.move
      end
      p = Pair(ByteBuffer).new((try ByteBuffer.new(23)), (try ByteBuffer.new(29)))
      ADM
    report = refill_report(body)
    report.peak_bytes.should eq(104_i64)
    report.sites.size.should eq(4)
    report.owner_slots.should eq(4)
    refill_report(body.sub("new(29)", "new(limit)")).peak_bytes.should be_nil
    tail = body + "\np.release\ntail = try ByteBuffer.new(131)"
    refill_report(tail, "tail.capacity").peak_bytes.should eq(131_i64)
  end
end

describe "G6l conditional subtree heap accounting" do
  it "keeps possible survivors charged through the last staged operand across repeats" do
    body = <<-ADM
      while i < limit
        if i == 0
          old = w.item.left.move
        else
          old = w.item.right.move
        end
        w.item = Pair(ByteBuffer).new((try ByteBuffer.new(23)), (try ByteBuffer.new(29)))
        i += 1
      end
      ADM
    report = subtree_report(body)
    report.peak_bytes.should eq(104_i64)
    report.sites.size.should eq(4)
    report.owner_slots.should eq(4)
    subtree_report(body.sub("new(29)", "new(limit)")).peak_bytes.should be_nil
    subtree_report(body + "\nw.release\ntail = try ByteBuffer.new(131)", "tail.capacity").peak_bytes.should eq(131_i64)
  end
end
