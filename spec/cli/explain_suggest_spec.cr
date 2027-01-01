require "spec"
require "json"
require "../../src/adamas_v2"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

private alias ExplainSuggestBridge = AdamasV2::SpecSupport::NativeInstanceBridge

private def assert_suggestion_rows(payload : JSON::Any) : Nil
  payload["schema_version"].as_i.should eq(1)
  payload["status"].as_s.should eq("suggested")
  report = payload["report"]
  report["schema_version"].as_i.should eq(1)
  report["status"].as_s.should eq("explained")

  awaits = report["awaits"].as_a
  retained = [] of Int64
  awaits.each_with_index do |site, row|
    retained << row.to_i64 if site["decision"].as_s == "retained"
  end

  suggestions = payload["suggestions"].as_a
  rows = suggestions.map do |suggestion|
    row = suggestion["row"].as_i
    row.should be >= 0
    row.should be < awaits.size
    suggestion["code"].as_s.should_not be_empty
    suggestion["recommendation"].as_s.should_not be_empty
    row
  end
  rows.sort.should eq(retained.sort)
  rows.uniq.size.should eq(rows.size)

  memory = payload["memory"]
  memory["fixed_task_array_savings_bytes"].as_i.should eq(0)
  memory["frame_copy_bytes_per_launch"].as_i.should eq(report["memory"]["frame_capacity_words"].as_i * 4)
end

private def assert_measured_comparison(payload : JSON::Any) : Nil
  report = payload["report"]
  comparison = payload["comparison"]
  comparison["status"].as_s.should eq("measured")
  native = comparison["native"]
  native["schema_version"].as_i.should eq(1)
  native["status"].as_s.should eq("explained")
  native["variant"].as_s.should eq("native")
  comparison["run_bytes_saved"].as_i.should eq(
    report["memory"]["run_bytes"].as_i - native["memory"]["run_bytes"].as_i
  )
  array_bytes = ->(memory : JSON::Any) { memory["task_bytes"].as_i * memory["task_capacity"].as_i }
  comparison["task_array_bytes_saved"].as_i.should eq(array_bytes.call(report["memory"]) - array_bytes.call(native["memory"]))
  comparison["frame_words_saved"].as_i.should eq(
    report["memory"]["frame_words"].as_i - native["memory"]["frame_words"].as_i
  )
end

