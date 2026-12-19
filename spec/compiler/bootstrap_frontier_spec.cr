require "spec"
require "file_utils"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private def bootstrap_frontier_compile(root : String, source : String, output : String) : AdamasV2::ProductCompileResult
  provider = AdamasV2::FileSourceProvider.new(
    project_root: root, workspace_id: "bootstrap-frontier", resolution_root_id: "bootstrap-frontier"
  )
  session = AdamasV2::CompileSession.new(
    source_provider: provider,
    unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
    budget: AdamasV2::CompileSessionBudget.new(
      max_units: 8, max_require_edges: 16, max_dependency_depth: 4,
      max_file_bytes: 65_536_i64, max_aggregate_bytes: 65_536_i64,
      parse_budget: AdamasV2::ParseBudget.new(128, 20_000, 256)
    )
  )
  AdamasV2::ProductCompiler.new(
    session: session,
    native_compiler: AdamasV2::NativeSliceCompiler.new(AdamasV2::SpecSupport.toolchain_manifest_path)
  ).compile(
    root_path: File.join(root, source), output_directory: output,
    target: AdamasV2::PinnedCrystalProfileLock::TARGET, mode: "debug"
  )
end

private def bootstrap_entry_parsed?(snapshot : AdamasV2::ParsedSourceSnapshot) : Bool
  snapshot.parses[snapshot.sources.root]?.try(&.status.complete?) == true
end

private def bootstrap_unit_budget_frontier?(snapshot : AdamasV2::ParsedSourceSnapshot, owner : String) : Bool
  return false unless bootstrap_entry_parsed?(snapshot)
  units = snapshot.sources.units
  snapshot.diagnostics.any? do |diagnostic|
    diagnostic.phase.discovery? && diagnostic.code.budget_exceeded? &&
      diagnostic.message == "source unit budget exceeded" &&
      diagnostic.unit.try { |key| units[key]?.try(&.canonical_absolute_path) == owner } == true
  end
end

describe "bounded bootstrap frontier" do
  it "reports the checked-in CLI entry frontier without publishing partial native output" do
    root = File.expand_path("../..", __DIR__)
    scratch = File.tempname(prefix: "adamas-bootstrap-frontier-", suffix: nil)
    Dir.mkdir(scratch)
    begin
      output = File.join(scratch, "native")
      result = bootstrap_frontier_compile(root, "bin/adamas-v2.cr", output)
      snapshot = result.snapshot
      snapshot.sources.units.values.any? { |unit| unit.canonical_absolute_path == File.realpath(File.join(root, "bin/adamas-v2.cr")) }.should be_true
      bootstrap_entry_parsed?(snapshot).should be_true, snapshot.diagnostics.first?.try(&.message)
      if result.compiled?
        # A future improvement must produce a real artifact to count as compilation.
        File.file?(result.native_result.not_nil!.executable_path.not_nil!).should be_true
      else
        result.native_result.should be_nil
        snapshot.readiness.not_ready?.should be_true
        bootstrap_unit_budget_frontier?(snapshot, File.realpath(File.join(root, "src/adamas_v2.cr"))).should be_true,
          snapshot.diagnostics.first?.try(&.message)
        File.exists?(output).should be_false
      end
    ensure
      FileUtils.rm_rf(scratch)
    end
  end

  it "reaches and compiles a local required scalar helper with the same limits" do
    scratch = File.tempname(prefix: "adamas-bootstrap-control-", suffix: nil)
    Dir.mkdir(scratch)
    begin
      File.write(File.join(scratch, "main.cr"), "require \"./helper\"\nanswer()\n")
      File.write(File.join(scratch, "helper.cr"), "def answer\n  42\nend\n")
      result = bootstrap_frontier_compile(scratch, "main.cr", File.join(scratch, "native"))
      result.snapshot.readiness.ready_for_semantic_phase?.should be_true, result.snapshot.diagnostics.first?.try(&.message)
      result.snapshot.sources.local_requires.any? { |edge| edge.literal == "./helper" && edge.resolution.resolved? }.should be_true
      result.compiled?.should be_true, result.native_result.try(&.diagnostic).try(&.message)
      executable = result.native_result.not_nil!.executable_path.not_nil!
      File.file?(executable).should be_true
      Process.run(executable, output: Process::Redirect::Close, error: Process::Redirect::Close).success?.should be_true
    ensure
      FileUtils.rm_rf(scratch)
    end
  end

  it "reports a missing local helper without native publication" do
    scratch = File.tempname(prefix: "adamas-bootstrap-missing-", suffix: nil)
    Dir.mkdir(scratch)
    begin
      File.write(File.join(scratch, "main.cr"), "require \"./helper\"\nanswer()\n")
      output = File.join(scratch, "native")
      result = bootstrap_frontier_compile(scratch, "main.cr", output)
      result.snapshot.readiness.not_ready?.should be_true
      result.snapshot.diagnostics.any? { |diagnostic|
        diagnostic.code.missing_require? && diagnostic.phase.discovery? && !diagnostic.message.empty?
      }.should be_true
      result.native_result.should be_nil
      File.exists?(output).should be_false
    ensure
      FileUtils.rm_rf(scratch)
    end
  end

  it "does not classify an invalid entry as the discovery budget frontier" do
    scratch = File.tempname(prefix: "adamas-bootstrap-invalid-", suffix: nil)
    Dir.mkdir(scratch)
    begin
      File.write(File.join(scratch, "main.cr"), "def broken(\n")
      output = File.join(scratch, "native")
      result = bootstrap_frontier_compile(scratch, "main.cr", output)
      bootstrap_entry_parsed?(result.snapshot).should be_false
      result.snapshot.diagnostics.any?(&.phase.parse?).should be_true
      bootstrap_unit_budget_frontier?(result.snapshot, File.join(scratch, "src/adamas_v2.cr")).should be_false
      result.native_result.should be_nil
      File.exists?(output).should be_false
    ensure
      FileUtils.rm_rf(scratch)
    end
  end
end
