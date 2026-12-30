require "spec"
require "file_utils"
require "../../src/adamas_v2"
require "../support/pinned_crystal_source_workspace"

private class AdamasModuleCaptureWorkspace
  @@next_id = 0

  getter root : String
  @base : String

  def initialize
    @@next_id += 1
    runtime_root = ENV["TMPDIR"]? || Dir.tempdir
    @base = File.join(runtime_root, "adamas-module-capture-#{Process.pid}-#{@@next_id}")
    FileUtils.mkdir_p(@base)
    @base = File.realpath(@base)
    @root = File.join(@base, "project")
    FileUtils.mkdir_p(@root)
  end

  def write(path : String, source : String) : Nil
    absolute_path = File.join(@root, path)
    FileUtils.mkdir_p(File.dirname(absolute_path))
    File.write(absolute_path, source)
  end

  def absolute(path : String) : String
    File.expand_path(path, @root)
  end

  def remove : Nil
    FileUtils.rm_rf(@base)
  end
end

private def adamas_module_session(
  workspace : AdamasModuleCaptureWorkspace,
  *,
  experimental_adamas : Bool = true,
  pinned : AdamasV2::PinnedCrystalSourceEnvironment? = nil,
) : AdamasV2::CompileSession
  AdamasV2::CompileSession.new(
    source_provider: AdamasV2::FileSourceProvider.new(
      project_root: workspace.root,
      workspace_id: "adamas-module-capture-spec",
      resolution_root_id: "adamas-module-capture-spec-root"
    ),
    unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
    budget: AdamasV2::CompileSessionBudget.new(
      max_units: 16,
      max_require_edges: 32,
      max_dependency_depth: 8,
      max_file_bytes: 65_536_i64,
      max_aggregate_bytes: 262_144_i64,
      parse_budget: AdamasV2::ParseBudget.new
    ),
    pinned_configuration: pinned,
    experimental_adamas: experimental_adamas
  )
end

private def adamas_module_nominal_budget : AdamasV2::ProjectNominalIndexBudget
  AdamasV2::ProjectNominalIndexBudget.new(
    max_units: 16,
    max_nodes: 4096_i64,
    max_require_edges: 32_i64,
    max_events: 4096_i64,
    max_unit_depth: 8,
    max_ast_depth: 128,
    max_total_source_bytes: 262_144_i64
  )
end

private def adamas_module_force_nominal_ready(
  snapshot : AdamasV2::ParsedSourceSnapshot,
  edges : Array(AdamasV2::LocalRequireEdge) = snapshot.sources.local_requires,
  units : Hash(AdamasV2::SourceUnitKey, AdamasV2::CapturedUnit) = snapshot.sources.units,
) : AdamasV2::ParsedSourceSnapshot
  sources = AdamasV2::ProjectSourceSnapshot.new(
    snapshot.sources.root,
    units,
    edges,
    AdamasV2::SourceClosureStatus::CapturedForLocalProfile,
    AdamasV2::SourceCaptureStatus::Stable,
    [] of AdamasV2::PinnedRequireEdge,
    false,
    snapshot.sources.canonical_project_root
  )
  AdamasV2::ParsedSourceSnapshot.new(sources, snapshot.parses, ([] of AdamasV2::CompileDiagnostic), AdamasV2::CompileReadiness::ReadyForSemanticPhase)
end

