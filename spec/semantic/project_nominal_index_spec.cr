# Project-scoped nominal inventory behavior and adversarial input validation.
# These cases use admitted CompileSession snapshots or supported public snapshot
# constructors; they never synthesize a combined syntax tree.
require "spec"
require "file_utils"
require "digest/sha256"
require "../../src/adamas_v2"

private class ProjectNominalSpecWorkspace
  @@next_id = 0

  getter root : String
  @base : String

  def initialize
    @@next_id += 1
    runtime_root = ENV["TMPDIR"]? || File.join(
      Dir.current,
      ".cache/oracle/verification/project-nominal/preparation/runtime"
    )
    @base = File.join(runtime_root, "project-nominal-#{Process.pid}-#{@@next_id}")
    FileUtils.mkdir_p(@base)
    @base = File.realpath(@base)
    @root = File.join(@base, "project")
    FileUtils.mkdir_p(@root)
  end

  def write(path : String, source : String) : Nil
    absolute = File.join(@root, path)
    FileUtils.mkdir_p(File.dirname(absolute))
    File.write(absolute, source)
  end

  def absolute(path : String) : String
    File.expand_path(path, @root)
  end

  def remove : Nil
    FileUtils.rm_rf(@base)
  end
end

private class ProjectNominalSpecParser < AdamasV2::SingleUnitParserPort
  def parse(revision : AdamasV2::SourceRevision, budget : AdamasV2::ParseBudget) : AdamasV2::ParseResult
    AdamasV2::Parser.new(revision, budget).parse
  end
end

private def project_nominal_manual_unit(
  path : String,
  source : String,
  workspace_id : String,
  resolution_root_id : String,
) : NamedTuple(
  key: AdamasV2::SourceUnitKey,
  revision: AdamasV2::SourceRevision,
  parsed: AdamasV2::ParseResult,
  captured: AdamasV2::CapturedUnit,
)
  key = AdamasV2::SourceUnitKey.new(workspace_id, path, resolution_root_id)
  revision = AdamasV2::SourceRevision.capture(key, source.to_slice)
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete)
  captured = AdamasV2::CapturedUnit.new(path, revision, 0_u64)
  {key: key, revision: revision, parsed: parsed, captured: captured}
end

private def project_nominal_resolved_edge(
  parsed : AdamasV2::ParseResult,
  target : AdamasV2::SourceUnitKey,
  ordinal : UInt64,
) : AdamasV2::LocalRequireEdge
  discovered = AdamasV2::LocalRequireDiscovery.discover(parsed)
  discovered.size.should eq(1)
  edge = discovered.first
  AdamasV2::LocalRequireEdge.new(
    parsed.revision.unit,
    parsed.revision,
    edge.literal,
    edge.source_range,
    ordinal,
    target,
    AdamasV2::LocalRequireResolution::Resolved
  )
end

private class ProjectNominalLegacySyntaxTreeSubclass < AdamasV2::SyntaxTree
end

private class ProjectNominalCapturedUnitSubclass < AdamasV2::CapturedUnit
end

private def project_nominal_session(workspace : ProjectNominalSpecWorkspace)
  provider = AdamasV2::FileSourceProvider.new(
    project_root: workspace.root,
    workspace_id: "project-nominal-spec",
    resolution_root_id: "project-nominal-spec-root"
  )
  budget = AdamasV2::CompileSessionBudget.new(
    max_units: 8,
    max_require_edges: 16,
    max_dependency_depth: 4,
    max_file_bytes: 16_384_i64,
    max_aggregate_bytes: 65_536_i64,
    parse_budget: AdamasV2::ParseBudget.new
  )
  AdamasV2::CompileSession.new(
    source_provider: provider,
    unit_parser: ProjectNominalSpecParser.new,
    budget: budget
  ).run(root_path: workspace.absolute("root.cr"))
end

private def project_nominal_require_once_fixture(workspace : ProjectNominalSpecWorkspace) : Hash(String, String)
  source_bytes = {
    "root.cr" => "require \"./a\"\nrequire \"./a\"\nrequire \"./b\"\n\"ROOT\"\n",
    "a.cr"    => "\"A\"\nrequire \"./c\"\n",
    "c.cr"    => "\"C\"\nrequire \"./a\"\n",
    "b.cr"    => "\"B\"\nrequire \"./c\"\n",
  }
  source_bytes.each { |path, source| workspace.write(path, source) }
  source_bytes
end

private def project_nominal_budget(
  max_units : Int32 = 8,
  max_nodes : Int64 = 20_000_i64,
  max_require_edges : Int64 = 16_i64,
  max_events : Int64 = 20_000_i64,
  max_unit_depth : Int32 = 4,
  max_ast_depth : Int32 = 256,
  max_total_source_bytes : Int64 = 65_536_i64,
) : AdamasV2::ProjectNominalIndexBudget
  AdamasV2::ProjectNominalIndexBudget.new(
    max_units: max_units,
    max_nodes: max_nodes,
    max_require_edges: max_require_edges,
    max_events: max_events,
    max_unit_depth: max_unit_depth,
    max_ast_depth: max_ast_depth,
    max_total_source_bytes: max_total_source_bytes
  )
end

private def project_nominal_index(
  parsed : AdamasV2::ParsedSourceSnapshot,
  budget : AdamasV2::ProjectNominalIndexBudget = project_nominal_budget,
)
  built = AdamasV2::ProjectNominalIndexBuilder.build(parsed, budget)
  built.should be_a(AdamasV2::ProjectNominalIndexed)
  built.as(AdamasV2::ProjectNominalIndexed).snapshot
end

private def project_nominal_input_code(result : AdamasV2::ProjectNominalIndexBuildResult) : String
  result.should be_a(AdamasV2::ProjectNominalRejected)
  result.as(AdamasV2::ProjectNominalRejected).diagnostics.first.as(
    AdamasV2::ProjectNominalInputDiagnostic
  ).code
end

private def project_nominal_parsed_snapshot(
  sources : AdamasV2::ProjectSourceSnapshot,
  parses : Hash(AdamasV2::SourceUnitKey, AdamasV2::ParseResult),
  readiness : AdamasV2::CompileReadiness = AdamasV2::CompileReadiness::ReadyForSemanticPhase,
) : AdamasV2::ParsedSourceSnapshot
  AdamasV2::ParsedSourceSnapshot.new(
    sources,
    parses,
    ([] of AdamasV2::CompileDiagnostic),
    readiness
  )
end

private def project_nominal_rebuild_sources(
  parsed : AdamasV2::ParsedSourceSnapshot,
  units : Hash(AdamasV2::SourceUnitKey, AdamasV2::CapturedUnit),
  edges : Array(AdamasV2::LocalRequireEdge),
) : AdamasV2::ParsedSourceSnapshot
  sources = AdamasV2::ProjectSourceSnapshot.new(
    parsed.sources.root,
    units,
    edges,
    AdamasV2::SourceClosureStatus::CapturedForLocalProfile,
    AdamasV2::SourceCaptureStatus::Stable
  )
  project_nominal_parsed_snapshot(sources, parsed.parses)
end

private def project_nominal_tree_height(tree : AdamasV2::SyntaxTree, ref : AdamasV2::NodeRef = tree.root) : Int32
  node = tree.resolve(ref)
  return 1 if node.children.empty?
  1 + node.children.max_of { |child| project_nominal_tree_height(tree, child) }
end

private def project_nominal_unit_event_count(parsed : AdamasV2::ParsedSourceSnapshot) : Int64
  parsed.parses.values.sum(0_i64) do |result|
    result.tree.not_nil!.nodes.count do |node|
      node.kind.require? || node.kind.module_def? || node.kind.class_def? || node.kind.enum_def?
    end.to_i64
  end
end

private def project_nominal_unit(parsed : AdamasV2::ParsedSourceSnapshot, path : String) : AdamasV2::CapturedUnit
  parsed.sources.units.values.find { |unit| unit.canonical_absolute_path == path }.not_nil!
end

private def project_nominal_declarations(
  tree : AdamasV2::SyntaxTree,
  kind : AdamasV2::SyntaxNodeKind,
  segments : Array(String),
) : Array(NamedTuple(declaration_ref: AdamasV2::NodeRef, path_ref: AdamasV2::NodeRef))
  tree.nodes.compact_map do |node|
    next unless node.kind == kind
    next if node.children.empty?

    path = tree.resolve(node.children.first)
    next unless path.kind.path?
    next unless path.children.map { |ref| tree.resolve(ref).name.not_nil! } == segments

    {declaration_ref: node.ref, path_ref: path.ref}
  end
end

private def project_nominal_ref(
  unit : AdamasV2::CapturedUnit,
  tree : AdamasV2::SyntaxTree,
  node_ref : AdamasV2::NodeRef,
) : AdamasV2::ProjectNominalNodeRef
  AdamasV2::ProjectNominalNodeRef.new(unit.key, unit.revision, tree.arena_id, node_ref)
end

private def project_nominal_found_slot(
  snapshot : AdamasV2::ProjectNominalIndexSnapshot,
  qualified_path : AdamasV2::ProjectNominalNodeRef,
  namespace : AdamasV2::ProjectNominalNamespaceRef,
)
  result = snapshot.query_nominal_path(
    qualified_path,
    namespace,
    AdamasV2::ProjectNominalLookupMode::NominalPath
  )
  result.should be_a(AdamasV2::ProjectNominalPathFound)
  result.as(AdamasV2::ProjectNominalPathFound).slot