private def assert_heap_advice(scratch : String, fixtures : String, invoke : Proc(String, Array(String), Int32, Tuple(String, String))) : Nil
  original = File.read(File.join(fixtures, "heap_peak_dead_owner.adm"))
  source = File.join(scratch, "main.adm")
  trial = ->(text : String) do
    File.write(source, text)
    output, err = invoke.call(scratch, %w(--suggest main.adm --mode release --json), 0)
    err.should be_empty
    File.read(source).should eq(text)
    result = JSON.parse(output)
    assert_suggestion_rows(result)
    result
  end

  result = trial.call(original)
  plain, _ = invoke.call(scratch, %w(main.adm --mode release --json), 0)
  result["report"].should eq(JSON.parse(plain))
  memory = result["report"]["memory"]
  advice = result["heap_advice"]
  advice["status"].as_s.should eq("analyzed")
  advice["assumptions"].as_s.should contain("allocation outcomes")
  advice["suggestions"].as_a.size.should eq(1)
  advice["review_required"].as_a.should be_empty
  release = advice["suggestions"][0]
  release["location"].as_s.should eq("main.adm:17:7")
  release["code"].as_s.should eq("ReleaseAtYield")
  release["semantics"].as_s.should eq("checked")
  release["recommendation"].as_s.should contain("bytes.release")
  release["before_bytes"].as_i.should eq(56)
  release["after_bytes"].as_i.should eq(37)
  release["estimated_savings_bytes"].as_i.should eq(19)
  release["run_bytes"].should eq(memory["run_bytes"])
  release["before_total_bytes"].should eq(memory["total_peak_bytes"])
  release["after_total_bytes"].as_i.should eq(memory["run_bytes"].as_i + 37)
  human, _ = invoke.call(scratch, %w(--suggest main.adm), 0)
  human.should contain("Checked  main.adm:17:7  56 -> 37 bytes")
  human.should contain("allocation failure")
  human.should contain("unchanged ad_run")
  File.read(source).should eq(original)

  applied = trial.call(original.sub("yield_now()", "bytes.release"))
  applied["report"]["memory"]["total_peak_bytes"].should eq(release["after_total_bytes"])
  applied["heap_advice"]["suggestions"].as_a.should be_empty

  # A move changes the binding. Only exchange explicit release/yield turns
  # at the AST spans, even when an earlier comment looks like the call.
  renamed = original.sub("yield_now()", "# yield_now()\n      next_owner = bytes.move\n      yield_now()")
    .sub("n + await child", "next_owner.release\n      n + await child")
  swap = trial.call(renamed)["heap_advice"]["suggestions"][0]
  swap["location"].as_s.should eq("main.adm:19:7")
  swap["later_release"].as_s.should eq("main.adm:21:7")
  swap["recommendation"].as_s.should contain("next_owner.release")

  # A new turn and a lost implicit non-tail cleanup turn both require review.
  insert = original.sub("      yield_now()\n", "")
  non_tail = original.sub("    end\n  end\nend", "    end\n    0\n  end\nend")
  {insert => "ReleaseBeforeLaunch", non_tail => "ReleaseAtYield"}.each do |text, code|
    review = trial.call(text)["heap_advice"]
    review["suggestions"].as_a.should be_empty
    review["review_required"][0]["code"].as_s.should eq(code)
    review["review_required"][0]["reason"].as_s.should contain("FIFO")
  end

  used = original.sub("n + await child", "if n > 0\n        bytes.capacity + await child\n      else\n        0\n      end")
  # The release trial must follow the last use, even through a derived view.
  viewed = original.sub("yield_now()", "view = bytes.slice\n      sub = view.slice\n      n += sub.size\n      yield_now()")
  ended = trial.call(viewed)["heap_advice"]["suggestions"][0]
  ended["location"].as_s.should eq("main.adm:20:7")
  ended["estimated_savings_bytes"].as_i.should eq(19)
  borrowed = viewed.sub("n + await child", "n + sub.size + await child")
  masked = original.sub("match ByteBuffer.new(37)", "old = await hold(56)\n    match ByteBuffer.new(37)")
  dynamic = original.sub("heap_peak()", "heap_peak(nbytes : Int32)").sub("hold(19)", "hold(nbytes)")
  # A call named release can transfer the buffer to another task.
  transfer = "async def release(input : ByteBuffer) : Int32\n  input.capacity\nend\n\n" +
             original.sub("n + await child", "release(bytes.move)\n      n + await child")
  {used, borrowed, masked, dynamic, transfer}.each do |text|
    none = trial.call(text)["heap_advice"]
    none["suggestions"].as_a.should be_empty
    none["review_required"].as_a.should be_empty
    none["trials"].as_i.should eq(text == masked ? 1 : 0)
    if text == dynamic
      none["before_bytes"].raw.should be_nil
      none["status"].as_s.should eq("unknown")
    end
  end

  loop_source = original.split("fun heap_peak").first + <<-ADM
    fun budget(limit : Int32) : Int32
      scope do
        i = 0
        while i < limit
          child = hold(33)
          i += 1
        end
        i
      end
    end
    ADM
  repeated = trial.call(loop_source)["heap_advice"]
  repeated["suggestions"].as_a.should be_empty
  drain = repeated["review_required"][0]
  drain["code"].as_s.should eq("DrainLoop")
  drain["before_bytes"].as_i.should eq(64 * 33)
  drain["after_bytes"].as_i.should eq(33)
  drain["reason"].as_s.should contain("slot limits")

  # Waiting for the child before the next iteration can deadlock.
  channels = loop_source.sub("i < limit", "i < 1").sub("i = 0", "gate = Channel(Int32).new\n    i = 0")
    .sub("child = hold(33)", "child = spawn do\n        gate.receive\n        match ByteBuffer.new(33)\n        when ok(b) then b.capacity\n        else -1\n        end\n      end")
    .sub("    i\n  end", "    gate.send(1)\n    i\n  end")
  cancelled = loop_source.sub("i += 1", "i += 1\n      scope.cancel").sub("    i\n  end\nend", "    i\n  end\n  0\nend")
  {channels, cancelled, loop_source.sub("i += 1", "i += 1\n      break")}.each do |text|
    hazard = trial.call(text)["heap_advice"]
    hazard["blocked"].as_a.size.should eq(1)
    hazard["trials"].as_i.should eq(0)
    hazard["review_required"].as_a.should be_empty
    hazard["suggestions"].as_a.should be_empty
  end
