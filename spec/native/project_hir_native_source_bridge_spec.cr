require "spec"
require "file_utils"
require "random/secure"
require "../../src/adamas_v2"
require "../../src/adamas_v2/native/project_hir_native_source_bridge"

private def project_hir_native_bridge_budget : AdamasV2::ProjectNominalIndexBudget
  AdamasV2::ProjectNominalIndexBudget.new(
    max_units: 2,
    max_nodes: 128_i64,
    max_require_edges: 2_i64,
    max_events: 256_i64,
    max_unit_depth: 2,
    max_ast_depth: 32,
    max_total_source_bytes: 4_096_i64
  )
end

private def project_hir_native_bridge_parsed(source : String = "1\n") : AdamasV2::ParsedSourceSnapshot
  unit = AdamasV2::SourceUnitKey.new(
    "project-hir-native-bridge-spec",
    "/project-hir-native-bridge/root.cr",
    "project-hir-native-bridge-root"
  )
  revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
  parsed_result = AdamasV2::Parser.new(revision).parse
  parsed_result.status.should eq(AdamasV2::ParseStatus::Complete)
  captured = AdamasV2::CapturedUnit.new(unit.uri, revision, 0_u64)
  closure_status = AdamasV2::SourceClosureStatus::CapturedForLocalProfile
  capture_status = AdamasV2::SourceCaptureStatus::Stable
  sources = AdamasV2::ProjectSourceSnapshot.new(
    unit,
    {unit => captured},
    [] of AdamasV2::LocalRequireEdge,
    closure_status,
    capture_status
  )
  readiness = AdamasV2::CompileReadiness::ReadyForSemanticPhase
  AdamasV2::ParsedSourceSnapshot.new(
    sources,
    {unit => parsed_result},
    [] of AdamasV2::CompileDiagnostic,
    readiness
  )
end

private def project_hir_native_bridge_origins(parsed : AdamasV2::ParsedSourceSnapshot) : AdamasV2::ProjectSourceOrigins
  sealed = AdamasV2::ProjectSourceOrigins.seal(parsed, project_hir_native_bridge_budget)
  sealed.should be_a(AdamasV2::ProjectSourceOriginsSealed)
  sealed.as(AdamasV2::ProjectSourceOriginsSealed).origins
end

private def project_hir_native_bridge_capture(
  origins : AdamasV2::ProjectSourceOrigins,
) : AdamasV2::ProjectHirNativeSourceBridge
  captured = AdamasV2::ProjectHirNativeSourceBridge.capture(origins, project_hir_native_bridge_budget)
  captured.should be_a(AdamasV2::ProjectHirNativeSourceBridge)
  captured.as(AdamasV2::ProjectHirNativeSourceBridge)
end

private class ProjectHirNativeBridgeProjectWorkspace
  getter root : String

  @owned : Bool
  @identity : File::Info?

  def initialize(@root_source : String, @child_source : String)
    @root = ""
    @owned = false
    @identity = nil
    8.times do
      candidate = File.join(Dir.tempdir, "adamas-v2-hir-native-bridge-#{Process.pid}-#{Random::Secure.rand(UInt64).to_s(16)}")
      begin
        Dir.mkdir(candidate, 0o700)
      rescue File::AlreadyExistsError
        next
      end
      @root = candidate
      @owned = true
      @identity = File.info(candidate, false)
      break
    end
    raise "could not reserve a private HIR bridge project workspace" unless @owned
    begin
      verify_identity!
      FileUtils.mkdir_p(File.join(@root, "lib"), 0o700)
      File.write(File.join(@root, "main.cr"), @root_source)
      File.write(File.join(@root, "lib/child.cr"), @child_source)
    rescue error : Exception
      remove
      raise error
    end
  end

  def absolute(path : String) : String
    File.expand_path(path, @root)
  end

  def remove : Nil
    return unless @owned
    current = File.info?(@root, false)
    return unless current && current.directory? && !current.symlink?
    return unless identity = @identity
    return unless identity.same_file?(current)
    FileUtils.rm_rf(@root)
    @owned = false
    @identity = nil
  end

  private def verify_identity! : Nil
    info = File.info(@root, false)
    raise "HIR bridge project workspace is not a real directory" unless info.directory? && !info.symlink?
    raise "HIR bridge project workspace is not mode 0700" unless info.permissions.value == 0o700
    raise "HIR bridge project workspace identity changed" unless identity = @identity
    raise "HIR bridge project workspace identity changed" unless identity.same_file?(info)
  end
end

private class ProjectHirNativeBridgeProjectParserPort < AdamasV2::SingleUnitParserPort
  def parse(revision : AdamasV2::SourceRevision, budget : AdamasV2::ParseBudget) : AdamasV2::ParseResult
    AdamasV2::Parser.new(revision, budget).parse
  end
end

private def project_hir_native_bridge_parse_project(
  workspace : ProjectHirNativeBridgeProjectWorkspace,
) : AdamasV2::ParsedSourceSnapshot
  provider = AdamasV2::FileSourceProvider.new(
    project_root: workspace.root,
    workspace_id: "project-hir-native-bridge-project-spec",
    resolution_root_id: "project-hir-native-bridge-project-root"
  )
  budget = AdamasV2::CompileSessionBudget.new(
    max_units: 2,
    max_require_edges: 1,
    max_dependency_depth: 1,
    max_file_bytes: 4_096_i64,
    max_aggregate_bytes: 8_192_i64,
    parse_budget: AdamasV2::ParseBudget.new
  )
  AdamasV2::CompileSession.new(
    source_provider: provider,
    unit_parser: ProjectHirNativeBridgeProjectParserPort.new,
    budget: budget
  ).run(root_path: workspace.absolute("main.cr"))