end

private def project_nominal_contribution(slot, declaration_ref : AdamasV2::ProjectNominalNodeRef)
  slot.contributions.find { |contribution| contribution.declaration_ref == declaration_ref }.not_nil!
end

private def project_nominal_index_event(
  snapshot : AdamasV2::ProjectNominalIndexSnapshot,
  source_ref : AdamasV2::ProjectNominalNodeRef,
) : AdamasV2::ProjectNominalIndexEvent
  snapshot.events.find { |event| event.source_ref == source_ref }.not_nil!
end

private def project_nominal_first_project_event(slot) : Int64
  slot.contributions.min_of(&.project_event_ordinal)
end

private def project_nominal_legacy_event_ordinal(
  parsed : AdamasV2::ParsedSourceSnapshot,
  unit : AdamasV2::CapturedUnit,
  declaration_ref : AdamasV2::NodeRef,
) : Int32
  legacy = AdamasV2::NominalIndexBuilder.build(parsed.parses[unit.key])
  legacy.should be_a(AdamasV2::NominalIndexIndexed)
  legacy_slot = legacy.as(AdamasV2::NominalIndexIndexed).index.slot_for_declaration(declaration_ref).not_nil!
  legacy_slot.contributions.find { |contribution| contribution.node_ref == declaration_ref }.not_nil!.event_ordinal
end

describe "ProjectNominalIndexBuilder source-ordered replay" do
  it "registers a required child inline once and queries its merged Root::Child slot" do
    workspace = ProjectNominalSpecWorkspace.new
    begin
      workspace.write(
        "root.cr",
        "module Root\n  class Before\n  end\nend\n" \
        "require \"./child\"\n" \
        "module Root\n  class After\n  end\nend\n" \
        "require \"./child\"\n" \
        "module Root::Child\n  class Leaf\n  end\nend\n"
      )
      workspace.write("child.cr", "module Root\n  module Child\n  end\nend\n")

      parsed = project_nominal_session(workspace)
      parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      parsed.sources.closure_status.should eq(AdamasV2::SourceClosureStatus::CapturedForLocalProfile)
      parsed.sources.capture_status.should eq(AdamasV2::SourceCaptureStatus::Stable)
      parsed.parses.values.each { |result| result.status.should eq(AdamasV2::ParseStatus::Complete) }

      root_unit = project_nominal_unit(parsed, workspace.absolute("root.cr"))
      child_unit = project_nominal_unit(parsed, workspace.absolute("child.cr"))
      parsed.sources.local_requires.size.should eq(2)
      parsed.sources.local_requires.map(&.target).should eq([child_unit.key, child_unit.key])
      parsed.sources.local_requires.all? { |edge| edge.resolution.resolved? }.should be_true

      snapshot = project_nominal_index(parsed)
      root_parse = parsed.parses[root_unit.key]
      root_tree = root_parse.tree.not_nil!
      child_parse = parsed.parses[child_unit.key]
      child_tree = child_parse.tree.not_nil!
      root_namespace = snapshot.root_namespace_ref

      root_declaration = project_nominal_declarations(
        root_tree,
        AdamasV2::SyntaxNodeKind::ModuleDef,
        ["Root", "Child"]
      ).first
      root_query_ref = project_nominal_ref(root_unit, root_tree, root_declaration[:path_ref])
      child_slot = project_nominal_found_slot(snapshot, root_query_ref, root_namespace)
      child_slot.name.should eq("Child")

      root_module = project_nominal_declarations(
        root_tree,
        AdamasV2::SyntaxNodeKind::ModuleDef,
        ["Root"]
      ).first
      root_module_ref = project_nominal_ref(root_unit, root_tree, root_module[:path_ref])
      root_slot = project_nominal_found_slot(snapshot, root_module_ref, root_namespace)

      before_path = project_nominal_declarations(
        root_tree,
        AdamasV2::SyntaxNodeKind::ClassDef,
        ["Before"]
      ).first
      before_slot = project_nominal_found_slot(
        snapshot,
        project_nominal_ref(root_unit, root_tree, before_path[:path_ref]),
        root_slot.namespace_ref
      )
      after_path = project_nominal_declarations(
        root_tree,
        AdamasV2::SyntaxNodeKind::ClassDef,
        ["After"]
      ).first
      after_slot = project_nominal_found_slot(
        snapshot,
        project_nominal_ref(root_unit, root_tree, after_path[:path_ref]),
        root_slot.namespace_ref
      )
      leaf_path = project_nominal_declarations(
        root_tree,
        AdamasV2::SyntaxNodeKind::ClassDef,
        ["Leaf"]
      ).first
      leaf_slot = project_nominal_found_slot(
        snapshot,
        project_nominal_ref(root_unit, root_tree, leaf_path[:path_ref]),
        child_slot.namespace_ref
      )

      child_declaration = project_nominal_declarations(
        child_tree,
        AdamasV2::SyntaxNodeKind::ModuleDef,
        ["Child"]
      ).first
      event_slots = [
        {name: "Before", slot: before_slot, unit: root_unit, node_ref: before_path[:declaration_ref], tree: root_tree, project_ordinal: 1_i64, source_ordinal: 1},
        {name: "Child", slot: child_slot, unit: child_unit, node_ref: child_declaration[:declaration_ref], tree: child_tree, project_ordinal: 4_i64, source_ordinal: 1},
        {name: "After", slot: after_slot, unit: root_unit, node_ref: after_path[:declaration_ref], tree: root_tree, project_ordinal: 6_i64, source_ordinal: 4},
        {name: "Leaf", slot: leaf_slot, unit: root_unit, node_ref: leaf_path[:declaration_ref], tree: root_tree, project_ordinal: 9_i64, source_ordinal: 7},
      ]
      event_slots.sort_by do |row|
        project_nominal_first_project_event(row[:slot])
      end.map(&.[:name]).should eq(["Before", "Child", "After", "Leaf"])

      event_slots.each do |row|
        local_ref = row[:node_ref]
        authored_ref = project_nominal_ref(row[:unit], row[:tree], local_ref)
        contribution = project_nominal_contribution(row[:slot], authored_ref)
        contribution.node_ref.should eq(local_ref)
        contribution.event_ordinal.should eq(
          project_nominal_legacy_event_ordinal(parsed, row[:unit], local_ref)
        )
        qualified_ref = project_nominal_ref(row[:unit], row[:tree], local_ref)
        event = project_nominal_index_event(snapshot, qualified_ref)
        event.project_event_ordinal.should eq(row[:project_ordinal])
        event.source_event_ordinal.should eq(row[:source_ordinal])
      end

      child_authored_ref = project_nominal_ref(child_unit, child_tree, child_declaration[:declaration_ref])
      root_authored_ref = project_nominal_ref(root_unit, root_tree, root_declaration[:declaration_ref])
      child_contributions = child_slot.contributions.select do |contribution|
        contribution.declaration_ref.unit_key == child_unit.key
      end
      root_contributions = child_slot.contributions.select do |contribution|
        contribution.declaration_ref.unit_key == root_unit.key
      end
      child_contributions.map(&.declaration_ref).should eq([child_authored_ref])
      root_contributions.map(&.declaration_ref).should eq([root_authored_ref])
      child_contributions.first.event_ordinal.should eq(
        project_nominal_legacy_event_ordinal(parsed, child_unit, child_declaration[:declaration_ref])
      )
      root_contributions.first.event_ordinal.should eq(
        project_nominal_legacy_event_ordinal(parsed, root_unit, root_declaration[:declaration_ref])
      )
      child_contributions.first.project_event_ordinal.should eq(4_i64)
      root_contributions.first.project_event_ordinal.should eq(8_i64)
    ensure
      workspace.remove
    end
  end

  it "replays a three-unit require graph depth-first between consumer declarations" do
    workspace = ProjectNominalSpecWorkspace.new
    begin
      workspace.write("root.cr", "class Before\nend\nrequire \"./child\"\nclass After\nend\n")
      workspace.write(
        "child.cr",
        "class ChildBefore\nend\nrequire \"./grandchild\"\nclass ChildAfter\nend\n"
      )
      workspace.write("grandchild.cr", "class Grandchild\nend\n")

      parsed = project_nominal_session(workspace)
      parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      parsed.sources.closure_status.should eq(AdamasV2::SourceClosureStatus::CapturedForLocalProfile)
      parsed.sources.local_requires.size.should eq(2)
      parsed.sources.local_requires.all? { |edge| edge.resolution.resolved? }.should be_true

      snapshot = project_nominal_index(parsed)
      namespace = snapshot.root_namespace_ref
      declaration_owner = {
        "Before"      => workspace.absolute("root.cr"),
        "ChildBefore" => workspace.absolute("child.cr"),
        "Grandchild"  => workspace.absolute("grandchild.cr"),
        "ChildAfter"  => workspace.absolute("child.cr"),
        "After"       => workspace.absolute("root.cr"),
      }
      expected_names = ["Before", "ChildBefore", "Grandchild", "ChildAfter", "After"]
      expected_project_ordinals = [0_i64, 2_i64, 4_i64, 5_i64, 6_i64]
      expected_source_ordinals = [0, 0, 0, 2, 2]
      ordered_events = expected_names.map do |name|
        unit = project_nominal_unit(parsed, declaration_owner[name])
        tree = parsed.parses[unit.key].tree.not_nil!
        declaration = project_nominal_declarations(
          tree,
          AdamasV2::SyntaxNodeKind::ClassDef,
          [name]
        ).first
        slot = project_nominal_found_slot(
          snapshot,
          project_nominal_ref(unit, tree, declaration[:path_ref]),
          namespace
        )
        {
          name:          name,
          slot:          slot,
          unit:          unit,
          tree:          tree,
          node_ref:      declaration[:declaration_ref],
          qualified_ref: project_nominal_ref(unit, tree, declaration[:declaration_ref]),
        }
      end
      ordered_events.sort_by do |row|
        project_nominal_contribution(row[:slot], row[:qualified_ref]).project_event_ordinal
      end.map(&.[:name]).should eq(expected_names)
      ordered_events.each do |row|
        contribution = project_nominal_contribution(row[:slot], row[:qualified_ref])
        contribution.node_ref.should eq(row[:node_ref])
        contribution.event_ordinal.should eq(
          project_nominal_legacy_event_ordinal(parsed, row[:unit], row[:node_ref])
        )
        event = project_nominal_index_event(snapshot, row[:qualified_ref])
        expected_index = expected_names.index(row[:name]).not_nil!
        event.project_event_ordinal.should eq(expected_project_ordinals[expected_index])
        event.source_event_ordinal.should eq(expected_source_ordinals[expected_index])
      end
    ensure
      workspace.remove
    end
  end
