require "spec"
require "json"
require "../../src/adamas_v2"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

private alias ExplainCheckBridge = AdamasV2::SpecSupport::NativeInstanceBridge

describe "adamas explain --check" do
  it "enforces measured limits, preserves baseline guarantees, and refuses partial reports" do
    src, _ = ExplainCheckBridge.pinned_roots
    crystal = File.join(File.dirname(src), ".build", "crystal")
    root = File.realpath(File.expand_path("../..", __DIR__))
    fixture = File.join(root, "spec/native/fixtures/hosted_scheduler/module_record_await")
    manifest = AdamasV2::SpecSupport.toolchain_manifest_path
    linux_manifest = File.join(root, "tools/native/linux-aarch64.json")
    target = ["--target", "aarch64-unknown-linux-gnu", "--toolchain-manifest", linux_manifest]

    ExplainCheckBridge.with_scratch("cli-explain-check") do |scratch|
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

      # The same multi-file task graph must reach the bare object gate
      # before a CI check can report success on either architecture.
      {"aarch64", "x86_64"}.each do |arch|
        triple = "#{arch}-unknown-none-elf"
        profile = File.join(root, "tools/native/freestanding-#{arch}.json")
        args = %w(--check main.adm --mode release --require-no-alloc --max-heap-bytes 0 --json)
        json, err = invoke.call(fixture, args + ["--target", triple, "--toolchain-manifest", profile], 0)
        err.should be_empty
        report = JSON.parse(json)["report"]
        report["target"].as_s.should eq(triple)
        report["no_alloc"]["object_format"].as_s.should eq("ELF")
        report["no_alloc"]["ir_kernel_helpers"].as_a.should be_empty
        %w(source ir object).each { |gate| report["no_alloc"][gate].as_bool.should be_true }
        if arch == "aarch64"
          summary, _ = invoke.call(fixture, ["main.adm", "--target", triple, "--toolchain-manifest", profile], 0)
          summary.should contain("freestanding object")
          summary.should contain("ad_run excludes other stack frames")
        end
      end

      fields = {"--max-run-bytes" => "run_bytes", "--max-task-bytes" => "task_bytes",
                "--max-pool-bytes" => "pool_bytes", "--max-frame-words" => "frame_words"}
      wide = ["--check", "main.adm"] + target + ["--require-no-alloc", "--min-elided-awaits", "1"]
      fields.each_key do |flag|
        wide += [flag, Int32::MAX.to_s]
      end
      json, err = invoke.call(fixture, wide + ["--json"], 0)
      err.should be_empty
      measured = JSON.parse(json)
      measured["schema_version"].as_i.should eq(1)
      measured["status"].as_s.should eq("passed")
      measured["violations"].as_a.should be_empty
      report = measured["report"]
      report["status"].as_s.should eq("explained")
      report["no_alloc"]["status"].as_s.should eq("proved")
      elided = measured["elided_awaits"].as_i
      elided.should be > 0
      memory = report["memory"]
      exact = ["--check", "main.adm"] + target + ["--require-no-alloc"]
      fields.each do |flag, field|
        exact += [flag, memory[field].as_i.to_s]
      end
      exact += ["--min-elided-awaits", elided.to_s]
      json, _ = invoke.call(fixture, exact + ["--json"], 0)
      accepted = JSON.parse(json)
      accepted["status"].as_s.should eq("passed")
      accepted["violations"].as_a.should be_empty
      invoke.call(fixture, exact, 0).first.should contain("PASS")

      too_tight = ["--check", "main.adm"] + target + ["--require-no-alloc"]
      fields.each do |flag, field|
        too_tight += [flag, (memory[field].as_i - 1).to_s]
      end
      too_tight += ["--min-elided-awaits", (elided + 1).to_s, "--json"]
      json, _ = invoke.call(fixture, too_tight, 3)
      failed = JSON.parse(json)
      failed["status"].as_s.should eq("failed")
      violations = failed["violations"].as_a
      violations.size.should eq(5)
      fields.each_value do |field|
        v = violations.find { |item| item["field"].as_s == field }.not_nil!
        v["code"].as_s.should eq("MemoryLimitExceeded")
        v["actual"].as_i.should eq(memory[field].as_i)
        v["limit"].as_i.should eq(memory[field].as_i - 1)
      end
      violations.any? { |v| v["code"].as_s == "TooFewElidedAwaits" }.should be_true
      human_fail = too_tight.reject { |arg| arg == "--json" }
      text, _ = invoke.call(fixture, human_fail, 3)
      text.should contain("FAIL")
      text.should contain("MemoryLimitExceeded")

      # Moving the suspension exchanges which call is private while the
      # number of fully elided sites stays at one in both real lowerings.
      pair = <<-ADM
      async def first(n : Int32) : Int32 no alloc
        n + 1
      end

      async def second(n : Int32) : Int32 no alloc
        yield_now()
        n + 2
      end

      fun compare_pair(n : Int32) : Int32 no alloc
        scope do
          both = spawn do
            scope do
              a = await first(1)
              b = await second(2)
              a + b
            end
          end
          both.join + n
        end
      end
      ADM
      File.write(File.join(scratch, "before.adm"), pair)
      File.write(File.join(scratch, "after.adm"), pair.sub("  yield_now()\n", "").sub("  n + 1", "  yield_now()\n  n + 1"))
      json, _ = invoke.call(scratch, %w(--check before.adm after.adm --min-elided-awaits 1 --require-no-alloc --json), 3)
      swapped = JSON.parse(json)
      swapped["elided_awaits"].as_i.should eq(1)
      swapped["report"]["before"]["awaits"].as_a.map(&.["decision"].as_s).should eq(%w(private retained))
      swapped["report"]["after"]["awaits"].as_a.map(&.["decision"].as_s).should eq(%w(retained private))
      swapped["violations"].as_a.map(&.["code"].as_s).should eq(["AwaitElisionRegressed"])
      swapped["violations"][0]["site"].as_i.should eq(0)

      checked = "async def reply() : Int32 no alloc\n  42\nend\nfun read_value() : Int32 no alloc\n  scope do\n    await reply()\n  end\nend\n"
      File.write(File.join(scratch, "checked.adm"), checked)
      File.write(File.join(scratch, "plain.adm"), checked.gsub(" : Int32 no alloc", " : Int32"))
      File.write(File.join(scratch, "rewritten.adm"), checked.sub("await reply()", "await (reply())"))
      File.write(File.join(scratch, "scalar.adm"), "fun scalar() : Int32\n  42\nend\n")
      json, _ = invoke.call(scratch, %w(--check plain.adm --require-no-alloc --json), 3)
      JSON.parse(json)["violations"][0]["code"].as_s.should eq("NoAllocRequired")

      json, _ = invoke.call(scratch, %w(--check checked.adm plain.adm --json), 3)
      lost = JSON.parse(json)
      codes = lost["violations"].as_a.map { |v| v["code"].as_s }
      codes.should contain("NoAllocLost")
      codes.should contain("AwaitElisionRegressed")
      json, _ = invoke.call(scratch, %w(--check checked.adm rewritten.adm --json), 3)
      JSON.parse(json)["violations"].as_a.any? { |v| v["code"].as_s == "AwaitSiteUnmatched" }.should be_true
      json, _ = invoke.call(scratch, %w(--check plain.adm checked.adm --json), 0)
      JSON.parse(json)["status"].as_s.should eq("passed")

      comparison = %w(--diff main.adm --scheduler-replay) + target
      json, _ = invoke.call(fixture, ["--check"] + comparison + ["--json"], 3)
      replay = JSON.parse(json)
      ordinary, _ = invoke.call(fixture, comparison + ["--json"], 0)
      replay["report"].should eq(JSON.parse(ordinary))
      text, _ = invoke.call(fixture, ["--check"] + comparison, 3)
      text.should contain("private -> retained")
      text.should contain("worker.adm:9:19")
      replay["violations"].as_a.map(&.["code"].as_s).should eq(["AwaitElisionRegressed"] * 2)
      # The serial fixture has six static copies at only five source locations.
      json, _ = invoke.call(File.join(fixture, "..", "module_await"), %w(--check main.adm --min-elided-awaits 6 --json) + target, 3)
      JSON.parse(json)["violations"][0]["actual"].as_i.should eq(5)

      {"before" => %w(scalar.adm checked.adm), "after" => %w(checked.adm scalar.adm)}.each do |side, files|
        json, err = invoke.call(scratch, ["--check"] + files + ["--json"], 1)
        err.should be_empty
        refused = JSON.parse(json)
        refused["status"].as_s.should eq("refused")
        refused["side"].as_s.should eq(side)
        refused["report"]?.should be_nil
      end
      json, _ = invoke.call(fixture, ["--check", "main.adm", "--max-run-bytes", "nope"] + target + ["--json"], 2)
      JSON.parse(json)["status"].as_s.should eq("usage_error")
      Dir.children(scratch).sort.should eq((initial + %w(before.adm after.adm checked.adm plain.adm rewritten.adm scalar.adm)).sort)
    end
  end
end
