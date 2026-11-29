require "spec"
require "../support/pinned_crystal_source_workspace"
require "../support/native_instance_bridge"

private def source_profile_session(
  project : String,
  opt_in : Bool,
  parser : AdamasV2::SingleUnitParserPort = AdamasV2::FrontendSingleUnitParserPort.new,
  pinned : AdamasV2::PinnedCrystalSourceEnvironment? = nil,
) : AdamasV2::CompileSession
  AdamasV2::CompileSession.new(
    source_provider: AdamasV2::FileSourceProvider.new(
      project_root: project, workspace_id: "source-profile-spec", resolution_root_id: "project"
    ),
    unit_parser: parser,
    budget: AdamasV2::CompileSessionBudget.new(
      max_units: 8, max_require_edges: 16, max_dependency_depth: 4,
      max_file_bytes: 65_536_i64, max_aggregate_bytes: 65_536_i64,
      parse_budget: AdamasV2::ParseBudget.new,
    ),
    pinned_configuration: pinned,
    experimental_adamas: opt_in,
  )
end

private def source_profile_seal(snapshot : AdamasV2::ParsedSourceSnapshot) : AdamasV2::ProjectSourceOriginsSealResult
  AdamasV2::ProjectSourceOrigins.seal(snapshot, AdamasV2::ProjectNominalIndexBudget.new(
    max_units: 8, max_nodes: 512_i64, max_require_edges: 16_i64, max_events: 64_i64,
    max_unit_depth: 4, max_ast_depth: 64, max_total_source_bytes: 65_536_i64,
  ))
end

private class CrystalOnlySourceProfileParser < AdamasV2::SingleUnitParserPort
  def parse(revision : AdamasV2::SourceRevision, budget : AdamasV2::ParseBudget) : AdamasV2::ParseResult
    AdamasV2::Parser.new(revision, budget).parse
  end
end