end

describe "ProjectNominalIndexSnapshot ownership and query immutability" do
  it "attributes a retained reopened generic header to the unit that authored it" do
    workspace = ProjectNominalSpecWorkspace.new
    begin
      workspace.write("root.cr", "module Box\nend\nrequire \"./child\"\n")
      workspace.write("child.cr", "module Box(T)\nend\n")

      parsed = project_nominal_session(workspace)
      parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      snapshot = project_nominal_index(parsed)
      root_unit = project_nominal_unit(parsed, workspace.absolute("root.cr"))
      child_unit = project_nominal_unit(parsed, workspace.absolute("child.cr"))
      root_tree = parsed.parses[root_unit.key].tree.not_nil!
      child_tree = parsed.parses[child_unit.key].tree.not_nil!
      root_box = project_nominal_declarations(root_tree, AdamasV2::SyntaxNodeKind::ModuleDef, ["Box"]).first
      root_box_ref = project_nominal_ref(root_unit, root_tree, root_box[:declaration_ref])
      slot = snapshot.slot_for_declaration(root_box_ref).not_nil!
      query = snapshot.query_nominal_path(
        project_nominal_ref(root_unit, root_tree, root_box[:path_ref]),
        snapshot.root_namespace_ref,
        AdamasV2::ProjectNominalLookupMode::NominalPath
      )
      query.should be_a(AdamasV2::ProjectNominalPathUnknown)
      unknown = query.as(AdamasV2::ProjectNominalPathUnknown)
      unknown.reasons.should contain(
        AdamasV2::NominalUnknownReason::GenericHeaderCompatibilityNotClosed
      )
      child_box = project_nominal_declarations(child_tree, AdamasV2::SyntaxNodeKind::ModuleDef, ["Box"]).first
      unknown.source_refs.should contain(
        project_nominal_ref(child_unit, child_tree, child_box[:declaration_ref])
      )

      header = slot.generic_header.not_nil!
      header.type_parameter_names.should eq(["T"])
      type_parameters = child_tree.nodes.find(&.kind.type_parameter_list?).not_nil!
      header.source_ref.should eq(project_nominal_ref(child_unit, child_tree, type_parameters.ref))
      header.type_parameter_names.clear
      slot.generic_header.not_nil!.type_parameter_names.should eq(["T"])

      child_header = slot.contributions.find { |contribution| contribution.declaration_ref.unit_key == child_unit.key }.not_nil!
      child_header.declaration_ref.source_revision.unit.should eq(child_unit.key)
    ensure
      workspace.remove
    end
  end

  it "qualifies both original owners in a cross-unit generic-header conflict" do
    workspace = ProjectNominalSpecWorkspace.new
    begin
      workspace.write(
        "root.cr",
        "module Box\nend\nrequire \"./child\"\nmodule Box(U)\nend\n"
      )
      workspace.write("child.cr", "module Box(T)\nend\n")

      parsed = project_nominal_session(workspace)
      parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      root_unit = project_nominal_unit(parsed, workspace.absolute("root.cr"))
      child_unit = project_nominal_unit(parsed, workspace.absolute("child.cr"))
      root_tree = parsed.parses[root_unit.key].tree.not_nil!
      child_tree = parsed.parses[child_unit.key].tree.not_nil!
      root_boxes = project_nominal_declarations(root_tree, AdamasV2::SyntaxNodeKind::ModuleDef, ["Box"])
      child_box = project_nominal_declarations(child_tree, AdamasV2::SyntaxNodeKind::ModuleDef, ["Box"]).first

      result = AdamasV2::ProjectNominalIndexBuilder.build(
        parsed,
        AdamasV2::ProjectNominalIndexBudget.new(
          max_units: 8,
          max_nodes: 20_000_i64,
          max_require_edges: 16_i64,
          max_events: 20_000_i64,
          max_unit_depth: 4,
          max_ast_depth: 256,
          max_total_source_bytes: 65_536_i64
        )
      )
      result.should be_a(AdamasV2::ProjectNominalRejected)
      diagnostic = result.as(AdamasV2::ProjectNominalRejected).diagnostics.first
      diagnostic.should be_a(AdamasV2::ProjectNominalRegistrationDiagnostic)
      conflict = diagnostic.as(AdamasV2::ProjectNominalRegistrationDiagnostic)
      conflict.code.should eq(AdamasV2::NominalRegistrationError::GenericHeaderConflict)
      conflict.first_source_ref.unit_key.should eq(child_unit.key)
      conflict.rejected_source_ref.unit_key.should eq(root_unit.key)
      conflict.first_span.should eq(child_tree.resolve(child_box[:declaration_ref]).span)
      conflict.rejected_span.should eq(root_tree.resolve(root_boxes.last[:declaration_ref]).span)
    ensure
      workspace.remove
    end
  end

  it "qualifies both original owners in a cross-unit kind conflict" do
    workspace = ProjectNominalSpecWorkspace.new
    begin
      workspace.write("root.cr", "class SharedKind\nend\nrequire \"./child\"\n")
      workspace.write("child.cr", "struct SharedKind\nend\n")

      parsed = project_nominal_session(workspace)
      parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      root_unit = project_nominal_unit(parsed, workspace.absolute("root.cr"))
      child_unit = project_nominal_unit(parsed, workspace.absolute("child.cr"))
      root_tree = parsed.parses[root_unit.key].tree.not_nil!
      child_tree = parsed.parses[child_unit.key].tree.not_nil!
      root_decl = project_nominal_declarations(
        root_tree,
        AdamasV2::SyntaxNodeKind::ClassDef,
        ["SharedKind"]
      ).first
      child_decl = project_nominal_declarations(
        child_tree,
        AdamasV2::SyntaxNodeKind::ClassDef,
        ["SharedKind"]
      ).first
      root_tree.resolve(root_decl[:declaration_ref]).is_struct.should be_false
      child_tree.resolve(child_decl[:declaration_ref]).is_struct.should be_true

      result = AdamasV2::ProjectNominalIndexBuilder.build(parsed, project_nominal_budget)
      result.should be_a(AdamasV2::ProjectNominalRejected)
      diagnostic = result.as(AdamasV2::ProjectNominalRejected).diagnostics.first
      diagnostic.should be_a(AdamasV2::ProjectNominalRegistrationDiagnostic)
      conflict = diagnostic.as(AdamasV2::ProjectNominalRegistrationDiagnostic)
      conflict.code.should eq(AdamasV2::NominalRegistrationError::KindConflict)
      conflict.first_source_ref.should eq(project_nominal_ref(root_unit, root_tree, root_decl[:declaration_ref]))
      conflict.rejected_source_ref.should eq(project_nominal_ref(child_unit, child_tree, child_decl[:declaration_ref]))
      conflict.first_span.should eq(root_tree.resolve(root_decl[:declaration_ref]).span)
      conflict.rejected_span.should eq(child_tree.resolve(child_decl[:declaration_ref]).span)
    ensure
      workspace.remove
    end
  end

  it "preserves legacy generic-conflict anchoring for headerless then two generic reopenings" do
    workspace = ProjectNominalSpecWorkspace.new
    begin
      workspace.write(
        "root.cr",
        "module Box\nend\nmodule Box(T)\nend\nmodule Box(U)\nend\n"
      )
      parsed = project_nominal_session(workspace)
      parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      unit = project_nominal_unit(parsed, workspace.absolute("root.cr"))
      tree = parsed.parses[unit.key].tree.not_nil!
      boxes = project_nominal_declarations(tree, AdamasV2::SyntaxNodeKind::ModuleDef, ["Box"])

      legacy = AdamasV2::NominalIndexBuilder.build(parsed.parses[unit.key])
      legacy.should be_a(AdamasV2::NominalIndexRejected)
      diagnostic = legacy.as(AdamasV2::NominalIndexRejected).diagnostics.first
      diagnostic.code.should eq(AdamasV2::NominalRegistrationError::GenericHeaderConflict)
      diagnostic.first_source_ref.should eq(boxes.first[:declaration_ref])
      diagnostic.rejected_source_ref.should eq(boxes.last[:declaration_ref])
    ensure
      workspace.remove
    end
  end

  it "preserves namespace uncertainty and defensive query results for TypeContext" do
    workspace = ProjectNominalSpecWorkspace.new
    begin
      workspace.write(
        "root.cr",
        "class ContextBox < Base\n  class Inner\n  end\nend\n"
      )

      parsed = project_nominal_session(workspace)
      parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      snapshot = project_nominal_index(parsed)
      root_unit = project_nominal_unit(parsed, workspace.absolute("root.cr"))
      tree = parsed.parses[root_unit.key].tree.not_nil!
      box = project_nominal_declarations(tree, AdamasV2::SyntaxNodeKind::ClassDef, ["ContextBox"]).first
      inner = project_nominal_declarations(tree, AdamasV2::SyntaxNodeKind::ClassDef, ["Inner"]).first
      box_slot = snapshot.slot_for_declaration(project_nominal_ref(root_unit, tree, box[:declaration_ref])).not_nil!

      query_ref = project_nominal_ref(root_unit, tree, inner[:path_ref])
      query = snapshot.query_nominal_path(query_ref, box_slot.namespace_ref, AdamasV2::ProjectNominalLookupMode::TypeContext)
      query.should be_a(AdamasV2::ProjectNominalPathUnknown)
      unknown = query.as(AdamasV2::ProjectNominalPathUnknown)
      unknown.reasons.should contain(AdamasV2::NominalUnknownReason::OrdinaryTypeLookupNotImplemented)
      unknown.reasons.should contain(AdamasV2::NominalUnknownReason::ImplicitSemanticParentLookup)
      qualified_box = project_nominal_ref(root_unit, tree, box[:declaration_ref])
      unknown.source_refs.should contain(qualified_box)

      returned_events = snapshot.events
      returned_events.clear
      snapshot.events.size.should be > 0
      returned_footprints = snapshot.footprints
      returned_footprints.clear
      snapshot.footprints.size.should be > 0
      unknown.reasons.clear
      unknown.source_refs.clear
      unknown.reasons.should contain(AdamasV2::NominalUnknownReason::OrdinaryTypeLookupNotImplemented)
      snapshot.query_nominal_path(
        query_ref,
        box_slot.namespace_ref,
        AdamasV2::ProjectNominalLookupMode::TypeContext
      ).as(AdamasV2::ProjectNominalPathUnknown).reasons.should contain(
        AdamasV2::NominalUnknownReason::ImplicitSemanticParentLookup
      )
    ensure
      workspace.remove
    end
  end