describe "explicit local Adamas modules" do
  it "captures extensionless .adm imports, permits diamonds, and seals the graph nominally" do
    workspace = AdamasModuleCaptureWorkspace.new
    begin
      workspace.write("root.adm", "import \"./nested/left\"\nimport \"./right\"\n")
      workspace.write("nested/left.adm", "import \"../shared\"\n40\n")
      workspace.write("right.adm", "import \"./shared\"\n2\n")
      workspace.write("shared.adm", "1\n")
      snapshot = adamas_module_session(workspace).run(root_path: workspace.absolute("root.adm"))

      snapshot.readiness.ready_for_semantic_phase?.should be_true
      snapshot.diagnostic_count.should eq(0)
      snapshot.sources.unit_count.should eq(4)
      snapshot.sources.require_edge_count.should eq(4)
      snapshot.sources.units.values.all?(&.language_profile.experimental_adamas?).should be_true
      snapshot.sources.units.values.all?(&.canonical_absolute_path.ends_with?(".adm")).should be_true
      snapshot.sources.local_requires.map(&.literal).should eq(["./nested/left", "../shared", "./right", "./shared"])
      snapshot.sources.local_requires.all?(&.resolution.resolved?).should be_true
      AdamasV2::ProjectNominalIndexBuilder.build(snapshot, adamas_module_nominal_budget).should be_a(
        AdamasV2::ProjectNominalIndexed
      )

      right = snapshot.sources.units.values.find(&.canonical_absolute_path.ends_with?("/right.adm")).not_nil!
      wrong_target_edges = snapshot.sources.local_requires
      wrong_target_edges[0] = wrong_target_edges[0].with_resolution(right.key, AdamasV2::LocalRequireResolution::Resolved)
      wrong_target = AdamasV2::ProjectNominalIndexBuilder.build(
        adamas_module_force_nominal_ready(snapshot, wrong_target_edges), adamas_module_nominal_budget
      )
      wrong_target.should be_a(AdamasV2::ProjectNominalRejected)
      wrong_target.as(AdamasV2::ProjectNominalRejected).diagnostics.first.as(
        AdamasV2::ProjectNominalInputDiagnostic
      ).code.should eq("InvalidModuleImportPath")

      first_edge = snapshot.sources.local_requires.first
      shared = snapshot.sources.units.values.find(&.canonical_absolute_path.ends_with?("/shared.adm")).not_nil!
      forged_spelling = AdamasV2::LocalRequireEdge.new(
        first_edge.consumer,
        first_edge.consumer_revision,
        "./shared",
        first_edge.source_range,
        first_edge.ordinal,
        shared.key,
        AdamasV2::LocalRequireResolution::Resolved
      )
      wrong_spelling_edges = snapshot.sources.local_requires
      wrong_spelling_edges[0] = forged_spelling
      wrong_spelling = AdamasV2::ProjectNominalIndexBuilder.build(
        adamas_module_force_nominal_ready(snapshot, wrong_spelling_edges), adamas_module_nominal_budget
      )
      wrong_spelling.should be_a(AdamasV2::ProjectNominalRejected)
      wrong_spelling.as(AdamasV2::ProjectNominalRejected).diagnostics.first.as(
        AdamasV2::ProjectNominalInputDiagnostic
      ).code.should eq("RequireEdgeSourceMismatch")

      wrong_profile_units = snapshot.sources.units
      left = wrong_profile_units.values.find(&.canonical_absolute_path.ends_with?("/nested/left.adm")).not_nil!
      wrong_profile_units[left.key] = AdamasV2::CapturedUnit.new(left.canonical_absolute_path, left.revision, left.discovery_ordinal)
      wrong_profile = AdamasV2::ProjectNominalIndexBuilder.build(
        adamas_module_force_nominal_ready(snapshot, units: wrong_profile_units), adamas_module_nominal_budget
      )
      wrong_profile.should be_a(AdamasV2::ProjectNominalRejected)
      wrong_profile.as(AdamasV2::ProjectNominalRejected).diagnostics.first.as(
        AdamasV2::ProjectNominalInputDiagnostic
      ).code.should eq("MixedLanguageProfiles")

      workspace.write("isolated.adm", "42\n")
      isolated = adamas_module_session(workspace).run(root_path: workspace.absolute("isolated.adm"))
      isolated_without_root_metadata = AdamasV2::ProjectSourceSnapshot.new(
        isolated.sources.root,
        isolated.sources.units,
        isolated.sources.local_requires,
        isolated.sources.closure_status,
        isolated.sources.capture_status,
        isolated.sources.pinned_requires,
        isolated.sources.contains_pinned_sources?
      )
      isolated_snapshot = AdamasV2::ParsedSourceSnapshot.new(
        isolated_without_root_metadata,
        isolated.parses,
        isolated.diagnostics,
        isolated.readiness
      )
      AdamasV2::ProjectNominalIndexBuilder.build(isolated_snapshot, adamas_module_nominal_budget).should be_a(
        AdamasV2::ProjectNominalIndexed
      )
    ensure
      workspace.remove
    end
  end

  it "rejects duplicate direct imports and rechecks duplicates at nominal validation" do
    workspace = AdamasModuleCaptureWorkspace.new
    begin
      workspace.write("root.adm", "import \"./digits\"\nimport \"./digits\"\n")
      workspace.write("digits.adm", "42\n")
      snapshot = adamas_module_session(workspace).run(root_path: workspace.absolute("root.adm"))

      snapshot.readiness.not_ready?.should be_true
      snapshot.diagnostics.any? { |diagnostic| diagnostic.code.to_s == "DuplicateModuleImport" }.should be_true
      snapshot.sources.unit_count.should eq(2)
      snapshot.sources.local_requires.size.should eq(2)
      snapshot.sources.local_requires.all?(&.resolution.resolved?).should be_true

      forged_ready = adamas_module_force_nominal_ready(snapshot)
      built = AdamasV2::ProjectNominalIndexBuilder.build(forged_ready, adamas_module_nominal_budget)
      built.should be_a(AdamasV2::ProjectNominalRejected)
      built.as(AdamasV2::ProjectNominalRejected).diagnostics.first.as(
        AdamasV2::ProjectNominalInputDiagnostic
      ).code.should eq("DuplicateModuleImport")
    ensure
      workspace.remove
    end
  end

  it "rejects self and indirect import cycles and rechecks a forged cycle nominally" do
    workspace = AdamasModuleCaptureWorkspace.new
    begin
      workspace.write("root.adm", "import \"./child\"\n")
      workspace.write("child.adm", "import \"./root\"\n")
      snapshot = adamas_module_session(workspace).run(root_path: workspace.absolute("root.adm"))

      snapshot.readiness.not_ready?.should be_true
      snapshot.sources.closure_status.cycle?.should be_true
      snapshot.diagnostics.any? { |diagnostic| diagnostic.code.require_cycle? }.should be_true
      cycle_edge = snapshot.sources.local_requires.last
      cycle_edge.resolution.cycle?.should be_true
      cycle_edge.target.should eq(snapshot.sources.root)

      forged_edges = snapshot.sources.local_requires.map do |edge|
        edge.with_resolution(edge.target, AdamasV2::LocalRequireResolution::Resolved)
      end
      forged_ready = adamas_module_force_nominal_ready(snapshot, forged_edges)
      built = AdamasV2::ProjectNominalIndexBuilder.build(forged_ready, adamas_module_nominal_budget)
      built.should be_a(AdamasV2::ProjectNominalRejected)
      built.as(AdamasV2::ProjectNominalRejected).diagnostics.first.as(
        AdamasV2::ProjectNominalInputDiagnostic
      ).code.should eq("ModuleImportCycle")

      workspace.write("root.adm", "import \"./root\"\n")
      self_cycle = adamas_module_session(workspace).run(root_path: workspace.absolute("root.adm"))
      self_cycle.readiness.not_ready?.should be_true
      self_cycle.sources.closure_status.cycle?.should be_true
      self_cycle.sources.local_requires.first.target.should eq(self_cycle.sources.root)
    ensure
      workspace.remove
    end
  end

  it "rejects alternate spellings and symlinks without admitting another unit" do
    workspace = AdamasModuleCaptureWorkspace.new
    begin
      workspace.write("nested/digits.adm", "42\n")
      File.symlink(workspace.absolute("nested/digits.adm"), workspace.absolute("alias.adm"))
      File.symlink(workspace.absolute("nested"), workspace.absolute("link"))
      session = adamas_module_session(workspace)
      {"./nested/digits.adm", "./nested/digits.cr", "./nested/../alias", "./nested//digits", "./alias", "./link/digits", "./nested/*", "/digits"}.each do |path|
        workspace.write("root.adm", "import \"#{path}\"\n")
        snapshot = session.run(root_path: workspace.absolute("root.adm"))
        snapshot.readiness.not_ready?.should be_true, path
        snapshot.sources.unit_count.should eq(1)
        snapshot.diagnostics.first.message.should contain("import")
      end
    ensure
      workspace.remove
    end
  end

  it "does not fall back to .cr or pinned sources and keeps ordinary .adm require separate" do
    workspace = AdamasModuleCaptureWorkspace.new
    pinned_workspace = AdamasV2::SpecSupport::PinnedCrystalSourceWorkspace.new
    begin
      pinned = pinned_workspace.load_profile.as(AdamasV2::PinnedCrystalSourceEnvironment)
      workspace.write("root.adm", "import \"./digits\"\n")
      workspace.write("digits.cr", "42\n")
      missing_adm = adamas_module_session(workspace, pinned: pinned).run(
        root_path: workspace.absolute("root.adm"), target: pinned.target
      )
      missing_adm.sources.unit_count.should eq(1)
      missing_adm.sources.local_requires.first.resolution.missing?.should be_true
      missing_adm.sources.pinned_requires.should be_empty

      workspace.write("root.adm", "import \"sync/mutex\"\n")
      external_import = adamas_module_session(workspace, pinned: pinned).run(
        root_path: workspace.absolute("root.adm"), target: pinned.target
      )
      external_import.sources.unit_count.should eq(1)
      external_import.sources.local_requires.first.resolution.unsupported_path?.should be_true
      external_import.sources.pinned_requires.should be_empty

      workspace.write("root.adm", "require \"./digits\"\n")
      ordinary_require = adamas_module_session(workspace).run(root_path: workspace.absolute("root.adm"))
      ordinary_require.sources.unit_count.should eq(1)
      ordinary_require.sources.local_requires.first.resolution.unsupported_path?.should be_true

      workspace.write("root.adm", "import \"../outside\"\n")
      workspace.write("../outside.adm", "42\n")
      outside_import = adamas_module_session(workspace).run(root_path: workspace.absolute("root.adm"))
      outside_import.sources.unit_count.should eq(1)
      outside_import.sources.local_requires.first.resolution.unsupported_path?.should be_true
    ensure
      workspace.remove
      pinned_workspace.remove
    end
  end
end