end

describe AdamasV2::ProjectHirNativeSourceBridge do
  it "round-trips nodes only through the retained exact source and HIR snapshots" do
    parsed = project_hir_native_bridge_parsed("def answer : Int32\n  1\nend\n")
    origins = project_hir_native_bridge_origins(parsed)
    bridge = project_hir_native_bridge_capture(origins)
    origin = origins.root_origin
    retained_hir = bridge.hir_snapshot
    retained_origins = bridge.source_origins

    retained_origins.same?(origins).should be_true
    retained_origins.parsed_snapshot.same?(parsed).should be_true

    native_ref = origin.ref(origin.tree.root)
    hir_handle = bridge.to_hir(native_ref)
    bridge.hir_snapshot.same?(retained_hir).should be_true
    hir_node = retained_hir.resolve(hir_handle)
    hir_node.ref.should eq(origin.tree.root)

    returned_ref = bridge.to_native(hir_handle)
    returned_ref.owner.same?(origins.owner).should be_true
    returned_ref.unit_key.should eq(origin.unit_key)
    returned_ref.source_revision.same?(origin.revision).should be_true
    returned_ref.arena_id.same?(origin.tree.arena_id).should be_true
    returned_ref.node_ref.should eq(origin.tree.root)

    # The first handle remains valid after both conversion directions. This
    # guards against silently recapturing or swapping the HIR snapshot later.
    retained_hir.resolve(hir_handle).ref.should eq(origin.tree.root)
    AdamasV2::ProjectDeclarationInventory.from_snapshot(retained_hir).should be_a(AdamasV2::ProjectDeclarationInventory)
    retained_hir.resolve(hir_handle).ref.should eq(origin.tree.root)
  end

  it "round-trips root and required-child declarations through one retained cross-unit inventory" do
    workspace = ProjectHirNativeBridgeProjectWorkspace.new(
      "require \"./lib/child\"\nclass BridgeRoot\nend\n",
      "class BridgeChild\nend\n"
    )
    begin
      parsed = project_hir_native_bridge_parse_project(workspace)
      parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      parsed.sources.units.size.should eq(2)
      parsed.sources.local_requires.size.should eq(1)

      origins = project_hir_native_bridge_origins(parsed)
      origins.origin_count.should eq(2)
      bridge = project_hir_native_bridge_capture(origins)
      retained_hir = bridge.hir_snapshot
      inventory = AdamasV2::ProjectDeclarationInventory.from_snapshot(retained_hir)
      events = inventory.events
      root_key = origins.root_unit_key
      child_origin = origins.origins.find { |origin| origin.unit_key != root_key }.not_nil!
      root_event = events.find { |event| event.source_ref.unit_key == root_key }.not_nil!
      child_event = events.find { |event| event.source_ref.unit_key == child_origin.unit_key }.not_nil!

      root_event.name.should eq("BridgeRoot")
      child_event.name.should eq("BridgeChild")
      root_event.syntax_kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
      child_event.syntax_kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
      bridge.source_origins.same?(origins).should be_true
      bridge.hir_snapshot.same?(retained_hir).should be_true

      {root_event, child_event}.each do |event|
        hir_node = retained_hir.resolve(event.declaration)
        native_ref = bridge.to_native(event.declaration)
        native_ref.unit_key.should eq(event.source_ref.unit_key)
        native_ref.owner.same?(origins.owner).should be_true
        bridge.to_hir(native_ref).source_ref.should eq(event.source_ref)
        retained_hir.resolve(bridge.to_hir(native_ref)).ref.should eq(hir_node.ref)
      end
    ensure
      workspace.remove
    end
  end

  it "rejects native refs from another seal and HIR handles from another capture over the same parse" do
    parsed = project_hir_native_bridge_parsed
    first_origins = project_hir_native_bridge_origins(parsed)
    second_origins = project_hir_native_bridge_origins(parsed)
    first_bridge = project_hir_native_bridge_capture(first_origins)
    second_bridge = project_hir_native_bridge_capture(second_origins)
    root_ref = first_origins.root_origin.ref(first_origins.root_origin.tree.root)
    foreign_native_ref = second_origins.root_origin.ref(second_origins.root_origin.tree.root)

    native_error = expect_raises(AdamasV2::ProjectSourceRefError) do
      first_bridge.to_hir(foreign_native_ref)
    end
    native_error.code.should eq(AdamasV2::ProjectSourceRefErrorCode::ForeignOwner)

    foreign_handle = second_bridge.to_hir(foreign_native_ref)
    expect_raises(ArgumentError) { first_bridge.to_native(foreign_handle) }

    # A valid local handle still round-trips after foreign attempts.
    first_bridge.to_native(first_bridge.to_hir(root_ref)).node_ref.should eq(root_ref.node_ref)
  end

  it "rejects stale native revisions before minting an HIR handle" do
    parsed = project_hir_native_bridge_parsed
    origins = project_hir_native_bridge_origins(parsed)
    bridge = project_hir_native_bridge_capture(origins)
    origin = origins.root_origin
    stale_revision = AdamasV2::SourceRevision.capture(origin.unit_key, origin.revision.bytes)
    stale_ref = AdamasV2::ProjectSourceRef.new(
      origins.owner,
      origin.unit_key,
      stale_revision,
      origin.tree.arena_id,
      origin.tree.root
    )

    error = expect_raises(AdamasV2::ProjectSourceRefError) { bridge.to_hir(stale_ref) }
    error.code.should eq(AdamasV2::ProjectSourceRefErrorCode::RevisionMismatch)
  end
end