end

describe "ProjectNominalIndexBuilder resource budgets" do
  it "admits every positive cap at N and rejects the same input at N minus one" do
    workspace = ProjectNominalSpecWorkspace.new
    begin
      workspace.write(
        "root.cr",
        "class Before\nend\nrequire \"./child\"\nclass After\nend\n"
      )
      workspace.write(
        "child.cr",
        "class Middle\nend\nrequire \"./grandchild\"\n"
      )
      workspace.write("grandchild.cr", "class Deep\nend\n")

      parsed = project_nominal_session(workspace)
      parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      units = parsed.sources.units.values
      nodes = parsed.parses.values.sum(0_i64) { |result| result.tree.not_nil!.node_count }
      require_edges = parsed.sources.require_edge_count.to_i64
      events = project_nominal_unit_event_count(parsed)
      unit_depth = 2
      ast_depth = parsed.parses.values.max_of do |result|
        project_nominal_tree_height(result.tree.not_nil!)
      end
      total_bytes = units.sum(0_i64, &.byte_count)

      exact_budgets = [
        project_nominal_budget(max_units: units.size),
        project_nominal_budget(max_nodes: nodes),
        project_nominal_budget(max_require_edges: require_edges),
        project_nominal_budget(max_events: events),
        project_nominal_budget(max_unit_depth: unit_depth),
        project_nominal_budget(max_ast_depth: ast_depth),
        project_nominal_budget(max_total_source_bytes: total_bytes),
      ]
      exact_budgets.each do |budget|
        result = AdamasV2::ProjectNominalIndexBuilder.build(parsed, budget)
        result.should be_a(AdamasV2::ProjectNominalIndexed)
      end

      over_budget_inputs = [
        project_nominal_budget(max_units: units.size - 1),
        project_nominal_budget(max_nodes: nodes - 1),
        project_nominal_budget(max_require_edges: require_edges - 1),
        project_nominal_budget(max_events: events - 1),
        project_nominal_budget(max_unit_depth: unit_depth - 1),
        project_nominal_budget(max_ast_depth: ast_depth - 1),
        project_nominal_budget(max_total_source_bytes: total_bytes - 1),
      ]
      over_budget_inputs.each do |budget|
        result = AdamasV2::ProjectNominalIndexBuilder.build(parsed, budget)
        result.should be_a(AdamasV2::ProjectNominalUnavailable)
        result.as(AdamasV2::ProjectNominalUnavailable).reason.should eq(
          AdamasV2::ProjectNominalUnavailableReason::BudgetExceeded
        )
      end
    ensure
      workspace.remove
    end
  end

  it "rejects zero for each independent positive cap" do
    expect_raises(ArgumentError) { project_nominal_budget(max_units: 0) }
    expect_raises(ArgumentError) { project_nominal_budget(max_nodes: 0_i64) }
    expect_raises(ArgumentError) { project_nominal_budget(max_require_edges: 0_i64) }
    expect_raises(ArgumentError) { project_nominal_budget(max_events: 0_i64) }
    expect_raises(ArgumentError) { project_nominal_budget(max_unit_depth: 0) }
    expect_raises(ArgumentError) { project_nominal_budget(max_ast_depth: 0) }
    expect_raises(ArgumentError) { project_nominal_budget(max_total_source_bytes: 0_i64) }
  end

  it "charges full syntax-tree height inside a method that contributes no nominal event" do
    depth = 14
    body = String.build do |io|
      depth.times { io << "if true\n" }
      io << "0\n"
      depth.times { io << "else\n0\nend\n" }
    end
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new(
        "project-nominal-deep-ast",
        File.join(Dir.current, ".cache/oracle/verification/project-nominal/preparation/deep-ast.cr"),
        "project-nominal-deep-ast-root"
      ),
      "def ignored() : Int32\n#{body}end\n".to_slice
    )
    parsed_unit = AdamasV2::Parser.new(revision).parse
    parsed_unit.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = parsed_unit.tree.not_nil!
    project_nominal_tree_height(tree).should be > depth
    tree.nodes.none? do |node|
      node.kind.module_def? || node.kind.class_def? || node.kind.enum_def?
    end.should be_true

    key = revision.unit
    captured = AdamasV2::CapturedUnit.new(key.uri, revision, 0_u64)
    sources = AdamasV2::ProjectSourceSnapshot.new(
      key,
      {key => captured},
      ([] of AdamasV2::LocalRequireEdge),
      AdamasV2::SourceClosureStatus::CapturedForLocalProfile,
      AdamasV2::SourceCaptureStatus::Stable
    )
    parsed = project_nominal_parsed_snapshot(sources, {key => parsed_unit})
    height = project_nominal_tree_height(tree)
    exact = AdamasV2::ProjectNominalIndexBuilder.build(
      parsed,
      project_nominal_budget(max_ast_depth: height)
    )
    exact.should be_a(AdamasV2::ProjectNominalIndexed)
    over = AdamasV2::ProjectNominalIndexBuilder.build(
      parsed,
      project_nominal_budget(max_ast_depth: height - 1)
    )
    over.should be_a(AdamasV2::ProjectNominalUnavailable)
    over.as(AdamasV2::ProjectNominalUnavailable).reason.should eq(
      AdamasV2::ProjectNominalUnavailableReason::BudgetExceeded
    )
  end
end

