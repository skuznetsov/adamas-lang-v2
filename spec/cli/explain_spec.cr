require "spec"
require "json"
require "../../src/adamas_v2"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

private alias ExplainBridge = AdamasV2::SpecSupport::NativeInstanceBridge

describe "adamas explain" do
  it "reports only established scheduler facts and never publishes the scratch build" do
    src, _ = ExplainBridge.pinned_roots
    crystal = File.join(File.dirname(src), ".build", "crystal")
    root = File.realpath(File.expand_path("../..", __DIR__))
    fixtures = File.join(root, "spec/native/fixtures/hosted_scheduler")
    manifest = AdamasV2::SpecSupport.toolchain_manifest_path

    ExplainBridge.with_scratch("cli-explain") do |scratch|
      cli = File.join(scratch, "adamas")
      Process.run(crystal, ["build", File.join(root, "bin/adamas-v2.cr"), "-o", cli],
        output: Process::Redirect::Inherit, error: Process::Redirect::Inherit).success?.should be_true
      temp = File.join(scratch, "private")
      Dir.mkdir(temp)
      project = File.join(fixtures, "module_record_await")
      alias_path = File.join(scratch, "project")
      File.symlink(project, alias_path)
      initial = Dir.children(scratch)
      env = {"TMPDIR" => temp, "ADAMAS_TOOLCHAIN_MANIFEST" => manifest}
      invoke = ->(directory : String, args : Array(String), expected : Int32) do
        out_io, err_io = IO::Memory.new, IO::Memory.new
        status = Process.run(cli, ["explain"] + args, chdir: directory, env: env, output: out_io, error: err_io)
        status.exit_code.should eq(expected), "#{args} #{out_io} #{err_io}"
        Dir.children(temp).should be_empty
        {out_io.to_s, err_io.to_s}
      end

      text, err = invoke.call(scratch, %w(main.adm --project-root project --mode release), 0)
      err.should be_empty
      text.should contain("  main.adm:13:")
      text.should contain("declared at worker.adm:4:1")
      text.should contain("await worker  elided (private)")
      text.should contain("await side  retained")
      text.should contain("separate observation turn")
      text.should contain("Largest assigned frame")
      text.should contain("Mach-O")

      json, err = invoke.call(scratch, ["--project-root", project, "--source", "main.adm", "--json",
                                        "--scheduler-replay", "--target", "aarch64-unknown-linux-gnu", "--toolchain-manifest",
                                        File.join(root, "tools/native/linux-aarch64.json")], 0)
      err.should be_empty
      report = JSON.parse(json)
      report["schema_version"].as_i.should eq(1)
      report["status"].as_s.should eq("explained")
      report["source_units"].as_i.should eq(4)
      report["variant"].as_s.should eq("replay")
      report["awaits"].as_a.size.should eq(6)
      report["awaits"].as_a.each { |site| site["decision"].as_s.should eq("retained") }
      report["awaits"].as_a.first["reason"].as_s.should contain("replay")
      report["no_alloc"]["status"].as_s.should eq("proved")
      %w(source ir object).each { |gate| report["no_alloc"][gate].as_bool.should be_true }
      report["no_alloc"]["object_format"].as_s.should eq("ELF")
      report["memory"]["frame_capacity_words"].as_i.should eq(report["memory"]["frame_words"].as_i)
      report["memory"]["task_capacity"].as_i.should eq(4)
      report["memory"]["pool_bytes"].as_i.should eq(4)
      report["memory"]["task_bytes"].as_i.should be < 640
      report["memory"]["run_bytes"].as_i.should be < 61_312
      report["memory"]["run_bytes"].as_i.should be > report["memory"]["pool_bytes"].as_i
      report["object_path"]?.should be_nil

      json, _ = invoke.call(fixtures, %w(profile.adm --scheduler-profile --json), 0)
      profile = JSON.parse(json)
      profile["variant"].as_s.should eq("profile")
      profile["awaits"].as_a.first["decision"].as_s.should eq("io")
      profile["no_alloc"]["ir_kernel_helpers"].as_a.should_not be_empty

      json, _ = invoke.call(fixtures, %w(exact_prefix.adm --json), 0)
      exact = JSON.parse(json)
      exact["no_alloc"]["status"].as_s.should eq("proved")
      prefix, read = exact["awaits"].as_a.first(2)
      prefix["callee"].as_s.should eq("read_into")
      prefix["error_type"].raw.should be_nil
      read["callee"].as_s.should eq("read_exactly_into")
      read["decision"].as_s.should eq("io")
      read["success_words"].as_i.should eq(1)
      read["error_type"].as_s.should eq("ExactReadError")
      read["error_words"].as_i.should eq(3)
      read["separate_observation"].as_bool.should be_false

      source = File.join(scratch, "main.adm")
      unannotated = <<-ADM
        async def reply() : Int32
          42
        end
        fun read_value() : Int32
          scope do
            await reply()
          end
        end
        ADM
      File.write(source, unannotated.gsub("\n", "\r\n"))
      json, _ = invoke.call(scratch, %w(main.adm --json), 0)
      unchecked = JSON.parse(json)
      unchecked["no_alloc"]["status"].as_s.should eq("not_requested")
      %w(source ir object).each { |gate| unchecked["no_alloc"][gate].as_bool.should be_false }
      site = unchecked["awaits"].as_a.first
      site["decision"].as_s.should eq("retained")
      site["location"]["line"].as_i.should eq(6)
      site["location"]["column"].as_i.should eq(5)

      checked = unannotated.gsub(" : Int32", " : Int32 no alloc")
      File.write(source, checked.sub("  42", "  yield_now()\n  42"))
      json, _ = invoke.call(scratch, %w(main.adm --json), 0)
      retained = JSON.parse(json)["awaits"].as_a.first
      retained["decision"].as_s.should eq("retained")
      retained["reason"].as_s.should contain("found 2 statements in reply")

      File.write(source, checked.sub("await reply()", "await (reply())"))
      json, _ = invoke.call(scratch, %w(main.adm --json), 0)
      JSON.parse(json)["awaits"].as_a.first["reason"].as_s.should contain("direct async call")

      File.write(source, "fun purely_scalar() : Int32\n  42\nend\n")
      json, _ = invoke.call(scratch, %w(main.adm --json), 1)
      refused = JSON.parse(json)
      refused["status"].as_s.should eq("refused")
      refused["diagnostics"].as_a.first["code"].as_s.should eq("UnsupportedSyntax")
      refused["no_alloc"]?.should be_nil
      refused["awaits"]?.should be_nil
      out, err = invoke.call(scratch, %w(main.adm), 1)
      out.should be_empty
      err.should contain("requires a scheduled Adamas program")
      ["--output-dir out", "--source main.adm", "--scheduler-profile --scheduler-replay", "--json --json"].each do |args|
        invoke.call(scratch, ["main.adm"] + args.split, 2)
      end
      Dir.children(scratch).sort.should eq((initial + ["main.adm"]).sort)
    end
  end
end
