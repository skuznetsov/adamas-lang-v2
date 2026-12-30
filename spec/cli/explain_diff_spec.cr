require "spec"
require "json"
require "../../src/adamas_v2"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

private alias ExplainDiffBridge = AdamasV2::SpecSupport::NativeInstanceBridge

describe "adamas explain --diff" do
  it "compares reports, matches shifted sites, and refuses incomplete comparisons" do
    src, _ = ExplainDiffBridge.pinned_roots
    crystal = File.join(File.dirname(src), ".build", "crystal")
    root = File.realpath(File.expand_path("../..", __DIR__))
    fixtures = File.join(root, "spec/native/fixtures/hosted_scheduler")
    fixture = File.join(fixtures, "module_record_await")
    manifest = AdamasV2::SpecSupport.toolchain_manifest_path
    linux_manifest = File.join(root, "tools/native/linux-aarch64.json")

    ExplainDiffBridge.with_scratch("cli-explain-diff") do |scratch|
      cli = File.join(scratch, "adamas")
      Process.run(crystal, ["build", File.join(root, "bin/adamas-v2.cr"), "-o", cli],
        output: Process::Redirect::Inherit, error: Process::Redirect::Inherit).success?.should be_true
      temp = File.join(scratch, "private")
      Dir.mkdir(temp)
      initial = Dir.children(scratch)
      env = {"TMPDIR" => temp, "ADAMAS_TOOLCHAIN_MANIFEST" => manifest}
      target = ["--target", "aarch64-unknown-linux-gnu", "--toolchain-manifest", linux_manifest]
      invoke = ->(directory : String, args : Array(String), expected : Int32) do
        out_io, err_io = IO::Memory.new, IO::Memory.new
        status = Process.run(cli, ["explain"] + args, chdir: directory, env: env, output: out_io, error: err_io)
        status.exit_code.should eq(expected), "#{args} #{out_io} #{err_io}"
        Dir.children(temp).should be_empty
        {out_io.to_s, err_io.to_s}
      end

      json, err = invoke.call(fixture, ["--diff", "main.adm", "--scheduler-replay"] + target + ["--json"], 0)
      err.should be_empty
      comparison = JSON.parse(json)
      comparison["schema_version"].as_i.should eq(1)
      comparison["status"].as_s.should eq("compared")
      comparison["changed"].as_bool.should be_true
      before, after = comparison["before"], comparison["after"]
      {before, after}.each do |report|
        report["schema_version"].as_i.should eq(1)
        report["status"].as_s.should eq("explained")
        report["source"]?.should_not be_nil
        report["awaits"].as_a.size.should eq(6)
        report["no_alloc"]["status"].as_s.should eq("proved")
      end
      before["variant"].as_s.should eq("native")
      after["variant"].as_s.should eq("replay")

      awaits = comparison["awaits"]
      awaits["added"].as_i.should eq(0)
      awaits["removed"].as_i.should eq(0)
      awaits["changed"].as_i.should eq(2)
      awaits["unchanged"].as_i.should eq(4)
      sites = awaits["sites"].as_a
      %w(before after).each do |side|
        sites.flat_map { |site| site[side].as_a.map(&.as_i) }.sort.should eq((0..5).to_a)
        sites.select { |site| site["status"].as_s == "changed" }.flat_map { |site| site[side].as_a.map(&.as_i) }.should eq([0, 5])
      end
      before_awaits, after_awaits = before["awaits"].as_a, after["awaits"].as_a
      {before_awaits, after_awaits}.each do |report_awaits|
        report_awaits[0]["error_words"].as_i.should eq(6)
        report_awaits[5]["error_words"].as_i.should eq(2)
        report_awaits[0]["separate_observation"].as_bool.should be_true
        report_awaits[5]["separate_observation"].as_bool.should be_true
      end
      memory_delta = comparison["memory_delta"]
      %w(run_bytes task_bytes task_capacity pool_bytes frame_capacity_words frame_words).each do |field|
        memory_delta[field].as_i.should eq(after["memory"][field].as_i - before["memory"][field].as_i)
      end
      no_alloc_delta = comparison["no_alloc_delta"]
      no_alloc_delta["changed"].as_bool.should be_false
      no_alloc_delta["helpers_comparable"].as_bool.should be_true
      no_alloc_delta["helpers_added"].as_a.should be_empty
      no_alloc_delta["helpers_removed"].as_a.should be_empty

      human, err = invoke.call(fixture, ["--diff", "main.adm", "--scheduler-replay"] + target, 0)
      err.should be_empty
      ["Await decisions", "Scheduler memory", "Whole-invocation no alloc"].each { |heading| human.should contain(heading) }
      human.should contain("private -> retained")

      json, _ = invoke.call(fixtures, %w(--diff module_await/main.adm --scheduler-replay --json), 0)
      serial = JSON.parse(json)
      serial["awaits"]["changed"].as_i.should eq(5)
      leaves = serial["awaits"]["sites"].as_a.compact_map do |site|
        left = serial["before"]["awaits"][site["before"][0].as_i]
        right = serial["after"]["awaits"][site["after"][0].as_i]
        next unless left["callee"].as_s == "leaf"
        left["declaration"].should eq(right["declaration"])
        {File.basename(left["location"]["path"].as_s), left["instances"].as_i, right["instances"].as_i}
      end
      leaves.sort.should eq([{"left.adm", 2, 1}, {"right.adm", 1, 1}])

      json, _ = invoke.call(fixtures, %w(--diff --source profile.adm --scheduler-profile --json), 0)
      profile = JSON.parse(json)
      profile["before"]["variant"].as_s.should eq("native")
      profile["after"]["variant"].as_s.should eq("profile")
      profile["memory_delta"]["run_bytes"].as_i.should be > 0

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
      before_path = File.join(scratch, "before.adm")
      after_path = File.join(scratch, "after.adm")
      File.write(before_path, simple)
      File.write(after_path, "\n\n" + simple)
      json, err = invoke.call(scratch, ["--diff", "before.adm", "after.adm", "--json"], 0)
      err.should be_empty
      shifted = JSON.parse(json)
      shifted["changed"].as_bool.should be_false
      shifted["awaits"]["changed"].as_i.should eq(0)
      shifted["awaits"]["unchanged"].as_i.should eq(1)
      shifted["awaits"]["sites"].as_a.first["status"].as_s.should eq("unchanged")
      shifted["awaits"]["sites"].as_a.first["before"].as_a.map(&.as_i).should eq([0_i64])
      shifted["awaits"]["sites"].as_a.first["after"].as_a.map(&.as_i).should eq([0_i64])

      contracted_path = File.join(scratch, "contracted.adm")
      uncontracted_path = File.join(scratch, "uncontracted.adm")
      contracted = simple.gsub(" : Int32", " : Int32 no alloc")
      File.write(contracted_path, contracted)
      File.write(uncontracted_path, "\n" + simple)
      json, err = invoke.call(scratch, ["--diff", "contracted.adm", "uncontracted.adm", "--json"], 0)
      err.should be_empty
      removed_contract = JSON.parse(json)
      removed_contract["before"]["awaits"].as_a.first["decision"].as_s.should eq("serial")
      removed_contract["after"]["awaits"].as_a.first["decision"].as_s.should eq("retained")
      removed_contract["after"]["no_alloc"]["status"].as_s.should eq("not_requested")
      removed_contract["no_alloc_delta"]["changed"].as_bool.should be_true

      removed_contract["no_alloc_delta"]["helpers_comparable"].as_bool.should be_false
      json, _ = invoke.call(scratch, %w(--diff uncontracted.adm contracted.adm --json), 0)
      added_contract = JSON.parse(json)
      added_contract["after"]["no_alloc"]["status"].as_s.should eq("proved")
      added_contract["no_alloc_delta"]["changed"].as_bool.should be_true

      # The larger branch fixes the peak. The extra await changes no
      # memory or proof field, and individual duplicates cannot be paired.
      repeated = <<-ADM
        async def reply() : Int32 no alloc
          42
        end
        fun read_value(n : Int32) : Int32 no alloc
          scope do
            if n == 0
              x = 2
              y = 9
              z = 11
              (x * y + z) * (x * z + y)
            else
              a = await reply()
              b = await reply()
              a + b
            end
          end
        end
        ADM
      File.write(before_path, repeated)
      File.write(after_path, repeated.sub("a + b", "c = await reply()\n      a + b + c"))
      json, _ = invoke.call(scratch, %w(--diff before.adm after.adm --json), 0)
      group = JSON.parse(json)
      group["memory_delta"].as_h.values.all? { |v| v.as_i == 0 }.should be_true
      group["no_alloc_delta"]["changed"].as_bool.should be_false
      group["complete"].as_bool.should be_false
      group["changed"].as_bool.should be_true
      group["awaits"]["ambiguous"].as_i.should eq(1)
      group["awaits"]["sites"][0]["group_changed"].as_bool.should be_true

      scalar_path = File.join(scratch, "scalar.adm")
      File.write(scalar_path, "fun purely_scalar() : Int32\n  42\nend\n")
      {"before" => %w(scalar.adm before.adm), "after" => %w(before.adm scalar.adm)}.each do |side, files|
        json, err = invoke.call(scratch, %w(--diff --json) + files, 1)
        err.should be_empty
        refused = JSON.parse(json)
        refused["status"].as_s.should eq("refused")
        refused["side"].as_s.should eq(side)
        refused["diagnostics"][0]["code"].as_s.should eq("UnsupportedSyntax")
        %w(before after awaits memory_delta no_alloc_delta).each { |key| refused[key]?.should be_nil }
      end
      output, err = invoke.call(scratch, ["--diff", "scalar.adm", "before.adm"], 1)
      output.should be_empty
      err.should contain("before")

      output, _ = invoke.call(scratch, ["--diff", "before.adm", "--json"], 2)
      JSON.parse(output)["status"].as_s.should eq("usage_error")
      invoke.call(scratch, %w(--diff before.adm after.adm --scheduler-replay --scheduler-profile --json), 2)
      invoke.call(scratch, %w(--diff --source before.adm after.adm), 2)
      invoke.call(scratch, %w(--diff before.adm --source after.adm), 2)
      Dir.children(scratch).sort.should eq((initial + %w(after.adm before.adm contracted.adm scalar.adm uncontracted.adm)).sort)
    end
  end
end