describe "ProjectNominalIndexBuilder structural and ownership guards" do
  it "keeps a caller-supplied local-ready snapshot unavailable when it carries pinned require edges" do
    unit = project_nominal_manual_unit(
      File.join(Dir.current, ".cache/oracle/verification/project-nominal/preparation/pinned-edge-root.cr"),
      "require \"sync/mutex\"\nclass PinnedEdgeRoot\nend\n",
      "project-nominal-pinned-edge",
      "project-nominal-pinned-edge-root"
    )
    discovered = AdamasV2::LocalRequireDiscovery.discover(unit[:parsed])
    discovered.size.should eq(1)
    authored = discovered.first
    pinned_edge = AdamasV2::PinnedRequireEdge.new(
      unit[:key],
      unit[:revision],
      authored.literal,
      authored.source_range,
      0_u64,
      nil,
      nil,
      AdamasV2::PinnedRequireEdgeResolution::NotFound
    )
    sources = AdamasV2::ProjectSourceSnapshot.new(
      unit[:key],
      {unit[:key] => unit[:captured]},
      ([] of AdamasV2::LocalRequireEdge),
      AdamasV2::SourceClosureStatus::CapturedForLocalProfile,
      AdamasV2::SourceCaptureStatus::Stable,
      [pinned_edge],
      false
    )
    sources.contains_pinned_sources?.should be_true

    result = AdamasV2::ProjectNominalIndexBuilder.build(
      project_nominal_parsed_snapshot(sources, {unit[:key] => unit[:parsed]}),
      project_nominal_budget
    )

    result.should be_a(AdamasV2::ProjectNominalUnavailable)
    result.as(AdamasV2::ProjectNominalUnavailable).reason.should eq(
      AdamasV2::ProjectNominalUnavailableReason::NotReady
    )
  end

  it "indexes a supported snapshot with a nonexistent canonical source path" do
    path = File.join(
      Dir.current,
      ".cache/oracle/verification/project-nominal/preparation/not-materialized-root.cr"
    )
    File.exists?(path).should be_false
    key = AdamasV2::SourceUnitKey.new("project-nominal-manual", path, "project-nominal-manual-root")
    revision = AdamasV2::SourceRevision.capture(key, "class ManualRoot\nend\n".to_slice)
    parsed_unit = AdamasV2::Parser.new(revision).parse
    parsed_unit.status.should eq(AdamasV2::ParseStatus::Complete)
    captured = AdamasV2::CapturedUnit.new(path, revision, 0_u64)
    sources = AdamasV2::ProjectSourceSnapshot.new(
      key,
      {key => captured},
      ([] of AdamasV2::LocalRequireEdge),
      AdamasV2::SourceClosureStatus::CapturedForLocalProfile,
      AdamasV2::SourceCaptureStatus::Stable
    )
    parsed = project_nominal_parsed_snapshot(sources, {key => parsed_unit})

    project_nominal_index(parsed).events.size.should eq(1)
    File.exists?(path).should be_false
  end

  it "rejects missing or extra parses and captured key/path substitutions" do
    path = File.join(
      Dir.current,
      ".cache/oracle/verification/project-nominal/preparation/shape-root.cr"
    )
    unit = project_nominal_manual_unit(
      path,
      "class ShapeRoot\nend\n",
      "project-nominal-shape",
      "project-nominal-shape-root"
    )
    sources = AdamasV2::ProjectSourceSnapshot.new(
      unit[:key],
      {unit[:key] => unit[:captured]},
      ([] of AdamasV2::LocalRequireEdge),
      AdamasV2::SourceClosureStatus::CapturedForLocalProfile,
      AdamasV2::SourceCaptureStatus::Stable
    )

    missing_parses = {} of AdamasV2::SourceUnitKey => AdamasV2::ParseResult
    missing = AdamasV2::ProjectNominalIndexBuilder.build(
      project_nominal_parsed_snapshot(sources, missing_parses),
      project_nominal_budget
    )
    project_nominal_input_code(missing).should eq("ParseUnitCountMismatch")

    extra = project_nominal_manual_unit(
      "#{path}.extra.cr",
      "class ExtraParse\nend\n",
      "project-nominal-shape",
      "project-nominal-shape-root"
    )
    extra_parses = {
      unit[:key]  => unit[:parsed],
      extra[:key] => extra[:parsed],
    }
    extra_result = AdamasV2::ProjectNominalIndexBuilder.build(
      project_nominal_parsed_snapshot(sources, extra_parses),
      project_nominal_budget
    )
    project_nominal_input_code(extra_result).should eq("ParseUnitCountMismatch")

    wrong_path_capture = AdamasV2::CapturedUnit.new("#{path}.shadow", unit[:revision], 0_u64)
    wrong_path_sources = AdamasV2::ProjectSourceSnapshot.new(
      unit[:key],
      {unit[:key] => wrong_path_capture},
      ([] of AdamasV2::LocalRequireEdge),
      AdamasV2::SourceClosureStatus::CapturedForLocalProfile,
      AdamasV2::SourceCaptureStatus::Stable
    )
    wrong_path = AdamasV2::ProjectNominalIndexBuilder.build(
      project_nominal_parsed_snapshot(wrong_path_sources, {unit[:key] => unit[:parsed]}),
      project_nominal_budget
    )
    project_nominal_input_code(wrong_path).should eq("UnitPathMismatch")

    foreign = project_nominal_manual_unit(
      "#{path}.foreign.cr",
      "class ForeignUnit\nend\n",
      "project-nominal-shape",
      "project-nominal-shape-root"
    )
    wrong_key_sources = AdamasV2::ProjectSourceSnapshot.new(
      unit[:key],
      {unit[:key] => foreign[:captured]},
      ([] of AdamasV2::LocalRequireEdge),
      AdamasV2::SourceClosureStatus::CapturedForLocalProfile,
      AdamasV2::SourceCaptureStatus::Stable
    )
    wrong_key = AdamasV2::ProjectNominalIndexBuilder.build(
      project_nominal_parsed_snapshot(wrong_key_sources, {unit[:key] => unit[:parsed]}),
      project_nominal_budget
    )
    project_nominal_input_code(wrong_key).should eq("UnitKeyMismatch")
  end

  it "rejects exact-class substitutions at the captured unit and syntax-tree boundaries" do
    path = File.join(
      Dir.current,
      ".cache/oracle/verification/project-nominal/preparation/concrete-class.cr"
    )
    unit = project_nominal_manual_unit(
      path,
      "class ConcreteClass\nend\n",
      "project-nominal-concrete",
      "project-nominal-concrete-root"
    )
    sources_for = ->(captured : AdamasV2::CapturedUnit) {
      AdamasV2::ProjectSourceSnapshot.new(
        unit[:key],
        {unit[:key] => captured},
        ([] of AdamasV2::LocalRequireEdge),
        AdamasV2::SourceClosureStatus::CapturedForLocalProfile,
        AdamasV2::SourceCaptureStatus::Stable
      )
    }

    subclass_capture = ProjectNominalCapturedUnitSubclass.new(path, unit[:revision], 0_u64)
    rejected_capture = AdamasV2::ProjectNominalIndexBuilder.build(
      project_nominal_parsed_snapshot(sources_for.call(subclass_capture), {unit[:key] => unit[:parsed]}),
      project_nominal_budget
    )
    project_nominal_input_code(rejected_capture).should eq("UnsupportedCapturedUnitClass")

    tree = unit[:parsed].tree.not_nil!
    subclass_tree = ProjectNominalLegacySyntaxTreeSubclass.new(
      unit[:revision],
      tree.arena_id,
      tree.root,
      tree.nodes
    )
    subclass_parse = AdamasV2::ParseResult.new(
      unit[:revision],
      AdamasV2::ParseStatus::Complete,
      nil,
      subclass_tree
    )
    rejected_tree = AdamasV2::ProjectNominalIndexBuilder.build(
      project_nominal_parsed_snapshot(sources_for.call(unit[:captured]), {unit[:key] => subclass_parse}),
      project_nominal_budget
    )
    project_nominal_input_code(rejected_tree).should eq("UnsupportedSyntaxTreeClass")
  end

  it "rejects a missing captured edge and a foreign consumer revision" do
    workspace = ProjectNominalSpecWorkspace.new
    begin
      workspace.write("root.cr", "require \"./child\"\nclass EdgeRoot\nend\n")
      workspace.write("child.cr", "class EdgeChild\nend\n")
      parsed = project_nominal_session(workspace)
      parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      edge = parsed.sources.local_requires.first

      missing_edge = project_nominal_rebuild_sources(
        parsed,
        parsed.sources.units,
        [] of AdamasV2::LocalRequireEdge
      )
      project_nominal_input_code(
        AdamasV2::ProjectNominalIndexBuilder.build(missing_edge, project_nominal_budget)
      ).should eq("RequireEdgeCountMismatch")

      foreign_revision = AdamasV2::SourceRevision.capture(edge.consumer, edge.consumer_revision.bytes)
      foreign_revision.id.should_not eq(edge.consumer_revision.id)
      foreign_span = AdamasV2::SourceSpan.new(
        foreign_revision,
        edge.source_range.start_byte,
        edge.source_range.end_byte
      )
      expect_raises(ArgumentError) do
        AdamasV2::LocalRequireEdge.new(
          edge.consumer,
          edge.consumer_revision,
          edge.literal,
          foreign_span,
          edge.ordinal,
          edge.target,
          edge.resolution
        )
      end
      forged_edge = AdamasV2::LocalRequireEdge.new(
        edge.consumer,
        foreign_revision,
        edge.literal,
        foreign_span,
        edge.ordinal,
        edge.target,
        edge.resolution
      )
      foreign_consumer = project_nominal_rebuild_sources(
        parsed,
        parsed.sources.units,
        [forged_edge]
      )
      project_nominal_input_code(
        AdamasV2::ProjectNominalIndexBuilder.build(foreign_consumer, project_nominal_budget)
      ).should eq("RequireRevisionMismatch")
    ensure
      workspace.remove
    end
  end

  it "rejects a resolved target outside the captured member set" do
    workspace = ProjectNominalSpecWorkspace.new
    begin
      workspace.write("root.cr", "require \"./child\"\nclass EdgeRoot\nend\n")
      workspace.write("child.cr", "class EdgeChild\nend\n")
      parsed = project_nominal_session(workspace)
      edge = parsed.sources.local_requires.first
      nonmember = AdamasV2::SourceUnitKey.new(
        edge.consumer.workspace_id,
        workspace.absolute("missing.cr"),
        edge.consumer.resolution_root_id
      )
      forged_edge = edge.with_resolution(nonmember, AdamasV2::LocalRequireResolution::Resolved)
      forged = project_nominal_rebuild_sources(parsed, parsed.sources.units, [forged_edge])

      project_nominal_input_code(
        AdamasV2::ProjectNominalIndexBuilder.build(forged, project_nominal_budget)
      ).should eq("RequireTargetUncaptured")
    ensure
      workspace.remove
    end
  end

  it "indexes a two-unit require cycle within exact unit, edge, and depth budgets" do
    directory = File.join(
      Dir.current,
      ".cache/oracle/verification/project-nominal/preparation/manual-graph"
    )
    root_path = File.join(directory, "root.cr")
    child_path = File.join(directory, "child.cr")
    root = project_nominal_manual_unit(
      root_path,
      "require \"./child\"\nclass CycleRoot\nend\n",
      "project-nominal-manual-graph",
      "project-nominal-manual-graph-root"
    )
    child = project_nominal_manual_unit(
      child_path,
      "require \"./root\"\nclass CycleChild\nend\n",
      "project-nominal-manual-graph",
      "project-nominal-manual-graph-root"
    )
    child_capture = AdamasV2::CapturedUnit.new(child_path, child[:revision], 1_u64)
    cyclic_sources = AdamasV2::ProjectSourceSnapshot.new(
      root[:key],
      {root[:key] => root[:captured], child[:key] => child_capture},
      [
        project_nominal_resolved_edge(root[:parsed], child[:key], 0_u64),
        project_nominal_resolved_edge(child[:parsed], root[:key], 1_u64),
      ],
      AdamasV2::SourceClosureStatus::CapturedForLocalProfile,
      AdamasV2::SourceCaptureStatus::Stable
    )
    cyclic_parsed = project_nominal_parsed_snapshot(
      cyclic_sources,
      {root[:key] => root[:parsed], child[:key] => child[:parsed]}
    )
    cycle_result = AdamasV2::ProjectNominalIndexBuilder.build(
      cyclic_parsed,
      project_nominal_budget(max_units: 2, max_require_edges: 2, max_unit_depth: 1)
    )
    cycle_result.should be_a(AdamasV2::ProjectNominalIndexed)
  end

  it "rejects a disconnected captured unit" do
    directory = File.join(
      Dir.current,
      ".cache/oracle/verification/project-nominal/preparation/manual-graph"
    )
    root_path = File.join(directory, "root.cr")
    child_path = File.join(directory, "child.cr")
    orphan_root = project_nominal_manual_unit(
      root_path,
      "class OrphanRoot\nend\n",
      "project-nominal-manual-graph",
      "project-nominal-manual-graph-root"
    )
    orphan_root_capture = AdamasV2::CapturedUnit.new(root_path, orphan_root[:revision], 0_u64)
    isolated = project_nominal_manual_unit(
      child_path,
      "class IsolatedUnit\nend\n",
      "project-nominal-manual-graph",
      "project-nominal-manual-graph-root"
    )
    isolated_capture = AdamasV2::CapturedUnit.new(child_path, isolated[:revision], 1_u64)
    orphan_sources = AdamasV2::ProjectSourceSnapshot.new(
      orphan_root[:key],
      {orphan_root[:key] => orphan_root_capture, isolated[:key] => isolated_capture},
      ([] of AdamasV2::LocalRequireEdge),
      AdamasV2::SourceClosureStatus::CapturedForLocalProfile,
      AdamasV2::SourceCaptureStatus::Stable
    )
    orphan_parsed = project_nominal_parsed_snapshot(
      orphan_sources,
      {orphan_root[:key] => orphan_root[:parsed], isolated[:key] => isolated[:parsed]}
    )
    project_nominal_input_code(
      AdamasV2::ProjectNominalIndexBuilder.build(orphan_parsed, project_nominal_budget)
    ).should eq("UnreachableUnit")
  end

  it "rejects a same-bytes parse revision substituted for the captured revision" do
    path = File.join(
      Dir.current,
      ".cache/oracle/verification/project-nominal/preparation/revision-substitution.cr"
    )
    key = AdamasV2::SourceUnitKey.new("project-nominal-revision", path, "project-nominal-revision-root")
    bytes = "class RevisionProbe\nend\n".to_slice
    captured_revision = AdamasV2::SourceRevision.capture(key, bytes)
    parsed_revision = AdamasV2::SourceRevision.capture(key, bytes)
    parsed_revision.id.should_not eq(captured_revision.id)
    parsed_unit = AdamasV2::Parser.new(parsed_revision).parse
    parsed_unit.status.should eq(AdamasV2::ParseStatus::Complete)
    captured = AdamasV2::CapturedUnit.new(path, captured_revision, 0_u64)
    sources = AdamasV2::ProjectSourceSnapshot.new(
      key,
      {key => captured},
      ([] of AdamasV2::LocalRequireEdge),
      AdamasV2::SourceClosureStatus::CapturedForLocalProfile,
      AdamasV2::SourceCaptureStatus::Stable
    )
    parsed = project_nominal_parsed_snapshot(sources, {key => parsed_unit})

    result = AdamasV2::ProjectNominalIndexBuilder.build(parsed, project_nominal_budget)
    result.should be_a(AdamasV2::ProjectNominalRejected)
    result.as(AdamasV2::ProjectNominalRejected).diagnostics.first.as(
      AdamasV2::ProjectNominalInputDiagnostic
    ).code.should eq("ParseRevisionMismatch")
  end

  it "rejects a forged duplicate require marker span even when literal, target, and ordinal match" do
    workspace = ProjectNominalSpecWorkspace.new
    begin
      workspace.write(
        "root.cr",
        "require \"./child\"\nrequire \"./child\"\nclass AfterRequires\nend\n"
      )
      workspace.write("child.cr", "class RequiredOnce\nend\n")
      parsed = project_nominal_session(workspace)
      parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      edges = parsed.sources.local_requires
      edges.size.should eq(2)
      edges[0].source_range.should_not eq(edges[1].source_range)
      second = edges[1]
      forged_second = AdamasV2::LocalRequireEdge.new(
        second.consumer,
        second.consumer_revision,
        second.literal,
        edges[0].source_range,
        second.ordinal,
        second.target,
        second.resolution
      )
      forged_edges = [edges[0], forged_second]
      forged = project_nominal_rebuild_sources(parsed, parsed.sources.units, forged_edges)

      result = AdamasV2::ProjectNominalIndexBuilder.build(forged, project_nominal_budget)
      result.should be_a(AdamasV2::ProjectNominalRejected)
      result.as(AdamasV2::ProjectNominalRejected).diagnostics.first.as(
        AdamasV2::ProjectNominalInputDiagnostic
      ).code.should eq("RequireEdgeSourceMismatch")

      duplicated_edge = project_nominal_rebuild_sources(
        parsed,
        parsed.sources.units,
        [edges[0], edges[0]]
      )
      project_nominal_input_code(
        AdamasV2::ProjectNominalIndexBuilder.build(duplicated_edge, project_nominal_budget)
      ).should eq("RequireEdgeSourceMismatch")
    ensure
      workspace.remove
    end
  end