end

describe "adamas explain --suggest" do
  it "suggests per retained await, reports measured whole-program savings, and refuses partial output" do
    src, _ = ExplainSuggestBridge.pinned_roots
    crystal = File.join(File.dirname(src), ".build", "crystal")
    root = File.realpath(File.expand_path("../..", __DIR__))
    fixtures = File.join(root, "spec/native/fixtures/hosted_scheduler")
    record_fixture = File.join(fixtures, "module_record_await")
    module_fixture = File.join(fixtures, "module_await")
    manifest = AdamasV2::SpecSupport.toolchain_manifest_path
    linux_manifest = File.join(root, "tools/native/linux-aarch64.json")
    fixture_sources = Dir.glob(File.join(fixtures, "**", "*.adm")).sort
    fixture_snapshot = fixture_sources.map { |path| {path, File.read(path)} }

    ExplainSuggestBridge.with_scratch("cli-explain-suggest") do |scratch|
      cli = File.join(scratch, "adamas")
      Process.run(crystal, ["build", File.join(root, "bin/adamas-v2.cr"), "-o", cli],
        output: Process::Redirect::Inherit, error: Process::Redirect::Inherit).success?.should be_true
      temp = File.join(scratch, "private")
      Dir.mkdir(temp)
      initial = Dir.children(scratch)
      env = {"TMPDIR" => temp, "ADAMAS_TOOLCHAIN_MANIFEST" => manifest}
      invoke = ->(directory : String, args : Array(String), expected : Int32) do
        out_io, err_io = IO::Memory.new, IO::Memory.new
        status = Process.run(cli, ["explain"] + args, chdir: directory, env: env, output: out_io, error: err_io)
        status.exit_code.should eq(expected), "#{args} #{out_io} #{err_io}"
        Dir.children(temp).should be_empty
        {out_io.to_s, err_io.to_s}
      end

      assert_heap_advice(scratch, fixtures, invoke)

      # The embedded v1 report matches ordinary explain output, including
      # when standard build options apply.
      plain_json, err = invoke.call(record_fixture,
        %w(main.adm --project-root) + [record_fixture] + %w(--mode release --json), 0)
      err.should be_empty
      plain = JSON.parse(plain_json)
      suggested_json, err = invoke.call(record_fixture,
        %w(--suggest main.adm --project-root) + [record_fixture] + %w(--mode release --json), 0)
      err.should be_empty
      suggested = JSON.parse(suggested_json)
      assert_suggestion_rows(suggested)
      suggested["report"].should eq(plain)
      suggested["comparison"].raw.should be_nil

      # Native and replay are built for the same program. Deltas are whole
      # report deltas, never per-site extrapolations.
      replay_args = %w(--suggest main.adm --project-root) + [record_fixture] +
                    %w(--scheduler-replay --target aarch64-unknown-linux-gnu --toolchain-manifest) +
                    [linux_manifest, "--json"]
      replay_json, err = invoke.call(record_fixture, replay_args, 0)
      err.should be_empty
      replay = JSON.parse(replay_json)
      assert_suggestion_rows(replay)
      assert_measured_comparison(replay)
      replay["comparison"]["run_bytes_saved"].as_i.should eq(40)
      replay["comparison"]["frame_words_saved"].as_i.should eq(1)
      replay["comparison"]["task_array_bytes_saved"].as_i.should eq(32)

      replay_suggestions = replay["suggestions"].as_a
      handles = replay_suggestions.select { |item| item["code"].as_s == "ExistingHandle" }
      handles.should_not be_empty
      handles.each do |item|
        site = replay["report"]["awaits"].as_a[item["row"].as_i.to_i]
        site["handle"].as_s.should_not be_empty
        site["callee"].as_s?.should be_nil
        item["recommendation"].as_s.downcase.should contain("concurr")
        item["avoidable_copy_bytes_per_launch"].raw.should be_nil
        item["native_rows"].as_a.map(&.["decision"].as_s).should eq(["retained"])
      end
      direct_replay = replay_suggestions.select { |item| item["code"].as_s == "Replay" }
      direct_replay.should_not be_empty
      direct_replay.each do |item|
        site = replay["report"]["awaits"].as_a[item["row"].as_i.to_i]
        site["callee"].as_s?.should_not be_nil
        site["handle"].as_s?.should be_nil
        item["avoidable_copy_bytes_per_launch"].as_i.should eq(
          replay["report"]["memory"]["frame_capacity_words"].as_i * 4
        )
        item["native_rows"].as_a.map(&.["decision"].as_s).should eq(["private"])
      end

      module_replay_args = %w(--suggest main.adm --project-root) + [module_fixture] +
                           %w(--scheduler-replay --target aarch64-unknown-linux-gnu --toolchain-manifest) +
                           [linux_manifest, "--json"]
      module_json, err = invoke.call(module_fixture, module_replay_args, 0)
      err.should be_empty
      module_result = JSON.parse(module_json)
      assert_suggestion_rows(module_result)
      assert_measured_comparison(module_result)
      module_result["report"]["memory"]["task_capacity"].as_i.should eq(7)
      module_result["comparison"]["native"]["memory"]["task_capacity"].as_i.should eq(1)
      module_result["comparison"]["task_array_bytes_saved"].as_i.should eq(1120)

      profile_json, err = invoke.call(fixtures, %w(--suggest profile.adm --scheduler-profile --json), 0)
      err.should be_empty
      profile = JSON.parse(profile_json)
      assert_suggestion_rows(profile)
      io_rows = profile["report"]["awaits"].as_a.each_with_index.select do |site, _row|
        site["decision"].as_s == "io"
      end
      io_rows.should_not be_empty

      source = File.join(scratch, "main.adm")
      simple = <<-ADM
        async def reply() : Int32
          42
        end
        fun read_value() : Int32
          scope do
            await reply()
          end
        end
        ADM
      File.write(source, simple)
      unchecked_json, err = invoke.call(scratch, %w(--suggest main.adm --json), 0)
      err.should be_empty
      unchecked = JSON.parse(unchecked_json)
      assert_suggestion_rows(unchecked)
      unchecked["report"]["no_alloc"]["status"].as_s.should eq("not_requested")
      unchecked["report"]["memory"]["task_capacity"].as_i.should eq(64)
      unchecked["suggestions"].as_a.map { |item| item["code"].as_s }.should eq(["NoAllocRequired"])

      checked = simple.gsub(" : Int32", " : Int32 no alloc")
      File.write(source, checked)
      serial_json, err = invoke.call(scratch, %w(--suggest main.adm --json), 0)
      err.should be_empty
      serial = JSON.parse(serial_json)
      assert_suggestion_rows(serial)
      serial["report"]["awaits"].as_a.first["decision"].as_s.should eq("serial")
      serial["suggestions"].as_a.should be_empty
      serial["heap_advice"]["trials"].as_i.should eq(0)
      serial["heap_advice"]["before_bytes"].as_i.should eq(0)
      serial["heap_advice"]["suggestions"].as_a.should be_empty

      File.write(source, checked.sub("await reply()", "await (reply())"))
      indirect_json, err = invoke.call(scratch, %w(--suggest main.adm --json), 0)
      err.should be_empty
      indirect = JSON.parse(indirect_json)
      assert_suggestion_rows(indirect)
      indirect["suggestions"].as_a.map { |item| item["code"].as_s }.should eq(["IndirectOperand"])

      indirect["suggestions"][0]["avoidable_copy_bytes_per_launch"].raw.should be_nil

      File.write(source, checked.sub("  42", "  yield_now()\n  42"))
      worker_json, err = invoke.call(scratch, %w(--suggest main.adm --json), 0)
      err.should be_empty
      worker = JSON.parse(worker_json)
      assert_suggestion_rows(worker)
      worker["report"]["awaits"].as_a.first["reason"].as_s.should contain("found 2 statements")
      worker["suggestions"].as_a.map { |item| item["code"].as_s }.should eq(["WorkerBody"])

      human, err = invoke.call(scratch, %w(--suggest main.adm), 0)
      err.should be_empty
      human.should contain("await reply")
      human.should contain("no alloc")
      human.should contain("ad_run")

      File.write(source, checked.sub("    await reply()", "    a = reply()\n    b = await reply()\n    c = await a\n    b + c"))
      parallel_json, _ = invoke.call(scratch, %w(--suggest main.adm --json), 0)
      parallel = JSON.parse(parallel_json)
      parallel["suggestions"].as_a.map(&.["code"].as_s).should eq(["ParallelEntry", "ExistingHandle"])

      # The native trial shares the timer gate but also tests substitution.
      File.write(source, checked.sub("  42", "  sleep_ms(1)\n  42"))
      timer_args = %w(--suggest main.adm --scheduler-replay)
      timer_json, _ = invoke.call(scratch, timer_args + ["--json"], 0)
      timer = JSON.parse(timer_json)["suggestions"][0]
      timer["code"].as_s.should eq("Replay")
      timer["additional_blockers"].as_a.map(&.["code"].as_s).should eq(["Timer"])
      timer["native_rows"][0]["blockers"].as_a.map(&.["code"].as_s).should eq(["Timer", "WorkerBody"])
      timer_text, _ = invoke.call(scratch, timer_args, 0)
      timer_text.scan(/  Timer  /).size.should eq(1)
      timer_text.should contain("WorkerBody")

      # A successful sibling rebuild must preserve BOTH the deeper typed
      # rejection and the serial one without rewriting the v1 reason.
      File.write(source, <<-ADM)
        struct Reading
          getter value : Int32
          def initialize(@value : Int32)
          end
        end

        async def blocked() : Reading no alloc
          yield_now()
          Reading.new(40)
        end

        async def easy() : Reading no alloc
          Reading.new(2)
        end

        fun read_value() : Int32 no alloc
          scope do
            a = await blocked()
            b = await easy()
            a.value + b.value
          end
        end
        ADM
      mixed_json, _ = invoke.call(scratch, %w(--suggest main.adm --json), 0)
      mixed = JSON.parse(mixed_json)
      assert_suggestion_rows(mixed)
      mixed["report"]["awaits"].as_a.map(&.["decision"].as_s).should eq(["retained", "private"])
      mixed["report"]["awaits"][0]["reason"].as_s.should contain("could not prove")
      blocked = mixed["suggestions"][0]
      blocked["code"].as_s.should eq("TypedOperation")
      blocked["blocker_location"].as_s.should eq("main.adm:8:3")
      blocked["reason"].as_s.should contain("yield_now")
      blocked["additional_blockers"].as_a.map(&.["code"].as_s).should eq(["WorkerBody"])

      File.write(File.join(scratch, "scalar.adm"), "fun scalar() : Int32\n  42\nend\n")
      refused_json, err = invoke.call(scratch, %w(--suggest scalar.adm --json), 1)
      err.should be_empty
      refused = JSON.parse(refused_json)
      refused["status"].as_s.should eq("refused")
      %w(report suggestions memory comparison heap_advice).each { |key| refused[key]?.should be_nil }

      [
        %w(--suggest --diff main.adm other.adm --json),
        %w(--suggest --check main.adm --json),
        %w(--suggest --baseline saved.json main.adm --json),
      ].each do |args|
        usage_json, err = invoke.call(scratch, args, 2)
        err.should be_empty
        usage = JSON.parse(usage_json)
        usage["status"].as_s.should eq("usage_error")
        %w(report suggestions memory comparison heap_advice).each { |key| usage[key]?.should be_nil }
      end

      Dir.children(scratch).sort.should eq((initial + %w(main.adm scalar.adm)).sort)
    end

    fixture_sources.map { |path| {path, File.read(path)} }.should eq(fixture_snapshot)
  end
end
