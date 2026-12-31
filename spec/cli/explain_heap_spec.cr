require "spec"
require "json"
require "digest/sha256"
require "../../src/adamas_v2"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

private alias ExplainHeapBridge = AdamasV2::SpecSupport::NativeInstanceBridge

private def explain_heap_source(capacity : String = "37") : String
  <<-ADM
    fun own(n : Int32) : Int32
      match ByteBuffer.new(#{capacity})
      when ok(b) then b.capacity
      else -1
      end
    end
    ADM
end

describe "adamas explain heap limits" do
  it "reports known and unknown heap peaks, checks inclusive limits, and keeps portable baselines" do
    src, _ = ExplainHeapBridge.pinned_roots
    crystal = File.join(File.dirname(src), ".build", "crystal")
    root = File.realpath(File.expand_path("../..", __DIR__))
    manifest = AdamasV2::SpecSupport.toolchain_manifest_path

    ExplainHeapBridge.with_scratch("cli-explain-heap") do |scratch|
      cli = File.join(scratch, "adamas")
      Process.run(crystal, ["build", File.join(root, "bin/adamas-v2.cr"), "-o", cli],
        output: Process::Redirect::Inherit, error: Process::Redirect::Inherit).success?.should be_true
      temp = File.join(scratch, "private")
      Dir.mkdir(temp)
      env = {"TMPDIR" => temp, "ADAMAS_TOOLCHAIN_MANIFEST" => manifest}
      invoke = ->(directory : String, args : Array(String), expected : Int32) do
        out_io, err_io = IO::Memory.new, IO::Memory.new
        status = Process.run(cli, ["explain"] + args, chdir: directory, env: env, output: out_io, error: err_io)
        status.exit_code.should eq(expected), "#{args} #{out_io} #{err_io}"
        Dir.children(temp).should be_empty
        {out_io.to_s, err_io.to_s}
      end

      main = File.join(scratch, "main.adm")
      known = explain_heap_source
      File.write(main, known)
      baseline_path = File.join(scratch, "heap-baseline.json")
      saved_json, err = invoke.call(scratch, ["--baseline", baseline_path, "main.adm", "--json"], 0)
      err.should be_empty
      JSON.parse(saved_json)["status"].as_s.should eq("baseline_saved")
      baseline = File.read(baseline_path)
      baseline.should_not contain(scratch)
      report = JSON.parse(baseline)["report"]
      memory = report["memory"]
      run_bytes = memory["run_bytes"].as_i
      heap_peak = memory["heap_peak_bytes"].as_i
      total_peak = memory["total_peak_bytes"].as_i
      run_bytes.should be > 1
      heap_peak.should eq(37_i64)
      total_peak.should eq(run_bytes + heap_peak)

      heap = memory["heap"]
      heap["reason"].as_s.should_not be_empty
      heap["transfers"].as_i.should eq(0)
      sites = heap["sites"].as_a
      sites.size.should eq(1)
      sites.first["operation"].as_s.should eq("ByteBuffer.new")
      sites.first["capacity_bytes"].as_i.should eq(37)
      sites.first["location"]["line"].as_i.should eq(2)

      exact = [
        "--check", "main.adm", "--max-run-bytes", run_bytes.to_s,
        "--max-heap-bytes", heap_peak.to_s, "--max-total-bytes", total_peak.to_s, "--json",
      ]
      accepted_json, err = invoke.call(scratch, exact, 0)
      err.should be_empty
      accepted = JSON.parse(accepted_json)
      accepted["status"].as_s.should eq("passed")
      accepted["violations"].as_a.should be_empty

      below = [
        "--check", "main.adm", "--max-run-bytes", (run_bytes - 1).to_s,
        "--max-heap-bytes", (heap_peak - 1).to_s, "--max-total-bytes", (total_peak - 1).to_s, "--json",
      ]
      below_json, _ = invoke.call(scratch, below, 3)
      violations = JSON.parse(below_json)["violations"].as_a
      actual_by_field = violations.to_h { |row| {row["field"].as_s, {row["actual"].as_i, row["limit"].as_i}} }
      actual_by_field.should eq({
        "run_bytes"        => {run_bytes, run_bytes - 1},
        "heap_peak_bytes"  => {heap_peak, heap_peak - 1},
        "total_peak_bytes" => {total_peak, total_peak - 1},
      })
      violations.each { |row| row["code"].as_s.should eq("MemoryLimitExceeded") }

      large_limit = 5_000_000_000_i64.to_s
      no_alloc_json, _ = invoke.call(scratch, [
        "--check", "main.adm", "--require-no-alloc",
        "--max-heap-bytes", large_limit, "--max-total-bytes", large_limit, "--json",
      ], 3)
      no_alloc = JSON.parse(no_alloc_json)
      no_alloc["violations"].as_a.map(&.["code"].as_s).should eq(["NoAllocRequired"])

      File.write(main, explain_heap_source("n"))
      unknown_json, _ = invoke.call(scratch, [
        "--check", "main.adm", "--max-heap-bytes", "0", "--max-total-bytes", "0", "--json",
      ], 3)
      unknown = JSON.parse(unknown_json)
      unknown_memory = unknown["report"]["memory"]
      unknown_memory["heap_peak_bytes"].raw.should be_nil
      unknown_memory["total_peak_bytes"].raw.should be_nil
      unknown_heap = unknown_memory["heap"]
      unknown_heap["reason"].as_s.should_not be_empty
      unknown_heap["sites"].as_a.first["capacity_bytes"].raw.should be_nil
      unknown["violations"].as_a.map { |row| {row["code"].as_s, row["field"].as_s} }.sort.should eq([
        {"HeapPeakUnknown", "heap_peak_bytes"},
        {"HeapPeakUnknown", "total_peak_bytes"},
      ])

      static_json, _ = invoke.call(scratch, ["--check", "main.adm", "--max-run-bytes", run_bytes.to_s, "--json"], 0)
      JSON.parse(static_json)["report"]["memory"]["heap_peak_bytes"].raw.should be_nil

      File.write(main, known)
      # A fresh checksum cannot justify a peak smaller than a single request.
      inconsistent = JSON.parse(baseline).as_h
      inconsistent.delete("sha256")
      saved_memory = inconsistent["report"]["memory"].as_h
      saved_memory["heap_peak_bytes"] = JSON::Any.new(0_i64)
      saved_memory["total_peak_bytes"] = saved_memory["run_bytes"]
      inconsistent["sha256"] = JSON::Any.new(Digest::SHA256.hexdigest(inconsistent.to_json))
      File.write(File.join(scratch, "invalid.json"), inconsistent.to_pretty_json + "
")
      invalid, _ = invoke.call(scratch, %w(--check --baseline invalid.json main.adm --json), 1)
      JSON.parse(invalid)["diagnostics"][0]["code"].as_s.should eq("InvalidBaseline")

      # Recreate a canonical v1 baseline written before the heap extension.
      legacy = JSON.parse(baseline).as_h
      legacy.delete("sha256")
      %w(heap_peak_bytes total_peak_bytes heap).each { |key| legacy["report"]["memory"].as_h.delete(key) }
      legacy["sha256"] = JSON::Any.new(Digest::SHA256.hexdigest(legacy.to_json))
      File.write(File.join(scratch, "legacy.json"), legacy.to_pretty_json + "\n")
      old_json, _ = invoke.call(scratch, %w(--diff --baseline legacy.json main.adm --json), 0)
      old = JSON.parse(old_json)
      old["heap_delta"]["status"].as_s.should eq("unavailable")
      old["memory_delta"]["heap_peak_bytes"].raw.should be_nil
      old["complete"].as_bool.should be_false
      old["changed"].raw.should be_nil

      moved = File.join(scratch, "moved")
      Dir.mkdir(moved)
      File.write(File.join(moved, "main.adm"), known)
      moved_baseline = File.join(moved, "heap-baseline.json")
      File.copy(baseline_path, moved_baseline)
      same_json, err = invoke.call(moved, %w(--check --baseline heap-baseline.json main.adm --json), 0)
      err.should be_empty
      same = JSON.parse(same_json)
      same["status"].as_s.should eq("passed")
      same["report"]["changed"].as_bool.should be_false

      File.write(File.join(moved, "main.adm"), explain_heap_source("41"))
      changed_json, err = invoke.call(moved, %w(--diff --baseline heap-baseline.json main.adm --json), 0)
      err.should be_empty
      changed = JSON.parse(changed_json)
      changed["status"].as_s.should eq("compared")
      changed["changed"].as_bool.should be_true
      changed["before"]["memory"]["heap_peak_bytes"].as_i.should eq(37)
      changed["after"]["memory"]["heap_peak_bytes"].as_i.should eq(41)
      changed["memory_delta"]["heap_peak_bytes"].as_i.should eq(4)
      changed["memory_delta"]["total_peak_bytes"].as_i.should eq(4)
      changed["heap_delta"]["changed"].as_bool.should be_true

      ["not-a-number", "9223372036854775808"].each do |value|
        usage_json, err = invoke.call(scratch, [
          "--check", "main.adm", "--max-heap-bytes", value, "--json",
        ], 2)
        err.should be_empty
        JSON.parse(usage_json)["status"].as_s.should eq("usage_error")
      end
      usage_json, err = invoke.call(scratch, %w(main.adm --max-total-bytes 1 --json), 2)
      err.should be_empty
      JSON.parse(usage_json)["status"].as_s.should eq("usage_error")
    end
  end
end