end

describe "ProjectNominalIndexBuilder require replay graph" do
  it "replays the captured four-unit require-once graph at exact budgets" do
    workspace = ProjectNominalSpecWorkspace.new
    begin
      source_bytes = project_nominal_require_once_fixture(workspace)
      parsed = project_nominal_session(workspace)

      # Establish complete single-unit parses and the retained DFS graph before
      # checking the cycle compatibility expectation.
      parsed.parses.size.should eq(4)
      parsed.parses.values.each do |result|
        result.status.should eq(AdamasV2::ParseStatus::Complete)
      end
      ordered_units = parsed.sources.units.values.to_a.sort_by(&.discovery_ordinal)
      expected_paths = [
        workspace.absolute("root.cr"),
        workspace.absolute("a.cr"),
        workspace.absolute("c.cr"),
        workspace.absolute("b.cr"),
      ]
      ordered_units.map(&.canonical_absolute_path).should eq(expected_paths)
      ordered_units.map(&.discovery_ordinal).should eq([0_u64, 1_u64, 2_u64, 3_u64])
      ordered_units.each do |unit|
        filename = unit.canonical_absolute_path.split('/').last
        String.new(unit.revision.bytes).should eq(source_bytes[filename])
        unit.content_sha256.should eq(Digest::SHA256.hexdigest(source_bytes[filename]))
        parsed.parses[unit.key].revision.id.should eq(unit.revision.id)
      end

      edges = parsed.sources.local_requires
      edges.size.should eq(6)
      edges.map(&.ordinal).should eq([0_u64, 1_u64, 2_u64, 3_u64, 4_u64, 5_u64])
      edges.map { |edge| edge.consumer.uri.split('/').last }.should eq([
        "root.cr", "a.cr", "c.cr", "root.cr", "root.cr", "b.cr",
      ])
      edges.map(&.literal).should eq(["./a", "./c", "./a", "./a", "./b", "./c"])
      edges.map { |edge| edge.target.not_nil!.uri.split('/').last }.should eq([
        "a.cr", "c.cr", "a.cr", "a.cr", "b.cr", "c.cr",
      ])

      # Mutations happen after the captured snapshot was published. The same
      # ParsedSourceSnapshot must continue to own and replay the original bytes.
      source_bytes.each do |path, _source|
        workspace.write(path, "\"changed after capture\"\n")
      end
      ordered_units.each do |unit|
        filename = unit.canonical_absolute_path.split('/').last
        String.new(unit.revision.bytes).should eq(source_bytes[filename])
        unit.content_sha256.should eq(Digest::SHA256.hexdigest(source_bytes[filename]))
        parsed.parses[unit.key].revision.id.should eq(unit.revision.id)
      end

      exact = AdamasV2::ProjectNominalIndexBuilder.build(
        parsed,
        project_nominal_budget(max_units: 4, max_require_edges: 6, max_unit_depth: 2)
      )
      exact.should be_a(AdamasV2::ProjectNominalIndexed)

      parsed.sources.capture_status.should eq(AdamasV2::SourceCaptureStatus::Stable)
      parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      parsed.sources.closure_status.should eq(AdamasV2::SourceClosureStatus::CapturedForLocalProfile)
      edges.all? { |edge| edge.resolution.resolved? }.should be_true
      parsed.diagnostics.any? { |item| item.code.to_s == "RequireCycle" }.should be_false

      unit_limited = AdamasV2::ProjectNominalIndexBuilder.build(
        parsed,
        project_nominal_budget(max_units: 3, max_require_edges: 6, max_unit_depth: 2)
      )
      unit_limited.should be_a(AdamasV2::ProjectNominalUnavailable)
      unit_limited.as(AdamasV2::ProjectNominalUnavailable).reason.should eq(
        AdamasV2::ProjectNominalUnavailableReason::BudgetExceeded
      )

      edge_limited = AdamasV2::ProjectNominalIndexBuilder.build(
        parsed,
        project_nominal_budget(max_units: 4, max_require_edges: 5, max_unit_depth: 2)
      )
      edge_limited.should be_a(AdamasV2::ProjectNominalUnavailable)
      edge_limited.as(AdamasV2::ProjectNominalUnavailable).reason.should eq(
        AdamasV2::ProjectNominalUnavailableReason::BudgetExceeded
      )

      depth_limited = AdamasV2::ProjectNominalIndexBuilder.build(
        parsed,
        project_nominal_budget(max_units: 4, max_require_edges: 6, max_unit_depth: 1)
      )
      depth_limited.should be_a(AdamasV2::ProjectNominalUnavailable)
      depth_limited.as(AdamasV2::ProjectNominalUnavailable).reason.should eq(
        AdamasV2::ProjectNominalUnavailableReason::BudgetExceeded
      )
    ensure
      workspace.remove
    end
  end

  it "reuses a shared dependency without charging its deeper revisitation and ignores map insertion order" do
    workspace = ProjectNominalSpecWorkspace.new
    begin
      workspace.write(
        "root.cr",
        "class RootBefore\nend\nrequire \"./shared\"\n" \
        "class RootMiddle\nend\nrequire \"./branch\"\nclass RootAfter\nend\n"
      )
      workspace.write(
        "branch.cr",
        "class BranchBefore\nend\nrequire \"./shared\"\nclass BranchAfter\nend\n"
      )
      workspace.write("shared.cr", "class Shared\nend\n")

      parsed = project_nominal_session(workspace)
      parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      units = parsed.sources.units
      units.values.map(&.discovery_ordinal).should eq([0_u64, 1_u64, 2_u64])
      snapshot = project_nominal_index(parsed, project_nominal_budget(max_unit_depth: 1))

      event_names = snapshot.events.map do |event|
        result = parsed.parses[event.source_ref.unit_key]
        tree = result.tree.not_nil!
        declaration = tree.resolve(event.source_ref.node_ref)
        path = tree.resolve(declaration.children.first)
        path.children.map { |segment| tree.resolve(segment).name.not_nil! }.join("::")
      end
      event_names.should eq([
        "RootBefore", "Shared", "RootMiddle", "BranchBefore", "BranchAfter", "RootAfter",
      ])
      snapshot.events.map(&.source_ref).size.should eq(6)
      snapshot.events.map(&.project_event_ordinal).should eq([0_i64, 2_i64, 3_i64, 5_i64, 7_i64, 8_i64])

      reverse_units = {} of AdamasV2::SourceUnitKey => AdamasV2::CapturedUnit
      units.to_a.reverse_each { |entry| reverse_units[entry[0]] = entry[1] }
      reordered = project_nominal_rebuild_sources(parsed, reverse_units, parsed.sources.local_requires)
      reordered_snapshot = project_nominal_index(reordered, project_nominal_budget(max_unit_depth: 1))
      reordered_snapshot.events.map(&.source_ref).should eq(snapshot.events.map(&.source_ref))
      reordered_snapshot.events.map(&.project_event_ordinal).should eq(snapshot.events.map(&.project_event_ordinal))

      branch = project_nominal_unit(parsed, workspace.absolute("branch.cr"))
      shared = project_nominal_unit(parsed, workspace.absolute("shared.cr"))
      changed_units = {} of AdamasV2::SourceUnitKey => AdamasV2::CapturedUnit
      units.each do |key, unit|
        changed_ordinal = if key == branch.key
                            1_u64
                          elsif key == shared.key
                            2_u64
                          else
                            unit.discovery_ordinal
                          end
        changed_units[key] = AdamasV2::CapturedUnit.new(unit.canonical_absolute_path, unit.revision, changed_ordinal)
      end
      wrong_discovery = project_nominal_rebuild_sources(parsed, changed_units, parsed.sources.local_requires)
      rejected_discovery = AdamasV2::ProjectNominalIndexBuilder.build(wrong_discovery, project_nominal_budget)
      rejected_discovery.should be_a(AdamasV2::ProjectNominalRejected)
      rejected_discovery.as(AdamasV2::ProjectNominalRejected).diagnostics.first.as(
        AdamasV2::ProjectNominalInputDiagnostic
      ).code.should eq("DiscoveryOrderMismatch")

      wrong_global_order = project_nominal_rebuild_sources(
        parsed,
        units,
        begin
          edges = parsed.sources.local_requires
          edges.size.should eq(3)
          edges.map(&.literal).should eq(["./shared", "./branch", "./shared"])
          [edges[2], edges[0], edges[1]]
        end
      )
      rejected_edges = AdamasV2::ProjectNominalIndexBuilder.build(wrong_global_order, project_nominal_budget)
      rejected_edges.should be_a(AdamasV2::ProjectNominalRejected)
      rejected_edges.as(AdamasV2::ProjectNominalRejected).diagnostics.first.as(
        AdamasV2::ProjectNominalInputDiagnostic
      ).code.should eq("GlobalEdgeOrderMismatch")
    ensure
      workspace.remove
    end
  end

  it "does not pre-register a child path before its require-time prefix exists" do
    workspace = ProjectNominalSpecWorkspace.new
    begin
      workspace.write("root.cr", "require \"./child\"\nmodule Root\nend\n")
      workspace.write("child.cr", "module Root::Child\nend\n")

      parsed = project_nominal_session(workspace)
      parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      snapshot = project_nominal_index(parsed)
      child_unit = project_nominal_unit(parsed, workspace.absolute("child.cr"))
      child_tree = parsed.parses[child_unit.key].tree.not_nil!
      child_decl = project_nominal_declarations(
        child_tree,
        AdamasV2::SyntaxNodeKind::ModuleDef,
        ["Root", "Child"]
      ).first
      query = snapshot.query_nominal_path(
        project_nominal_ref(child_unit, child_tree, child_decl[:path_ref]),
        snapshot.root_namespace_ref,
        AdamasV2::ProjectNominalLookupMode::NominalPath
      )
      query.should be_a(AdamasV2::ProjectNominalPathUnknown)
      query.as(AdamasV2::ProjectNominalPathUnknown).reasons.should contain(
        AdamasV2::NominalUnknownReason::PrefixMayResolveOutsideCapturedUnit
      )
    ensure
      workspace.remove
    end
  end
