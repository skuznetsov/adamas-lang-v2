require "./root_loan_input"
require "./root_loan_workloads"

# Build and check one immutable input per process before starting the clocks.
module RootLoanPlanning
  private alias Lifetime = AdamasV2::NativeInstanceRootLifetime

  private def self.layout(plan)
    AdamasV2::NativeInstanceOptimizationSchedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::Direct)
  end

  # For these sources replay visits 27, 15 and 9 nodes in the three
  # factories and six alternative receivers in the final reads. Every
  # eligible request hits the newest lender on its first candidate.
  private def self.expected_prefix(family, groups)
    widths = {"chain" => [4, 2, 1], "fragmented" => [2, 1], "striped" => [1]}[family]
    remaining = 4096 - 57 * groups
    return if remaining < 0
    count = 0
    groups.times do
      widths.each do |width|
        remaining -= 3 + 2 * width
        return count if remaining < 0
        count += width
      end
    end
    count
  end

  private def self.check(plan, family, groups, schedule, result, version)
    raise "wrong logical size" unless plan.root_slot_count == 15 * groups + 1
    graph = AdamasV2::NativeInstanceGraphLifetime.analyze(plan)
    full = {"chain" => 7, "fragmented" => 3, "striped" => 1}[family] * groups
    expected = version == "v10" ? expected_prefix(family, groups) : full
    if graph.nil?
      raise "lost completed replay" if version == "v10" && expected
      raise "incomplete fallback" unless schedule == Lifetime.analyze(plan, max_choice_visits: 0)
    else
      raise "graph schedule changed" unless graph == schedule
      raise "partial branches" unless schedule.branch_releases.size == 3 * groups
      raise "expected #{expected} loans, got #{schedule.loans.size}" unless schedule.loans.size == expected
      # All logical allocations survive Direct. Check actual gaps in both
      # arms of every wide call before attributing costs to fragmentation.
      expected_runs = {"chain" => 1, "fragmented" => 2, "striped" => 4}[family]
      wide = plan.program.invocations.select { |call| call.method_ir.method.name == "wide" }
      raise "wrong factory count" unless wide.size == groups
      wide.each do |call|
        arms = schedule.branch_releases[call.result_id]
        raise "missing arm" unless arms.size == 2
        arms.each_value do |slots|
          raise "unexpected drop count" unless slots.size == 4
          runs = 1 + (1...slots.size).count { |i| slots[i] != slots[i - 1] + 1 }
          raise "unexpected fragmentation" unless runs == expected_runs
        end
      end
    end
    unless result.physical_root_count == plan.root_slot_count - schedule.loans.size &&
           (0...plan.root_slot_count).all? { |i| result.borrowed_root?(i) == schedule.loans.has_key?(i) }
      raise "packing did not publish the expected loans"
    end
    return "v4-fallback" unless graph
    schedule.loans.size == full ? version : "v10-prefix"
  end

  # Compare the actual assignments, including each arm, across revisions.
  private def self.fingerprint(plan, schedule, result)
    slots = Array.new(plan.root_slot_count) { |i| result.projected_root_slot(i) }
    loans = schedule.loans.map do |slot, loan|
      donors = result.borrowed_roots(loan.result_id).not_nil![slot]
      raise "published donors differ" unless donors == loan.donors
      {slot, loan.result_id, donors}
    end
    Digest::SHA256.hexdigest({slots, loans, schedule.releases, schedule.branch_releases}.to_json)
  end

  private def self.count(value : AdamasV2::NativeInstanceRootSchedule)
    value.loans.size + value.branch_releases.size
  end

  private def self.count(value : AdamasV2::NativeInstanceOptimizationResult)
    value.physical_root_count
  end

  private def self.measure(groups, reference : T, & : -> T) forall T
    iterations = 1_024 // groups
    expected = count(reference)
    GC.collect
    # Discard two warm-up batches. Leave automatic collections enabled.
    samples = Array.new(13) do
      checksum = 0
      collections = GC.prof_stats.gc_no
      before = GC.stats.total_bytes
      start = Time.instant
      iterations.times { checksum += count(yield) }
      elapsed = start.elapsed
      allocated = GC.stats.total_bytes - before
      collected = GC.prof_stats.gc_no - collections
      raise "unstable planner output" unless checksum == expected * iterations
      {us: elapsed.total_microseconds / iterations, bytes: allocated / iterations, collections: collected}
    end.skip(2)
    {
      iterations:             iterations,
      median_us:              samples.map(&.[:us]).sort[5],
      median_allocated_bytes: samples.map(&.[:bytes]).sort[5],
      samples:                samples,
    }
  end

  # Amortize Boehm's block granularity over many strongly reachable outputs
  # sharing one input. This estimate is separate from the timing batches.
  private def self.retained(groups, reference : T, & : -> T) forall T
    copies = 1_024 // groups
    held = Array(T).new(copies)
    GC.collect
    before = GC.stats
    copies.times { held << yield }
    GC.collect
    after = GC.stats
    raise "inconsistent retained results" unless held.all? { |v| count(v) == count(reference) }
    used = (after.heap_size - after.free_bytes).to_i64 - (before.heap_size - before.free_bytes).to_i64
    {copies: copies, estimated_bytes: used / copies}
  end

  def self.run(family, groups, manifest, version)
    raise "expected 1..128 groups" unless (1..128).includes?(groups)
    policy_id = {
      "v9"  => "registered-static-root-table-chain-reuse-v9",
      "v10" => "registered-static-root-table-prefix-reuse-v10",
    }[version]
    plan = RootLoanInput.build(RootLoanWorkloads.source(family, groups), manifest, policy_id)
    schedule = Lifetime.analyze(plan).not_nil!
    result = layout(plan)
    policy = check(plan, family, groups, schedule, result, version)
    analysis = measure(groups, schedule) { Lifetime.analyze(plan).not_nil! }
    direct = measure(groups, result) { layout(plan) }
    held = retained(groups, result) { layout(plan) }
    puts({
      family: family, groups: groups, policy: policy,
      logical: plan.root_slot_count, physical: result.physical_root_count,
      loans: schedule.loans.size, branches: schedule.branch_releases.size,
      layout_sha256: fingerprint(plan, schedule, result),
      analysis: analysis, direct: direct, retained: held,
    }.to_json)
  end
end

unless (2..3).includes?(ARGV.size) && {"v9", "v10"}.includes?(ARGV[2]? || "v9")
  abort "usage: root_loan_planning chain|fragmented|striped GROUPS [v9|v10]"
end
manifest = ENV.fetch("ADAMAS_TEST_TOOLCHAIN_MANIFEST", "tools/native/toolchain-manifest.json")
RootLoanPlanning.run(ARGV[0], ARGV[1].to_i, manifest, ARGV[2]? || "v9")
