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
  private def self.expected_prefix(family, groups, remaining = 4096 - 57 * groups, completed = 3 * groups)
    widths = {"chain" => [4, 2, 1], "fragmented" => [2, 1], "striped" => [1]}[family]
    return if remaining < 0
    count = 0
    groups.times do |group|
      available = completed - 3 * group
      break if available <= 0
      widths.each do |width|
        # The final singleton is unconditional. Factory borrowers need
        # their own completed component as well as a preceding lender.
        next if width == 4 && available < 2
        next if width == 2 && available < 3
        remaining -= 3 + 2 * width
        return count if remaining < 0
        count += width
      end
    end
    count
  end

  # In this workload each lender outlives a later singleton. Model the
  # guard, atomic matrix, closure visits, origins and final direct read.
  private def self.expected_budgeted_replay(groups)
    pending = 43 * groups
    remaining = 4096
    reserved = 0
    completed = 0
    ([8, 4, 2] * groups).each_with_index do |width, index|
      reserved = Math.min(remaining, 5 * completed) if pending > remaining && remaining >= 5
      pending -= 2 * width + 5
      charges = [1, 2 * width] + [1] * (width + 2) + [2]
      complete = charges.all? do |cost|
        next false if cost > remaining - reserved
        remaining -= cost
        true
      end
      next unless complete
      raise "unexpected gap in workload replay" unless completed == index
      completed += 1
    end
    {completed, remaining}
  end

  # The generated factories have two arms. Check the actual logical IDs
  # and all drop offsets, including the last completed mixed component.
  private def self.check_branches(plan, family, groups, schedule, completed)
    calls = plan.program.invocations.select { |call| {"wide", "middle", "pick"}.includes?(call.method_ir.method.name) }
    raise "wrong factory count" unless calls.size == 3 * groups
    selected = calls.first(completed)
    raise "wrong branch IDs" unless schedule.branch_releases.keys.to_set == selected.map(&.result_id).to_set
    selected.each_with_index do |call, index|
      name = call.method_ir.method.name
      raise "wrong factory order" unless name == {"wide", "middle", "pick"}[index % 3]
      base = plan.invocation_root_slot(call.result_id).not_nil!
      width = call.method_ir.allocation_count
      drops = if family == "striped"
                {(0...width).select(&.odd?), (0...width).select(&.even?)}
              elsif family == "fragmented" && name == "wide"
                {[2, 3, 6, 7], [0, 1, 4, 5]}
              else
                {((width // 2)...width).to_a, (0...(width // 2)).to_a}
              end
      second = family == "striped" ? 1 : width // 2
      second = 2 if family == "fragmented" && name == "wide"
      expected = {base => drops[0].map { |offset| base + offset }, base + second => drops[1].map { |offset| base + offset }}
      arms = schedule.branch_releases[call.result_id]
      raise "wrong arm slots" unless arms == expected
      runs = if family == "striped"
               width // 2
             elsif family == "fragmented" && name == "wide"
               2
             else
               1
             end
      arms.each_value do |slots|
        actual = 1 + (1...slots.size).count { |i| slots[i] != slots[i - 1] + 1 }
        raise "unexpected fragmentation" unless actual == runs
      end
    end
  end

  private def self.check(plan, family, groups, schedule, result, version)
    raise "wrong logical size" unless plan.root_slot_count == 15 * groups + 1
    graph = AdamasV2::NativeInstanceGraphLifetime.analyze(plan)
    full = {"chain" => 7, "fragmented" => 3, "striped" => 1}[family] * groups
    mixed = {"v11", "v12", "v13", "v14", "v15", "v16"}.includes?(version) && groups >= 72
    completed = 3 * groups
    if mixed && {"v13", "v14", "v15", "v16"}.includes?(version)
      completed, remaining = expected_budgeted_replay(groups)
      expected = expected_prefix(family, groups, remaining, completed)
    elsif mixed
      # After 215 complete factories the next guard leaves two visits.
      completed = 215
      expected = 0
    else
      expected = version == "v9" ? full : expected_prefix(family, groups)
    end
    if graph.nil?
      raise "lost completed replay" if version != "v9" && expected
      raise "incomplete fallback" unless schedule == Lifetime.analyze(plan, max_choice_visits: 0)
    else
      raise "graph schedule changed" unless graph == schedule
      check_branches(plan, family, groups, schedule, completed)
      raise "expected #{expected} loans, got #{schedule.loans.size}" unless schedule.loans.size == expected
    end
    unless result.physical_root_count == plan.root_slot_count - schedule.loans.size &&
           (0...plan.root_slot_count).all? { |i| result.borrowed_root?(i) == schedule.loans.has_key?(i) }
      raise "packing did not publish the expected loans"
    end
    return "v4-fallback" unless graph
    return "#{version}-components" if mixed
    schedule.loans.size == full ? version : "#{version}-prefix"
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
    policies = {
      "v9"  => "registered-static-root-table-chain-reuse-v9",
      "v10" => "registered-static-root-table-prefix-reuse-v10",
      "v11" => "registered-static-root-table-component-reuse-v11",
      "v12" => "registered-static-root-table-proved-reuse-v12",
      "v13" => "registered-static-root-table-budget-reuse-v13",
      "v14" => "registered-static-root-table-deadline-reuse-v14",
      "v15" => "registered-static-root-table-fragment-reuse-v15",
      "v16" => "registered-static-root-table-offset-reuse-v16",
    }
    source = RootLoanWorkloads.source(family, groups)
    plan = RootLoanInput.build(source, manifest, policies[version])
    schedule = Lifetime.analyze(plan).not_nil!
    result = layout(plan)
    policy = check(plan, family, groups, schedule, result, version)
    reference = case version
                when "v11" then "v10" if groups <= 71
                when "v12" then "v11"
                when "v13" then "v12" if groups <= 71
                when "v14" then "v13"
                when "v15" then "v14"
                when "v16" then "v15"
                end
    if reference
      baseline = RootLoanInput.build(source, manifest, policies[reference])
      old_schedule = Lifetime.analyze(baseline).not_nil!
      old_result = layout(baseline)
      check(baseline, family, groups, old_schedule, old_result, reference)
      raise "#{reference} layout changed" unless fingerprint(plan, schedule, result) == fingerprint(baseline, old_schedule, old_result)
    end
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

unless (2..3).includes?(ARGV.size) && {"v9", "v10", "v11", "v12", "v13", "v14", "v15", "v16"}.includes?(ARGV[2]? || "v9")
  abort "usage: root_loan_planning chain|fragmented|striped GROUPS [v9|v10|v11|v12|v13|v14|v15|v16]"
end
manifest = ENV.fetch("ADAMAS_TEST_TOOLCHAIN_MANIFEST", "tools/native/toolchain-manifest.json")
RootLoanPlanning.run(ARGV[0], ARGV[1].to_i, manifest, ARGV[2]? || "v9")