end

describe "ProjectNominalIndexSnapshot qualified query boundaries" do
  it "rejects foreign declaration refs and foreign namespace handles" do
    left = ProjectNominalSpecWorkspace.new
    right = ProjectNominalSpecWorkspace.new
    begin
      left.write("root.cr", "class LeftName\nend\n")
      right.write("root.cr", "class RightName\nend\n")
      left_parsed = project_nominal_session(left)
      right_parsed = project_nominal_session(right)
      left_snapshot = project_nominal_index(left_parsed)
      right_snapshot = project_nominal_index(right_parsed)

      left_unit = project_nominal_unit(left_parsed, left.absolute("root.cr"))
      left_tree = left_parsed.parses[left_unit.key].tree.not_nil!
      left_decl = project_nominal_declarations(
        left_tree,
        AdamasV2::SyntaxNodeKind::ClassDef,
        ["LeftName"]
      ).first
      left_ref = project_nominal_ref(left_unit, left_tree, left_decl[:path_ref])

      right_unit = project_nominal_unit(right_parsed, right.absolute("root.cr"))
      right_tree = right_parsed.parses[right_unit.key].tree.not_nil!
      right_decl = project_nominal_declarations(
        right_tree,
        AdamasV2::SyntaxNodeKind::ClassDef,
        ["RightName"]
      ).first
      right_ref = project_nominal_ref(right_unit, right_tree, right_decl[:path_ref])

      foreign_node = left_snapshot.query_nominal_path(
        right_ref,
        left_snapshot.root_namespace_ref,
        AdamasV2::ProjectNominalLookupMode::NominalPath
      )
      foreign_node.should be_a(AdamasV2::ProjectNominalPathInvalidReference)
      foreign_node.as(AdamasV2::ProjectNominalPathInvalidReference).code.should eq(
        AdamasV2::ProjectNominalPathErrorCode::ForeignNodeReference
      )

      foreign_namespace = left_snapshot.query_nominal_path(
        left_ref,
        right_snapshot.root_namespace_ref,
        AdamasV2::ProjectNominalLookupMode::NominalPath
      )
      foreign_namespace.should be_a(AdamasV2::ProjectNominalPathInvalidReference)
      foreign_namespace.as(AdamasV2::ProjectNominalPathInvalidReference).code.should eq(
        AdamasV2::ProjectNominalPathErrorCode::ForeignNamespace
      )

      lexical_foreign_namespace = left_snapshot.query_lexical_nominal_path(
        left_ref,
        right_snapshot.root_namespace_ref
      )
      lexical_foreign_namespace.should be_a(AdamasV2::ProjectNominalPathInvalidReference)
      lexical_foreign_namespace.as(AdamasV2::ProjectNominalPathInvalidReference).code.should eq(
        AdamasV2::ProjectNominalPathErrorCode::ForeignNamespace
      )

      declaration_ref = project_nominal_ref(left_unit, left_tree, left_decl[:declaration_ref])
      left_snapshot.slot_for_declaration(left_ref).should be_nil
      declaration_as_path = left_snapshot.query_nominal_path(
        declaration_ref,
        left_snapshot.root_namespace_ref,
        AdamasV2::ProjectNominalLookupMode::NominalPath
      )
      declaration_as_path.should be_a(AdamasV2::ProjectNominalPathInvalidReference)
      declaration_as_path.as(AdamasV2::ProjectNominalPathInvalidReference).code.should eq(
        AdamasV2::ProjectNominalPathErrorCode::NotPath
      )
    ensure
      left.remove
      right.remove
    end
  end
