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

private def explain_multi_owner_source(right_capacity : String = "19") : String
  <<-ADM
    struct Pair(T)
      getter left : T
      getter right : T
      def initialize(@left : T, @right : T)
      end
    end

    async def consume(pair : Pair(ByteBuffer)) : Int32
      pair.left.capacity + pair.right.capacity
    end

    async def build(limit : Int32) : Int32 fails AllocationError
      scope do
        i = 0
        while i < limit
          a = try ByteBuffer.new(11)
          b = try ByteBuffer.new(#{right_capacity})
          pair = Pair(ByteBuffer).new(b.move, a.move)
          child = consume(pair.move)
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
      heap["owner_slots"]?.should be_nil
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

      owners_main = File.join(scratch, "owners.adm")
      owners_baseline = File.join(scratch, "owners-baseline.json")
      File.write(owners_main, explain_multi_owner_source)
      saved_owners, err = invoke.call(scratch, ["--baseline", owners_baseline, "owners.adm", "--json"], 0)
      err.should be_empty
      JSON.parse(saved_owners)["status"].as_s.should eq("baseline_saved")
      owners_json = File.read(owners_baseline)
      owners_report = JSON.parse(owners_json)["report"]
      owners_heap = owners_report["memory"]["heap"]
      owners_heap["owner_slots"].as_i.should eq(2)
      owners_heap["sites"].as_a.size.should eq(2)
      owners_report["memory"]["heap_peak_bytes"].as_i.should eq(2432)

      round_trip, err = invoke.call(scratch, %w(--check --baseline owners-baseline.json owners.adm --json), 0)
      err.should be_empty
      JSON.parse(round_trip)["report"]["changed"].as_bool.should be_false

      {0, 65}.each do |bad_owner_slots|
        malformed = JSON.parse(owners_json).as_h
        malformed.delete("sha256")
        malformed["report"].as_h["memory"].as_h["heap"].as_h["owner_slots"] = JSON::Any.new(bad_owner_slots)
        malformed["sha256"] = JSON::Any.new(Digest::SHA256.hexdigest(malformed.to_json))
        bad_path = "bad-owner-slots-#{bad_owner_slots}.json"
        File.write(File.join(scratch, bad_path), malformed.to_pretty_json + "\n")
        rejected, err = invoke.call(scratch, ["--check", "--baseline", bad_path, "owners.adm", "--json"], 1)
        err.should be_empty
        JSON.parse(rejected)["diagnostics"][0]["code"].as_s.should eq("InvalidBaseline")
      end

      File.write(owners_main, explain_multi_owner_source("20"))
      owner_change, err = invoke.call(scratch, %w(--diff --baseline owners-baseline.json owners.adm --json), 0)
      err.should be_empty
      owner_diff = JSON.parse(owner_change)
      owner_diff["before"]["memory"]["heap"]["owner_slots"].as_i.should eq(2)
      owner_diff["after"]["memory"]["heap"]["owner_slots"].as_i.should eq(2)
      owner_diff["before"]["memory"]["heap_peak_bytes"].as_i.should eq(2432)
      owner_diff["after"]["memory"]["heap_peak_bytes"].as_i.should eq(2560)
      owner_diff["memory_delta"]["heap_owner_slots"].as_i.should eq(0)
      owner_diff["heap_delta"]["changed"].as_bool.should be_true

      # A worker lowered but never launched contributes no heap request.
      File.write(main, <<-ADM)
        async def unused() : Int32
          match "dead".encode
          when ok(b) then b.size
          else -1
          end
        end
        fun packet() : Int32
          42
        end
        ADM
      invoke.call(scratch, %w(--baseline unused.json main.adm --json), 0)
      unused, _ = invoke.call(scratch, %w(--check --baseline unused.json main.adm --max-heap-bytes 0 --json), 0)
      uncalled = JSON.parse(unused)["report"]["after"]
      uncalled["memory"]["heap"]["sites"].as_a.should be_empty
      uncalled["buffer_operations"]?.should be_nil

      # The root gets its String from a later worker. Never freeze the
      # literal domain before the worker and both of its arms are lowered.
      indirect = <<-ADM
        async def text(flag : Int32) : String
          if flag == 0
            "x"
          else
            "é€😀"
          end
        end
        fun packet(flag : Int32) : Int32
          scope do
            value = await text(flag)
            match value.encode
            when ok(b) then b.size
            else -1
            end
          end
        end
        ADM
      File.write(main, indirect)
      invoke.call(scratch, %w(--baseline pair.json main.adm --json), 0)
      checked, _ = invoke.call(scratch, %w(--check --baseline pair.json main.adm --max-heap-bytes 9 --json), 0)
      encoded = JSON.parse(checked)["report"]["after"]
      encoded["memory"]["heap_peak_bytes"].as_i.should eq(9)
      encoded["memory"]["heap"]["sites"][0]["operation"].as_s.should eq("encode")
      site = encoded["buffer_operations"][0]
      site["location"]["line"].as_i.should eq(11)
      site["allocates"].as_bool.should be_true
      site["bytes_bound"].as_i.should eq(9)
      site["error_type"].as_s.should eq("AllocationError")
      invoke.call(scratch, %w(--check main.adm --max-heap-bytes 8 --json), 3)
      swapped = indirect.sub("\"x\"", "\"OTHER\"").sub("\"é€😀\"", "\"x\"").sub("\"OTHER\"", "\"é€😀\"")
      File.write(main, swapped)
      suggested, _ = invoke.call(scratch, %w(--suggest main.adm --json), 0)
      JSON.parse(suggested)["report"]["memory"]["heap_peak_bytes"].as_i.should eq(9)

      # A fresh checksum must not conceal a disagreement between the
      # operation's byte bound and the charged allocation at the same site.
      inconsistent = JSON.parse(File.read(File.join(scratch, "pair.json"))).as_h
      inconsistent.delete("sha256")
      inconsistent["report"]["buffer_operations"][0].as_h["bytes_bound"] = JSON::Any.new(8_i64)
      inconsistent["sha256"] = JSON::Any.new(Digest::SHA256.hexdigest(inconsistent.to_json))
      File.write(File.join(scratch, "invalid.json"), inconsistent.to_pretty_json + "\n")
      invalid, _ = invoke.call(scratch, %w(--check --baseline invalid.json main.adm --json), 1)
      JSON.parse(invalid)["diagnostics"][0]["code"].as_s.should eq("InvalidBaseline")

      # Removing the matching request must also fail when the edited
      # memory totals are internally consistent and the checksum is fresh.
      omitted = JSON.parse(File.read(File.join(scratch, "pair.json"))).as_h
      omitted.delete("sha256")
      saved_memory = omitted["report"]["memory"].as_h
      saved_memory["heap"]["sites"].as_a.clear
      saved_memory["heap_peak_bytes"] = JSON::Any.new(0_i64)
      saved_memory["total_peak_bytes"] = saved_memory["run_bytes"]
      omitted["sha256"] = JSON::Any.new(Digest::SHA256.hexdigest(omitted.to_json))
      File.write(File.join(scratch, "omitted.json"), omitted.to_pretty_json + "\n")
      invalid, _ = invoke.call(scratch, %w(--check --baseline omitted.json main.adm --json), 1)
      JSON.parse(invalid)["diagnostics"][0]["code"].as_s.should eq("InvalidBaseline")

      File.write(main, known.sub("ByteBuffer.new(37)", "\"\".encode"))
      empty, _ = invoke.call(scratch, %w(--check main.adm --max-heap-bytes 0 --json), 3)
      empty_report = JSON.parse(empty)["report"]
      empty_report["buffer_operations"][0]["bytes_bound"].as_i.should eq(0)
      empty_report["memory"]["heap_peak_bytes"].as_i.should eq(1)
      File.write(main, known.sub("own(", "packet(").sub("ByteBuffer.new(37)", "{0_u8, 255_u8}.copy"))
      copied, _ = invoke.call(scratch, %w(--diff --baseline pair.json main.adm --json), 0)
      after = JSON.parse(copied)["after"]
      after["buffer_operations"][0]["operation"].as_s.should eq("copy")
      after["memory"]["heap_peak_bytes"].as_i.should eq(2)

      File.write(main, <<-ADM)
        fun packet() : Int32 no alloc
          dst = StaticArray(UInt8, 4).uninitialized
          match "hé".encode_into(dst)
          when ok(n) then n + dst[1]
          when BufferError::TooSmall(required) then 0 - required
          end
          match {0_u8, 255_u8}.copy_into(dst)
          when ok(n) then n + dst[1]
          when BufferError::TooSmall(required) then 0 - required
          end
        end
        ADM
      invoke.call(scratch, %w(--baseline bounded.json main.adm --json), 0)
      bounded, _ = invoke.call(scratch, %w(--check --baseline bounded.json main.adm --require-no-alloc --max-heap-bytes 0 --json), 0)
      fixed = JSON.parse(bounded)["report"]["after"]
      fixed["memory"]["heap"]["sites"].as_a.should be_empty
      %w(source ir object).each { |key| fixed["no_alloc"][key].as_bool.should be_true }
      fixed["buffer_operations"].as_a.map do |op|
        {op["operation"].as_s, op["bytes_bound"].as_i, op["allocates"].as_bool, op["error_type"].as_s}
      end.should eq([{"encode_into", 3, false, "BufferError"}, {"copy_into", 2, false, "BufferError"}])
      human, _ = invoke.call(scratch, %w(main.adm), 0)
      human.should contain("encode_into  <= 3 bytes  caller storage, no allocation")
      human.should contain("copy_into  <= 2 bytes  caller storage, no allocation")

      File.write(main, File.read(main).sub("hé", "ha"))
      delta, _ = invoke.call(scratch, %w(--diff --baseline bounded.json main.adm --json), 0)
      comparison = JSON.parse(delta)
      comparison["changed"].as_bool.should be_true
      comparison["heap_delta"]["changed"].as_bool.should be_false
      comparison["memory_delta"]["run_bytes"].as_i.should eq(0)

      # Charged capacity tracks the formatted byte bound. Numeric widths
      # are independent of unrelated text and closed float domains.
      number = known.sub("ByteBuffer.new(37)", "format(n)")
      File.write(main, number)
      invoke.call(scratch, %w(--baseline number.json main.adm --json), 0)
      actual, _ = invoke.call(scratch, %w(--check --baseline number.json main.adm --max-heap-bytes 11 --json), 0)
      formatted = JSON.parse(actual)["report"]["after"]
      formatted["memory"]["heap_peak_bytes"].as_i.should eq(11)
      request = formatted["memory"]["heap"]["sites"][0]
      request["operation"].as_s.should eq("format")
      request["capacity_bytes"].as_i.should eq(11)
      operation = formatted["buffer_operations"][0]
      operation["bytes_bound"].as_i.should eq(11)
      operation["allocates"].as_bool.should be_true
      operation["error_type"].as_s.should eq("AllocationError")
      invoke.call(scratch, %w(--check main.adm --max-heap-bytes 10 --json), 3)
      human, _ = invoke.call(scratch, %w(main.adm), 0)
      human.should contain("format  <= 11 bytes  owned ByteBuffer, AllocationError")

      File.write(main, number.sub("format(n)", "format(-42)"))
      changed_format, _ = invoke.call(scratch, %w(--diff --baseline number.json main.adm --json), 0)
      JSON.parse(changed_format)["memory_delta"]["heap_peak_bytes"].as_i.should eq(-8)
      spoof = JSON.parse(File.read(File.join(scratch, "number.json"))).as_h
      spoof.delete("sha256")
      spoof["report"]["buffer_operations"][0].as_h["bytes_bound"] = JSON::Any.new(10_i64)
      spoof["sha256"] = JSON::Any.new(Digest::SHA256.hexdigest(spoof.to_json))
      File.write(File.join(scratch, "spoof.json"), spoof.to_pretty_json + "\n")
      invalid, _ = invoke.call(scratch, %w(--check --baseline spoof.json main.adm --json), 1)
      JSON.parse(invalid)["diagnostics"][0]["code"].as_s.should eq("InvalidBaseline")

      File.write(main, indirect.sub("value.encode", "format(value)"))
      text, _ = invoke.call(scratch, %w(--suggest main.adm --json), 0)
      JSON.parse(text)["report"]["memory"]["heap_peak_bytes"].as_i.should eq(9)
      floating = indirect.sub("String", "Float64").sub("\"x\"", "0.0").sub("\"é€😀\"", "-123.5")
        .sub("value.encode", "format(value)").sub("value = await", "unrelated = \"long literal\"\n    value = await")
      File.write(main, floating)
      invoke.call(scratch, %w(--baseline float.json main.adm --json), 0)
      late, _ = invoke.call(scratch, %w(--check --baseline float.json main.adm --max-heap-bytes 6 --json), 0)
      rounded = JSON.parse(late)["report"]["after"]
      rounded["buffer_operations"][0]["bytes_bound"].as_i.should eq(6)
      rounded["memory"]["heap_peak_bytes"].as_i.should eq(6)

      File.write(main, <<-ADM)
        fun decimal(n : Int32) : Int32 no alloc
          dst = StaticArray(UInt8, 11).uninitialized
          match format_into(dst, "é")
          when ok(written) then written
          when BufferError::TooSmall(required) then 0 - required
          end
          match format_into(dst, n)
          when ok(written) then written
          when BufferError::TooSmall(required) then 0 - required
          end
        end
        ADM
      invoke.call(scratch, %w(--baseline fixed-format.json main.adm --json), 0)
      fixed_json, _ = invoke.call(scratch, %w(--check --baseline fixed-format.json main.adm --require-no-alloc --max-heap-bytes 0 --json), 0)
      fixed_format = JSON.parse(fixed_json)["report"]["after"]
      %w(source ir object).each { |key| fixed_format["no_alloc"][key].as_bool.should be_true }
      fixed_format["buffer_operations"].as_a.map do |op|
        {op["operation"].as_s, op["bytes_bound"].as_i, op["allocates"].as_bool, op["error_type"].as_s}
      end.should eq([{"format_into", 2, false, "BufferError"}, {"format_into", 11, false, "BufferError"}])
      human, _ = invoke.call(scratch, %w(main.adm), 0)
      human.should contain("format_into  <= 11 bytes  caller storage, no allocation, BufferError::TooSmall")

      # The result may be any finite Float64 even with no float literals.
      File.write(main, <<-ADM)
        fun decimal() : Int32
          match parse_float("-1.7976931348623157e308")
          when ok(x)
            match format(x)
            when ok(buf) then buf.size
            else -2
            end
          else -1
          end
        end
        ADM
      invoke.call(scratch, %w(--baseline parsed.json main.adm --json), 0)
      parsed, _ = invoke.call(scratch, %w(--check --baseline parsed.json main.adm --max-heap-bytes 24 --json), 0)
      report = JSON.parse(parsed)["report"]["after"]
      report["memory"]["heap_peak_bytes"].as_i.should eq(24)
      report["buffer_operations"][0]["bytes_bound"].as_i.should eq(24)
      invoke.call(scratch, %w(--check main.adm --max-heap-bytes 23 --json), 3)

      File.write(main, <<-ADM)
        fun digits(input : BorrowedBytes) : Int32 no alloc
          match parse_float(input)
          when ok(value)
            match parse_int("42")
            when ok(n) then n
            else -2
            end
          else -1
          end
        end
        ADM
      invoke.call(scratch, %w(--baseline parse.json main.adm --json), 0)
      proof, _ = invoke.call(scratch, %w(--check --baseline parse.json main.adm --require-no-alloc --max-heap-bytes 0 --json), 0)
      report = JSON.parse(proof)["report"]["after"]
      %w(source ir object).each { |key| report["no_alloc"][key].as_bool.should be_true }
      report["memory"]["heap"]["sites"].as_a.should be_empty
      report["memory"]["heap_peak_bytes"].as_i.should eq(0)

      File.write(main, File.read(File.join(__DIR__, "../native/fixtures/hosted_scheduler/split_stream.adm")))
      proof, _ = invoke.call(scratch, %w(--check main.adm --require-no-alloc --max-heap-bytes 0 --json), 0)
      report = JSON.parse(proof)["report"]
      %w(source ir object).each { |key| report["no_alloc"][key].as_bool.should be_true }
      report["memory"]["heap"]["sites"].as_a.should be_empty
      report["memory"]["heap_peak_bytes"].as_i.should eq(0)

      {
        {"record_stream", %w(each_line each_record), "RecordError"},
        {"csv_stream", %w(each_csv_row), "CsvError"},
        {"record_fragments", %w(each_line_fragment each_line_fragment each_record_fragment each_record_fragment), "RecordError"},
        {"csv_fragments", %w(each_csv_fragment each_csv_fragment), "CsvError"},
      }.each do |fixture, expected, error|
        File.write(main, File.read(File.join(__DIR__, "../native/fixtures/hosted_scheduler", "#{fixture}.adm")))
        proof, _ = invoke.call(scratch, %w(--check main.adm --require-no-alloc --max-heap-bytes 0 --json), 0)
        report = JSON.parse(proof)["report"]
        %w(source ir object).each { |key| report["no_alloc"][key].as_bool.should be_true }
        report["memory"]["heap"]["sites"].as_a.should be_empty
        report["memory"]["heap_peak_bytes"].as_i.should eq(0)
        sites = report["awaits"].as_a.select { |site| site["decision"] == "io" }
        sites.map(&.["callee"].as_s).sort.should eq(expected)
        sites.each { |site| site["error_type"].as_s.should eq(error) }
        if fixture.ends_with?("_fragments")
          saved = sites.select { |site| site["success_type"].as_s == "FragmentPosition" }
          saved.size.should eq(sites.size // 2)
          saved.each { |site| site["success_words"].as_i.should eq(5) }
        end
      end

      File.write(main, File.read(File.join(__DIR__, "../native/fixtures/hosted_scheduler/record_position.adm")))
      proof, _ = invoke.call(scratch, %w(--check main.adm --require-no-alloc --max-heap-bytes 0 --json), 0)
      report = JSON.parse(proof)["report"]
      %w(source ir object).each { |key| report["no_alloc"][key].as_bool.should be_true }
      report["memory"]["heap_peak_bytes"].as_i.should eq(0)
      positions = report["awaits"].as_a.select { |site| site["success_type"].as_s == "RecordPosition" }
      positions.map(&.["callee"].as_s).sort.should eq(%w(each_csv_row each_csv_row each_line each_record))
      positions.each { |site| site["success_words"].as_i.should eq(2) }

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