describe AdamasV2::SourceLanguageProfile do
  it "requires opt-in for an isolated .adm root and keeps same-basename .cr source in Crystal" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-source-profile") do |project|
      adamas = File.join(project, "main.adm")
      crystal = File.join(project, "main.cr")
      File.write(adamas, "40 + 2\n")
      File.write(crystal, File.read(adamas))

      disabled = source_profile_session(project, false)
      refused = disabled.run(root_path: adamas)
      refused.readiness.not_ready?.should be_true
      refused.sources.units.should be_empty
      refused.parses.should be_empty
      refused.diagnostics.first.code.unsupported_require?.should be_true

      enabled = source_profile_session(project, true)
      adamas_snapshot = enabled.run(root_path: adamas)
      adamas_snapshot.readiness.ready_for_semantic_phase?.should be_true
      origins = source_profile_seal(adamas_snapshot).as(AdamasV2::ProjectSourceOriginsSealed).origins
      adamas_origin = origins.root_origin
      adamas_origin.captured.language_profile.experimental_adamas?.should be_true
      adamas_origin.parsed.language_profile.experimental_adamas?.should be_true
      adamas_origin.tree.language_profile.experimental_adamas?.should be_true
      adamas_origin.tree.revision.same?(adamas_origin.captured.revision).should be_true
      inventory = AdamasV2::ProjectFunctionInventory.build(origins)
      lowered = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, adamas_origin).lower
      plan = AdamasV2::ProjectScalarEmissionPlan.build(lowered.program.not_nil!)
      main = plan.program.main
      main.revision.same?(adamas_origin.revision).should be_true
      sum = main.nodes.find(&.kind.add_checked?).not_nil!
      sum.children.map { |ref| main.resolve(ref).value }.should eq([40, 2])

      [disabled, enabled].each do |session|
        crystal_snapshot = session.run(root_path: crystal)
        crystal_snapshot.readiness.ready_for_semantic_phase?.should be_true
        crystal_origin = source_profile_seal(crystal_snapshot).as(AdamasV2::ProjectSourceOriginsSealed).origins.root_origin
        crystal_origin.captured.language_profile.crystal?.should be_true
        crystal_origin.tree.language_profile.crystal?.should be_true
        crystal_origin.captured.content_sha256.should eq(adamas_origin.captured.content_sha256)
        crystal_origin.tree.revision.id.should_not eq(adamas_origin.tree.revision.id)
        expect_raises(AdamasV2::NodeRef::OwnerMismatchError) do
          crystal_origin.tree.resolve(adamas_origin.tree.root)
        end
      end

      crystal_parse = CrystalOnlySourceProfileParser.new.parse(adamas_origin.revision, AdamasV2::ParseBudget.new)
      expect_raises(ArgumentError, "parse result and syntax tree language profiles must match") do
        AdamasV2::ParseResult.new(
          adamas_origin.revision, crystal_parse.status, nil, crystal_parse.tree,
          language_profile: AdamasV2::SourceLanguageProfile::ExperimentalAdamas,
        )
      end
      forged = AdamasV2::ParsedSourceSnapshot.new(
        adamas_snapshot.sources, {adamas_origin.unit_key => crystal_parse},
        adamas_snapshot.diagnostics, adamas_snapshot.readiness,
      )
      source_profile_seal(forged).as(AdamasV2::ProjectSourceOriginsRejected).diagnostic.code.should eq("ParseProfileMismatch")
    end
  end

  it "rejects a parser port that returns the exact captured revision under the wrong profile" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-source-profile-port") do |project|
      root = File.join(project, "main.adm")
      File.write(root, "42\n")
      result = source_profile_session(project, true, CrystalOnlySourceProfileParser.new).run(root_path: root)

      result.sources.units[result.sources.root].language_profile.experimental_adamas?.should be_true
      result.parses.should be_empty
      result.readiness.not_ready?.should be_true
      result.diagnostics.first.code.parser_ownership_mismatch?.should be_true
    end
  end

  it "keeps local require selection on .cr and guards mixed local imports" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-source-profile-require") do |project|
      crystal = File.join(project, "main.cr")
      adamas = File.join(project, "main.adm")
      File.write(File.join(project, "helper.cr"), "42\n")
      File.write(File.join(project, "helper.adm"), "43\n")
      File.write(crystal, "require \"./helper\"\n")
      File.write(adamas, File.read(crystal))
      session = source_profile_session(project, true)

      base = session.run(root_path: crystal)
      base.readiness.ready_for_semantic_phase?.should be_true
      target = base.sources.local_requires.first.target.not_nil!
      target.uri.should eq(File.join(project, "helper.cr"))
      base.parses[target].language_profile.crystal?.should be_true

      File.write(crystal, "require \"./helper.adm\"\n")
      explicit = session.run(root_path: crystal)
      mixed = session.run(root_path: adamas)
      [explicit, mixed].each do |snapshot|
        snapshot.sources.unit_count.should eq(1)
        snapshot.sources.local_requires.first.resolution.unsupported_path?.should be_true
        snapshot.readiness.not_ready?.should be_true
      end
    end
  end

  it "keeps an authenticated pinned dependency in Crystal when the root opts in" do
    workspace = AdamasV2::SpecSupport::PinnedCrystalSourceWorkspace.new
    begin
      environment = workspace.load_profile.as(AdamasV2::PinnedCrystalSourceEnvironment)
      project = File.join(workspace.root, "project")
      Dir.mkdir(project)
      root = File.join(project, "main.adm")
      File.write(root, "require \"sync/mutex\"\n")

      result = source_profile_session(project, true, pinned: environment).run(root_path: root, target: environment.target)
      result.parses[result.sources.root].language_profile.experimental_adamas?.should be_true
      edge = result.sources.pinned_requires.first
      edge.origin_root_id.should eq("pin-src")
      edge.resolution.resolved?.should be_true
      captured = result.sources.units[edge.target.not_nil!]
      captured.content_sha256.should eq(AdamasV2::SpecSupport::PINNED_CRYSTAL_MUTEX_SHA256)
      captured.language_profile.crystal?.should be_true
      parsed = result.parses[captured.key]
      parsed.language_profile.crystal?.should be_true
      parsed.revision.same?(captured.revision).should be_true
      result.readiness.not_ready?.should be_true
    ensure
      workspace.remove
    end
  end
end