end

describe "ProjectNominalIndexSnapshot lexical nominal query" do
  it "searches outward only until the first prefix binds, then keeps the tail in that slot" do
    workspace = ProjectNominalSpecWorkspace.new
    begin
      workspace.write(
        "root.cr",
        "module Outer\n" \
        "  class Counter\n    module Missing\n    end\n  end\n" \
        "  module Inner\n" \
        "    class Counter\n    end\n" \
        "    class Probe\n      def self.read; Counter::Missing; end\n    end\n" \
        "  end\n" \
        "  module Clear\n" \
        "    class Probe\n      def self.read; Counter::Missing; end\n    end\n" \
        "  end\n" \
        "end\n"
      )
      parsed = project_nominal_session(workspace)
      snapshot = project_nominal_index(parsed)
      unit = project_nominal_unit(parsed, workspace.absolute("root.cr"))
      tree = parsed.parses[unit.key].tree.not_nil!

      path = tree.nodes.find do |node|
        next false unless node.kind.path? && node.children.size == 2
        node.children.map { |ref| tree.resolve(ref).name.not_nil! } == ["Counter", "Missing"]
      end.not_nil!
      path_ref = project_nominal_ref(unit, tree, path.ref)

      probes = project_nominal_declarations(
        tree,
        AdamasV2::SyntaxNodeKind::ClassDef,
        ["Probe"]
      )
      probes.size.should eq(2)
      inner_probe = snapshot.slot_for_declaration(
        project_nominal_ref(unit, tree, probes.first[:declaration_ref])
      ).not_nil!
      clear_probe = snapshot.slot_for_declaration(
        project_nominal_ref(unit, tree, probes.last[:declaration_ref])
      ).not_nil!

      exact = snapshot.query_nominal_path(
        path_ref,
        inner_probe.namespace_ref,
        AdamasV2::ProjectNominalLookupMode::NominalPath
      )
      exact.should be_a(AdamasV2::ProjectNominalPathAbsentWithinCapturedProjectInventory)

      shadowed_tail = snapshot.query_lexical_nominal_path(path_ref, inner_probe.namespace_ref)
      shadowed_tail.should be_a(AdamasV2::ProjectNominalPathAbsentWithinCapturedProjectInventory)

      inherited_prefix = snapshot.query_lexical_nominal_path(path_ref, clear_probe.namespace_ref)
      inherited_prefix.should be_a(AdamasV2::ProjectNominalPathFound)
      inherited_prefix.as(AdamasV2::ProjectNominalPathFound).slot.name.should eq("Missing")

      inner_counters = project_nominal_declarations(
        tree,
        AdamasV2::SyntaxNodeKind::ClassDef,
        ["Counter"]
      )
      inner_counters.size.should eq(2)
      counter_slots = inner_counters.map do |declaration|
        snapshot.slot_for_declaration(
          project_nominal_ref(unit, tree, declaration[:declaration_ref])
        ).not_nil!
      end
      counter_slots.map(&.id).uniq.size.should eq(2)
      counter_slots.map(&.parent_slot_id).uniq.size.should eq(2)
    ensure
      workspace.remove
    end
  end

  it "stops at uncertainty in the nearest prefix instead of falling back outward" do
    workspace = ProjectNominalSpecWorkspace.new
    begin
      workspace.write(
        "root.cr",
        "module Outer\n" \
        "  class Counter\n    module Missing\n    end\n  end\n" \
        "  module Inner\n  end\n" \
        "end\n" \
        "require \"./uncertain\"\n" \
        "module Outer\n" \
        "  module Inner\n" \
        "    class Probe\n      def self.read; Counter::Missing; end\n    end\n" \
        "  end\n" \
        "end\n"
      )
      workspace.write(
        "uncertain.cr",
        "module Outer\n" \
        "  module Inner\n" \
        "    module Counter::Ghost\n    end\n" \
        "  end\n" \
        "end\n"
      )

      parsed = project_nominal_session(workspace)
      snapshot = project_nominal_index(parsed)
      unit = project_nominal_unit(parsed, workspace.absolute("root.cr"))
      tree = parsed.parses[unit.key].tree.not_nil!
      path = tree.nodes.find do |node|
        next false unless node.kind.path? && node.children.size == 2
        node.children.map { |ref| tree.resolve(ref).name.not_nil! } == ["Counter", "Missing"]
      end.not_nil!
      probe = project_nominal_declarations(
        tree,
        AdamasV2::SyntaxNodeKind::ClassDef,
        ["Probe"]
      ).first
      probe_slot = snapshot.slot_for_declaration(
        project_nominal_ref(unit, tree, probe[:declaration_ref])
      ).not_nil!

      result = snapshot.query_lexical_nominal_path(
        project_nominal_ref(unit, tree, path.ref),
        probe_slot.namespace_ref
      )
      result.should be_a(AdamasV2::ProjectNominalPathUnknown)
      result.as(AdamasV2::ProjectNominalPathUnknown).reasons.should contain(
        AdamasV2::NominalUnknownReason::PrefixMayResolveOutsideCapturedUnit
      )
    ensure
      workspace.remove
    end
  end

  it "accepts parent ancestry only from the exact snapshot-issued slot view" do
    left = ProjectNominalSpecWorkspace.new
    right = ProjectNominalSpecWorkspace.new
    begin
      left.write("root.cr", "module Parent\n  class Child\n  end\nend\n")
      right.write("root.cr", "class Foreign\nend\n")

      left_parsed = project_nominal_session(left)
      right_parsed = project_nominal_session(right)
      left_snapshot = project_nominal_index(left_parsed)
      right_snapshot = project_nominal_index(right_parsed)

      left_unit = project_nominal_unit(left_parsed, left.absolute("root.cr"))
      left_tree = left_parsed.parses[left_unit.key].tree.not_nil!
      child_declaration = project_nominal_declarations(
        left_tree,
        AdamasV2::SyntaxNodeKind::ClassDef,
        ["Child"]
      ).first
      child = left_snapshot.slot_for_declaration(
        project_nominal_ref(left_unit, left_tree, child_declaration[:declaration_ref])
      ).not_nil!
      parent = left_snapshot.parent_slot(child).not_nil!
      parent.name.should eq("Parent")

      forged = AdamasV2::ProjectNominalSlotView.new(
        child.id,
        nil,
        child.name,
        child.kind,
        child.is_abstract,
        child.generic_header,
        child.contributions,
        child.namespace_ref
      )
      left_snapshot.parent_slot(forged).should be_nil

      right_unit = project_nominal_unit(right_parsed, right.absolute("root.cr"))
      right_tree = right_parsed.parses[right_unit.key].tree.not_nil!
      foreign_declaration = project_nominal_declarations(
        right_tree,
        AdamasV2::SyntaxNodeKind::ClassDef,
        ["Foreign"]
      ).first
      foreign_slot = right_snapshot.slot_for_declaration(
        project_nominal_ref(right_unit, right_tree, foreign_declaration[:declaration_ref])
      ).not_nil!
      left_snapshot.parent_slot(foreign_slot).should be_nil
    ensure
      left.remove
      right.remove
    end
  end
end

describe "NominalIndexBuilder legacy collector compatibility" do
  it "continues to accept a harmless SyntaxTree subclass through public constructors" do
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("project-nominal-legacy", "mem://legacy-subclass", "legacy-scope"),
      "class LegacySubclassProbe\nend\n".to_slice
    )
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete)
    original = parsed.tree.not_nil!
    subclass_tree = ProjectNominalLegacySyntaxTreeSubclass.new(
      revision,
      original.arena_id,
      original.root,
      original.nodes
    )
    subclass_result = AdamasV2::ParseResult.new(
      revision,
      AdamasV2::ParseStatus::Complete,
      nil,
      subclass_tree
    )

    indexed = AdamasV2::NominalIndexBuilder.build(subclass_result)
    indexed.should be_a(AdamasV2::NominalIndexIndexed)
    indexed.as(AdamasV2::NominalIndexIndexed).index.events.size.should eq(1)
  end
end
