require "spec"
require "json"
require "../../src/adamas_v2"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

private alias ExplainBaselineBridge = AdamasV2::SpecSupport::NativeInstanceBridge

describe "adamas explain --baseline" do
  it "saves portable references and checks or compares one fresh candidate" do
    src, _ = ExplainBaselineBridge.pinned_roots
    crystal = File.join(File.dirname(src), ".build", "crystal")
    root = File.realpath(File.expand_path("../..", __DIR__))
    manifest = AdamasV2::SpecSupport.toolchain_manifest_path

    ExplainBaselineBridge.with_scratch("cli-explain-baseline") do |scratch|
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

      checked = <<-ADM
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
      File.write(File.join(scratch, "main.adm"), checked)
      saved, err = invoke.call(scratch, %w(--baseline saved.json main.adm --json), 0)
      err.should be_empty
      JSON.parse(saved)["status"].as_s.should eq("baseline_saved")
      baseline = File.read(File.join(scratch, "saved.json"))
      baseline.should_not contain(scratch)
      baseline.should_not contain("await first(1)")
      baseline.should_not contain("yield_now()")
      digest = JSON.parse(saved)["sha256"].as_s
      JSON.parse(baseline)["sha256"].as_s.should eq(digest)

      elsewhere = File.join(scratch, "elsewhere")
      Dir.mkdir(elsewhere)
      File.write(File.join(elsewhere, "main.adm"), checked)
      invoke.call(elsewhere, %w(--baseline saved.json main.adm --json), 0)
      File.read(File.join(elsewhere, "saved.json")).should eq(baseline)

      moved = File.join(scratch, "moved")
      Dir.mkdir(moved)
      File.write(File.join(moved, "saved.json"), baseline)
      File.write(File.join(moved, "main.adm"), checked)
      File.delete(File.join(scratch, "main.adm"))
      File.delete(File.join(elsewhere, "main.adm"))
      check_args = %w(--check --baseline saved.json main.adm --require-no-alloc --min-elided-awaits 1 --json)
      exact_json, err = invoke.call(moved, check_args, 0)
      err.should be_empty
      exact = JSON.parse(exact_json)
      exact["status"].as_s.should eq("passed")
      report = exact["report"]
      report["before"]["status"].as_s.should eq("explained")
      report["after"]["status"].as_s.should eq("explained")
      run_bytes = report["before"]["memory"]["run_bytes"].as_i
      report["before"]["baseline_sha256"].as_s.should eq(digest)
      run_bytes.should be > 0
      invoke.call(moved, check_args + ["--max-run-bytes", run_bytes.to_s], 0)
      over, _ = invoke.call(moved, check_args + ["--max-run-bytes", (run_bytes - 1).to_s], 3)
      JSON.parse(over)["violations"].as_a.map(&.["code"].as_s).should eq(["MemoryLimitExceeded"])

      File.write(File.join(moved, "main.adm"), "\n\n" + checked)
      shifted, _ = invoke.call(moved, check_args, 0)
      JSON.parse(shifted)["violations"].as_a.should be_empty
      diff, _ = invoke.call(moved, %w(--diff --baseline saved.json main.adm --json), 0)
      JSON.parse(diff)["changed"].as_bool.should be_false
      File.read(File.join(moved, "saved.json")).should eq(baseline)

      swapped = checked.sub("  yield_now()\n", "").sub("  n + 1", "  yield_now()\n  n + 1")
      File.write(File.join(moved, "main.adm"), swapped)
      swapped_json, _ = invoke.call(moved, %w(--check --baseline saved.json main.adm --json), 3)
      regression = JSON.parse(swapped_json)
      regression["elided_awaits"].as_i.should eq(1)
      regression["violations"].as_a.map(&.["code"].as_s).should eq(["AwaitElisionRegressed"])

      plain = checked.gsub(" no alloc", "")
      File.write(File.join(moved, "main.adm"), plain)
      failed_json, _ = invoke.call(moved, check_args, 3)
      codes = JSON.parse(failed_json)["violations"].as_a.map { |v| v["code"].as_s }
      codes.should contain("NoAllocLost")
      codes.should contain("AwaitElisionRegressed")
      codes.should contain("TooFewElidedAwaits")

      {"truncated.json" => "{", "ordinary.json" => report["after"].to_json}.each do |name, bytes|
        File.write(File.join(moved, name), bytes)
        json, _ = invoke.call(moved, ["--check", "--baseline", name, "main.adm", "--json"], 1)
        refused = JSON.parse(json)
        refused["status"].as_s.should eq("refused")
        refused["side"].as_s.should eq("before")
        %w(report before after violations).each { |key| refused[key]?.should be_nil }
      end
      missing, _ = invoke.call(moved, %w(--check --baseline missing.json main.adm --json), 1)
      JSON.parse(missing)["side"].as_s.should eq("before")
      mode, _ = invoke.call(moved, %w(--check --baseline saved.json main.adm --mode release --json), 1)
      JSON.parse(mode)["side"].as_s.should eq("before")

      File.write(File.join(moved, "main.adm"), "fun scalar() : Int32\n  42\nend\n")
      after, _ = invoke.call(moved, %w(--check --baseline saved.json main.adm --json), 1)
      refused_after = JSON.parse(after)
      refused_after["status"].as_s.should eq("refused")
      refused_after["side"].as_s.should eq("after")
      refused_after["report"]?.should be_nil

      File.write(File.join(moved, "main.adm"), checked.sub("compare_pair", "another_pair"))
      other, _ = invoke.call(moved, check_args, 1)
      JSON.parse(other)["diagnostics"][0]["code"].as_s.should eq("BaselineMismatch")
      File.write(File.join(moved, "other.adm"), checked)
      renamed, _ = invoke.call(moved, %w(--check --baseline saved.json other.adm --json), 1)
      JSON.parse(renamed)["diagnostics"][0]["code"].as_s.should eq("BaselineMismatch")

      File.write(File.join(moved, "main.adm"), checked)
      again, _ = invoke.call(moved, %w(--baseline saved.json main.adm --json), 1)
      JSON.parse(again)["diagnostics"][0]["code"].as_s.should eq("OutputExists")
      File.read(File.join(moved, "saved.json")).should eq(baseline)

      File.symlink("saved.json", File.join(moved, "link.json"))
      link, _ = invoke.call(moved, %w(--check --baseline link.json main.adm --json), 1)
      JSON.parse(link)["diagnostics"][0]["code"].as_s.should eq("BaselineUnavailable")
      link, _ = invoke.call(moved, %w(--baseline link.json main.adm --json), 1)
      JSON.parse(link)["diagnostics"][0]["code"].as_s.should eq("OutputExists")
      missing_dir, _ = invoke.call(moved, %w(--baseline missing/saved.json main.adm --json), 1)
      JSON.parse(missing_dir)["diagnostics"][0]["code"].as_s.should eq("BaselineWriteFailed")
      File.read(File.join(moved, "saved.json")).should eq(baseline)
      Dir.children(moved).select(&.starts_with?(".adamas-baseline")).should be_empty

      # Resolve both private leaf workers relative to a nested entry.
      fixtures = File.join(root, "spec/native/fixtures/hosted_scheduler")
      modules = File.join(fixtures, "module_await")
      Dir.mkdir(File.join(moved, "src"))
      File.write(File.join(moved, "src/main.adm"), File.read(File.join(modules, "main.adm")).gsub(%("./), %("../)))
      %w(left.adm right.adm).each { |file| File.copy(File.join(modules, file), File.join(moved, file)) }
      nested = %w(--baseline nested.json src/main.adm --json)
      invoke.call(moved, nested, 0)
      nested_json, _ = invoke.call(moved, nested + %w(--check), 0)
      pair = JSON.parse(nested_json)["report"]
      pair["changed"].as_bool.should be_false
      pair["awaits"]["unchanged"].as_i.should eq(5)
      workers = pair["before"]["awaits"].as_a.select { |row| row["callee"].as_s? == "leaf" }
      workers.map { |row| {row["declaration"]["path"].as_s, row["instances"].as_i} }.sort.should eq([{"left.adm", 2}, {"right.adm", 1}])

      # A saved comparison must never force the candidate back to native.
      File.copy(File.join(fixtures, "profile.adm"), File.join(moved, "profile.adm"))
      %w(profile replay).each do |variant|
        options = ["--baseline", "#{variant}.json", "profile.adm", "--scheduler-#{variant}", "--json"]
        invoke.call(moved, options, 0)
        compared, _ = invoke.call(moved, options + %w(--diff), 0)
        pair = JSON.parse(compared)
        pair["before"]["variant"].as_s.should eq(variant)
        pair["after"]["variant"].as_s.should eq(variant)
        pair["changed"].as_bool.should be_false
      end
    end
  end
end
