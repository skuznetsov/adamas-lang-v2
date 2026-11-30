require "spec"
require "file_utils"
require "digest/sha256"
require "json"
require "../../src/adamas_v2"
require "../../src/adamas_v2/native/project_call_resolver"
require "../../src/adamas_v2/native/project_scalar_lowering"
require "../support/toolchain_manifest"

private PROJECT_NATIVE_MANIFEST        = AdamasV2::SpecSupport.toolchain_manifest_path
private PROJECT_NATIVE_ORACLE_MANIFEST = File.expand_path("../../tools/oracle/oracle-manifest.json", __DIR__)
private PROJECT_NATIVE_TARGET          = "aarch64-apple-darwin25.6.0"

private class ProjectNativeCompilerWorkspace
  @@next_id = 0

  getter root : String
  @base : String

  def initialize(fixture : String)
    @@next_id += 1
    runtime_root = ENV["TMPDIR"]? || File.join(
      Dir.current,
      ".cache/oracle/verification/project-native-b1/preparation/runtime"
    )
    @base = File.join(runtime_root, "project-native-#{Process.pid}-#{@@next_id}")
    FileUtils.mkdir_p(@base)
    @base = File.realpath(@base)
    @root = File.join(@base, "project")
    FileUtils.mkdir_p(@root)
    copy_fixture(fixture)
  end

  def absolute(path : String) : String
    File.expand_path(path, @root)
  end

  def remove : Nil
    FileUtils.rm_rf(@base)
  end

  private def copy_fixture(fixture : String) : Nil
    source_root = File.expand_path("fixtures/project_native_compiler/#{fixture}", __DIR__)
    Dir.glob(File.join(source_root, "**", "*")).each do |source_path|
      next unless File.file?(source_path)
      relative = source_path.byte_slice(source_root.bytesize + 1, source_path.bytesize - source_root.bytesize - 1)
      destination = File.join(@root, relative)
      FileUtils.mkdir_p(File.dirname(destination))
      File.copy(source_path, destination)
    end
  end
end

private class ProjectNativeSourceOriginSubclass < AdamasV2::ProjectSourceOrigin
  @tree_getter_called : Bool

  def initialize(origin : AdamasV2::ProjectSourceOrigin)
    super(origin.owner, origin.captured, origin.parsed, origin.tree)
    @tree_getter_called = false
  end

  def tree : AdamasV2::SyntaxTree
    @tree_getter_called = true
    super
  end

  def tree_getter_called? : Bool
    @tree_getter_called
  end
end

private class ProjectNativeBudgetSubclass < AdamasV2::ScalarCompileBudget
  @consume_calls : Int32

  def initialize
    super
    @consume_calls = 0
  end

  def consume!(span : AdamasV2::SourceSpan, count : Int32 = 1) : Nil
    @consume_calls += 1
  end

  def consume_calls : Int32
    @consume_calls
  end
end

private class ProjectNativeParsedSnapshotSubclass < AdamasV2::ParsedSourceSnapshot
  @virtual_getter_calls : Int32

  def initialize(snapshot : AdamasV2::ParsedSourceSnapshot)
    super(snapshot.sources, snapshot.parses, snapshot.diagnostics, snapshot.readiness)
    @virtual_getter_calls = 0
  end

  def sources : AdamasV2::ProjectSourceSnapshot
    @virtual_getter_calls += 1
    super
  end

  def readiness : AdamasV2::CompileReadiness
    @virtual_getter_calls += 1
    super
  end

  def parses : Hash(AdamasV2::SourceUnitKey, AdamasV2::ParseResult)
    @virtual_getter_calls += 1
    super
  end

  def parse_count : Int32
    @virtual_getter_calls += 1
    super
  end

  def diagnostics : Array(AdamasV2::CompileDiagnostic)
    @virtual_getter_calls += 1
    super
  end

  def diagnostic_count : Int32
    @virtual_getter_calls += 1
    super
  end

  def virtual_getter_calls : Int32
    @virtual_getter_calls
  end
end

private class ProjectNativeCompilerParser < AdamasV2::SingleUnitParserPort
  def parse(revision : AdamasV2::SourceRevision, budget : AdamasV2::ParseBudget) : AdamasV2::ParseResult
    AdamasV2::Parser.new(revision, budget).parse
  end
end

private def project_native_budget(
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

private def project_native_parse(
  workspace : ProjectNativeCompilerWorkspace,
  root_file : String = "root.cr",
) : AdamasV2::ParsedSourceSnapshot
  provider = AdamasV2::FileSourceProvider.new(
    project_root: workspace.root,
    workspace_id: "project-native-b1-spec",
    resolution_root_id: "project-native-b1-root"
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
    unit_parser: ProjectNativeCompilerParser.new,
    budget: budget
  ).run(root_path: workspace.absolute(root_file))
end

private def project_native_seal(parsed : AdamasV2::ParsedSourceSnapshot)
  result = AdamasV2::ProjectSourceOrigins.seal(parsed, project_native_budget)
  result.should be_a(AdamasV2::ProjectSourceOriginsSealed)
  result.as(AdamasV2::ProjectSourceOriginsSealed).origins
end

private def project_native_rebuild(
  parsed : AdamasV2::ParsedSourceSnapshot,
  units : Hash(AdamasV2::SourceUnitKey, AdamasV2::CapturedUnit) = parsed.sources.units,
  parses : Hash(AdamasV2::SourceUnitKey, AdamasV2::ParseResult) = parsed.parses,
  edges : Array(AdamasV2::LocalRequireEdge) = parsed.sources.local_requires,
) : AdamasV2::ParsedSourceSnapshot
  sources = AdamasV2::ProjectSourceSnapshot.new(
    parsed.sources.root,
    units,
    edges,
    parsed.sources.closure_status,
    parsed.sources.capture_status
  )
  AdamasV2::ParsedSourceSnapshot.new(sources, parses, parsed.diagnostics, parsed.readiness)
end

private def project_native_reverse_hashes(parsed : AdamasV2::ParsedSourceSnapshot) : AdamasV2::ParsedSourceSnapshot
  units = {} of AdamasV2::SourceUnitKey => AdamasV2::CapturedUnit
  parsed.sources.units.to_a.reverse_each { |pair| units[pair[0]] = pair[1] }
  parses = {} of AdamasV2::SourceUnitKey => AdamasV2::ParseResult
  parsed.parses.to_a.reverse_each { |pair| parses[pair[0]] = pair[1] }
  project_native_rebuild(parsed, units, parses)
end

private def project_native_reparse(parsed : AdamasV2::ParsedSourceSnapshot) : AdamasV2::ParsedSourceSnapshot
  parses = {} of AdamasV2::SourceUnitKey => AdamasV2::ParseResult
  parsed.sources.units.each do |key, captured|
    parses[key] = AdamasV2::Parser.new(captured.revision).parse
  end

  # Rebuild captured edge spans from the replacement parse trees. The original
  # edges are tied to the prior parse's SourceSpan objects, even though the
  # SourceRevision and byte geometry are unchanged.
  discovered_by_consumer = {} of AdamasV2::SourceUnitKey => Array(AdamasV2::DiscoveredLocalRequire)
  parsed.sources.units.each_key do |key|
    discovered_by_consumer[key] = AdamasV2::LocalRequireDiscovery.discover(parses[key])
  end
  next_index_by_consumer = {} of AdamasV2::SourceUnitKey => Int32
  edges = parsed.sources.local_requires.map do |edge|
    index = next_index_by_consumer[edge.consumer]? || 0
    item = discovered_by_consumer[edge.consumer][index]
    next_index_by_consumer[edge.consumer] = index + 1
    AdamasV2::LocalRequireEdge.new(
      edge.consumer,
      edge.consumer_revision,
      edge.literal,
      item.source_range,
      edge.ordinal,
      edge.target,
      edge.resolution
    )
  end
  project_native_rebuild(parsed, parsed.sources.units, parses, edges)
end

private def project_native_call_node(origin : AdamasV2::ProjectSourceOrigin, name : String) : AdamasV2::SyntaxNode
  origin.tree.nodes.find { |node| node.kind.call? && node.name == name }.not_nil!
end

private def project_native_tree_with_foreign_function_call_ref(
  tree : AdamasV2::ScalarTree,
  foreign_ref : AdamasV2::NodeRef,
) : AdamasV2::ScalarTree
  nodes = tree.nodes.map do |node|
    if node.kind.function_call?
      AdamasV2::ScalarNode.new(
        node.ref,
        node.kind,
        node.span,
        node.value,
        node.local_slot,
        node.name,
        node.children,
        bool_value: node.bool_value,
        comparison_operators: node.comparison_operators,
        comparison_middle_policies: node.comparison_middle_policies,
        call_result_type: node.call_result_type,
        function_name_span: node.function_name_span,
        function_syntax_ref: foreign_ref,
        call_target: node.call_target
      )
    else
      node
    end
  end
  AdamasV2::ScalarTree.new(
    tree.revision,
    tree.arena_id,
    tree.root,
    tree.local_count,
    nodes,
    tree.local_types,
    tree.local_names
  )
end

private def project_native_top_level_refs(origin : AdamasV2::ProjectSourceOrigin) : Array(AdamasV2::NodeRef)
  root = origin.tree.resolve(origin.tree.root)
  if root.kind.nop?
    [] of AdamasV2::NodeRef
  elsif root.kind.expressions?
    root.children
  else
    [origin.tree.root]
  end
end

private def project_native_ready_program(
  workspace : ProjectNativeCompilerWorkspace,
  root_file : String = "main.cr",
)
  parsed = project_native_parse(workspace, root_file)
  origins = project_native_seal(parsed)
  root = origins.root_origin
  inventory = AdamasV2::ProjectFunctionInventory.build(origins)
  result = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, root).lower
  raise "project scalar lowering failed: #{result.unavailable.try(&.diagnostic.message)}" unless program = result.program
  {parsed: parsed, origins: origins, root: root, inventory: inventory, program: program}
end

private def project_native_span(error : AdamasV2::ProjectCallResolutionError) : AdamasV2::SourceSpan
  error.diagnostic.range.should be_a(AdamasV2::SourceSpan)
  error.diagnostic.range.as(AdamasV2::SourceSpan)
end

private def project_native_text(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : String
  String.new(revision.bytes).byte_slice(span.start_byte.to_i32, (span.end_byte - span.start_byte).to_i32)
end

private def project_native_expect_no_artifacts(output : String) : Nil
  File.exists?(output).should be_false
  stage_pattern = File.join(
    File.dirname(output),
    ".#{File.basename(output)}.adamas-native-#{Process.pid}-*"
  )
  Dir.glob(stage_pattern).should be_empty
end

describe AdamasV2::ProjectSourceOrigins do
  it "seals the validator's exact trees and rejects foreign and stale qualified refs" do
    workspace = ProjectNativeCompilerWorkspace.new("increment")
    begin
      parsed = project_native_parse(workspace)
      origins = project_native_seal(parsed)
      origin = origins.origin_for(parsed.sources.root).not_nil!
      local = origin.ref(origin.tree.root)
      origins.resolve(local).node.ref.should eq(origin.tree.root)

      second_seal = project_native_seal(parsed)
      foreign_owner_error = expect_raises(AdamasV2::ProjectSourceRefError) do
        second_seal.resolve(local)
      end
      foreign_owner_error.code.should eq(AdamasV2::ProjectSourceRefErrorCode::ForeignOwner)

      second_parse = AdamasV2::Parser.new(origin.revision).parse
      second_tree = second_parse.tree.not_nil!
      second_tree.root.index.should eq(origin.tree.root.index)
      foreign_node_error = expect_raises(AdamasV2::ProjectSourceRefError) do
        origin.ref(second_tree.root)
      end
      foreign_node_error.code.should eq(AdamasV2::ProjectSourceRefErrorCode::ForeignNodeReference)

      unknown_key = AdamasV2::SourceUnitKey.new(
        origin.unit_key.workspace_id,
        "mem://project-native-b1/unknown.cr",
        origin.unit_key.resolution_root_id
      )
      unknown_unit_ref = AdamasV2::ProjectSourceRef.new(
        origins.owner,
        unknown_key,
        origin.revision,
        origin.tree.arena_id,
        origin.tree.root
      )
      unknown_unit_error = expect_raises(AdamasV2::ProjectSourceRefError) { origins.resolve(unknown_unit_ref) }
      unknown_unit_error.code.should eq(AdamasV2::ProjectSourceRefErrorCode::UnknownUnit)

      other_revision = AdamasV2::SourceRevision.capture(origin.unit_key, origin.revision.bytes)
      other_tree = AdamasV2::Parser.new(other_revision).parse.tree.not_nil!
      wrong_arena_ref = AdamasV2::ProjectSourceRef.new(
        origins.owner,
        origin.unit_key,
        origin.revision,
        other_tree.arena_id,
        origin.tree.root
      )
      wrong_arena_error = expect_raises(AdamasV2::ProjectSourceRefError) { origins.resolve(wrong_arena_ref) }
      wrong_arena_error.code.should eq(AdamasV2::ProjectSourceRefErrorCode::ArenaMismatch)

      invalid_slot_ref = AdamasV2::ProjectSourceRef.new(
        origins.owner,
        origin.unit_key,
        origin.revision,
        origin.tree.arena_id,
        AdamasV2::NodeRef.new(origin.tree.arena_id, Int64::MAX)
      )
      invalid_slot_error = expect_raises(AdamasV2::ProjectSourceRefError) { origins.resolve(invalid_slot_ref) }
      invalid_slot_error.code.should eq(AdamasV2::ProjectSourceRefErrorCode::ForeignNodeReference)

      stale_revision = AdamasV2::SourceRevision.capture(origin.revision.unit, origin.revision.bytes)
      stale = AdamasV2::ProjectSourceRef.new(
        origins.owner,
        origin.unit_key,
        stale_revision,
        origin.tree.arena_id,
        origin.tree.root
      )
      stale_revision_error = expect_raises(AdamasV2::ProjectSourceRefError) do
        origins.resolve(stale)
      end
      stale_revision_error.code.should eq(AdamasV2::ProjectSourceRefErrorCode::RevisionMismatch)

      refs = origins.origins
      refs.clear
      origins.origins.size.should eq(3)
      map = origins.origins_by_unit
      map.clear
      origins.origins_by_unit.size.should eq(3)
    ensure
      workspace.remove
    end
  end

  it "refuses incomplete, reordered, mistargeted, stale, and orphaned capture graphs" do
    workspace = ProjectNativeCompilerWorkspace.new("increment")
    begin
      parsed = project_native_parse(workspace)
      edges = parsed.sources.local_requires
      edges.size.should eq(2)

      incomplete = project_native_rebuild(parsed, edges: [] of AdamasV2::LocalRequireEdge)
      AdamasV2::ProjectSourceOrigins.seal(incomplete, project_native_budget).should be_a(AdamasV2::ProjectSourceOriginsRejected)

      reordered = project_native_rebuild(parsed, edges: edges.reverse)
      AdamasV2::ProjectSourceOrigins.seal(reordered, project_native_budget).should be_a(AdamasV2::ProjectSourceOriginsRejected)

      units = parsed.sources.units
      other_key = units.keys.find { |key| key != parsed.sources.root && key.uri.ends_with?("other.cr") }.not_nil!
      mistargeted_edges = edges.map_with_index do |edge, index|
        index == 0 ? edge.with_resolution(other_key, AdamasV2::LocalRequireResolution::Resolved) : edge
      end
      mistargeted = project_native_rebuild(parsed, edges: mistargeted_edges)
      AdamasV2::ProjectSourceOrigins.seal(mistargeted, project_native_budget).should be_a(AdamasV2::ProjectSourceOriginsRejected)

      helper = units.values.find { |unit| unit.canonical_absolute_path.ends_with?("helper.cr") }.not_nil!
      stale_revision = AdamasV2::SourceRevision.capture(helper.key, helper.revision.bytes)
      stale_capture = AdamasV2::CapturedUnit.new(helper.canonical_absolute_path, stale_revision, helper.discovery_ordinal)
      stale_units = units.dup
      stale_units[helper.key] = stale_capture
      stale = project_native_rebuild(parsed, units: stale_units)
      AdamasV2::ProjectSourceOrigins.seal(stale, project_native_budget).should be_a(AdamasV2::ProjectSourceOriginsRejected)

      orphan_path = workspace.absolute("orphan.cr")
      orphan_key = AdamasV2::SourceUnitKey.new(
        parsed.sources.root.workspace_id,
        orphan_path,
        parsed.sources.root.resolution_root_id
      )
      orphan_revision = AdamasV2::SourceRevision.capture(orphan_key, "1".to_slice)
      orphan_parse = AdamasV2::Parser.new(orphan_revision).parse
      orphan_capture = AdamasV2::CapturedUnit.new(orphan_path, orphan_revision, 3_u64)
      orphan_units = units.dup
      orphan_units[orphan_key] = orphan_capture
      orphan_parses = parsed.parses.dup
      orphan_parses[orphan_key] = orphan_parse
      orphaned = project_native_rebuild(parsed, orphan_units, orphan_parses)
      AdamasV2::ProjectSourceOrigins.seal(orphaned, project_native_budget).should be_a(AdamasV2::ProjectSourceOriginsRejected)

      capped = AdamasV2::ProjectSourceOrigins.seal(parsed, project_native_budget(max_units: 1))
      capped.should be_a(AdamasV2::ProjectSourceOriginsUnavailable)
      capped.as(AdamasV2::ProjectSourceOriginsUnavailable).reason.should eq(AdamasV2::ProjectNominalUnavailableReason::BudgetExceeded)
    ensure
      workspace.remove
    end
  end
end

describe AdamasV2::ProjectFunctionInventory do
  it "binds the exact two-unit increment source pair without executing it" do
    workspace = ProjectNativeCompilerWorkspace.new("two-unit-increment")
    begin
      parsed = project_native_parse(workspace, "main.cr")
      parsed.sources.units.size.should eq(2)

      origins = project_native_seal(parsed)
      root = origins.origin_for(parsed.sources.root).not_nil!
      helper_key = parsed.sources.units.keys.find { |key| key.uri.ends_with?("lib/increment.cr") }.not_nil!
      helper = origins.origin_for(helper_key).not_nil!
      root.revision.bytes.size.should eq(40)
      helper.revision.bytes.size.should eq(53)
      String.new(root.revision.bytes).should eq("require \"./lib/increment\"\nincrement(41)\n")
      String.new(helper.revision.bytes).should eq("def increment(value : Int32) : Int32\n  value + 1\nend\n")

      inventory = AdamasV2::ProjectFunctionInventory.build(origins)
      inventory.candidates.map(&.name).should eq(["increment"])
      candidate = inventory.lookup_top_level_free_function("increment")
      candidate.should be_a(AdamasV2::ProjectFunctionUnique)
      unique = candidate.as(AdamasV2::ProjectFunctionUnique).candidate
      unique.origin.same?(helper).should be_true

      call = project_native_call_node(root, "increment")
      resolved = AdamasV2::ProjectCallResolver.new(origins, inventory, root).resolve("increment", 1, call.span)
      inventory.resolve(resolved.reference).origin.same?(helper).should be_true
      resolved.parameter_types.should eq([AdamasV2::ScalarValueType::Int32])
      resolved.result_type.should eq(AdamasV2::ScalarValueType::Int32)
    ensure
      workspace.remove
    end
  end

  it "orders cross-unit declarations deterministically and binds one exact scalar signature" do
    workspace = ProjectNativeCompilerWorkspace.new("increment")
    begin
      parsed = project_native_parse(workspace)
      origins = project_native_seal(parsed)
      inventory = AdamasV2::ProjectFunctionInventory.build(origins)
      reversed = project_native_seal(project_native_reverse_hashes(parsed))
      reversed_inventory = AdamasV2::ProjectFunctionInventory.build(reversed)

      inventory.candidates.map(&.name).should eq(["increment", "scale"])
      reversed_inventory.candidates.map(&.name).should eq(["increment", "scale"])
      inventory.candidates.map { |candidate| candidate.reference.slot }.should eq([0_i64, 1_i64])
      inventory.candidates.first.origin.unit_key.uri.should end_with("helper.cr")
      inventory.candidates.first.parameter_types.should eq([AdamasV2::ScalarValueType::Int32])
      inventory.candidates.first.result_type.should eq(AdamasV2::ScalarValueType::Int32)
      candidate = inventory.candidates.first
      candidate.name_span.validate_for!(candidate.origin.revision)
      project_native_text(candidate.origin.revision, candidate.name_span).should eq("increment")
      signature = candidate.signature_fact.not_nil!
      origins.resolve(signature.syntax_ref).node.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionSignature)
      signature.span.validate_for!(candidate.origin.revision)
      signature.ordered_child_refs.size.should eq(2)
      signature.ordered_child_spans.size.should eq(2)
      parameter = signature.parameters.first
      origins.resolve(parameter.syntax_ref).node.kind.should eq(AdamasV2::SyntaxNodeKind::Parameter)
      parameter.span.validate_for!(candidate.origin.revision)
      parameter.name.should eq("value")
      parameter.name_span.not_nil!.validate_for!(candidate.origin.revision)
      project_native_text(candidate.origin.revision, parameter.name_span.not_nil!).should eq("value")
      type_ref = parameter.type_ref.not_nil!
      origins.resolve(type_ref).node.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      parameter.type_span.not_nil!.validate_for!(candidate.origin.revision)
      project_native_text(candidate.origin.revision, parameter.type_span.not_nil!).should eq("Int32")
      parameter_children = parameter.child_refs
      parameter_children.clear
      parameter.child_refs.size.should eq(1)
      parameter_child_spans = parameter.child_spans
      parameter_child_spans.clear
      parameter.child_spans.size.should eq(1)
      result_ref = signature.result_type_ref.not_nil!
      origins.resolve(result_ref).node.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      signature.result_type_span.not_nil!.validate_for!(candidate.origin.revision)
      project_native_text(candidate.origin.revision, signature.result_type_span.not_nil!).should eq("Int32")

      root = origins.origin_for(parsed.sources.root).not_nil!
      call = project_native_call_node(root, "increment")
      resolver = AdamasV2::ProjectCallResolver.new(origins, inventory, root)
      resolved = resolver.resolve("increment", 1, call.span)
      resolved.reference.should eq(inventory.candidates.first.reference)
      resolved.parameter_types.should eq([AdamasV2::ScalarValueType::Int32])
      resolved.result_type.should eq(AdamasV2::ScalarValueType::Int32)
      inventory.resolve(resolved.reference).origin.unit_key.uri.should end_with("helper.cr")

      candidates = inventory.candidates
      candidates.clear
      inventory.candidates.size.should eq(2)
      named_candidates = inventory.candidates_named("increment")
      named_candidates.clear
      inventory.candidates_named("increment").size.should eq(1)
      signature_parameters = signature.parameters
      signature_parameters.clear
      signature.parameters.size.should eq(1)
      signature_children = signature.ordered_child_refs
      signature_children.clear
      signature.ordered_child_refs.size.should eq(2)
      parameter_types = inventory.candidates.first.parameter_types
      parameter_types.clear
      inventory.candidates.first.parameter_types.should eq([AdamasV2::ScalarValueType::Int32])

      expect_raises(AdamasV2::FunctionRef::OwnerMismatchError) do
        inventory.resolve(AdamasV2::FunctionRef.new(AdamasV2::FunctionProgramOwner.issue, 0_i64))
      end
      {-1_i64, inventory.candidates.size.to_i64, Int64::MAX}.each do |slot|
        expect_raises(AdamasV2::FunctionRef::InvalidIndexError) do
          inventory.resolve(AdamasV2::FunctionRef.new(inventory.owner, slot))
        end
      end
    ensure
      workspace.remove
    end
  end

  it "keeps ambiguity, unsupported signatures, and domain absence explicit" do
    duplicate_workspace = ProjectNativeCompilerWorkspace.new("duplicates")
    begin
      parsed = project_native_parse(duplicate_workspace)
      origins = project_native_seal(parsed)
      inventory = AdamasV2::ProjectFunctionInventory.build(origins)
      lookup = inventory.lookup_top_level_free_function("step")
      lookup.should be_a(AdamasV2::ProjectFunctionMultiple)
      multiple = lookup.as(AdamasV2::ProjectFunctionMultiple)
      multiple.candidates.map(&.parameter_count).should eq([1, 2, 1])
      multiple_candidates = multiple.candidates
      multiple_candidates.clear
      multiple.candidates.map(&.parameter_count).should eq([1, 2, 1])
      multiple.candidates[0].signature_fact.not_nil!.parameters.first.scalar_type.should eq(AdamasV2::ScalarValueType::Int32)
      first_signature = multiple.candidates[0].signature_fact.not_nil!
      first_parameter = first_signature.parameters.first
      first_parameter.type_ref.not_nil!.unit_key.should eq(multiple.candidates[0].origin.unit_key)
      first_parameter.type_span.not_nil!.validate_for!(multiple.candidates[0].origin.revision)
      multiple.candidates[0].origin.unit_key.uri.should end_with("first.cr")
      multiple.candidates[2].origin.unit_key.uri.should end_with("third.cr")
      inventory.lookup_top_level_free_function("not_captured").should be_a(
        AdamasV2::ProjectFunctionAbsentWithinCapturedTopLevelFreeFunctions
      )
      inventory.lookup_crystal_global("not_captured").should be_a(AdamasV2::ProjectFunctionUnknown)

      root = origins.origin_for(parsed.sources.root).not_nil!
      call = project_native_call_node(root, "step")
      resolver = AdamasV2::ProjectCallResolver.new(origins, inventory, root)
      error = expect_raises(AdamasV2::ProjectCallResolutionError) { resolver.resolve("step", 1, call.span) }
      error.failure_kind.should eq(AdamasV2::ProjectCallResolutionFailureKind::MultipleCandidates)
      project_native_span(error).validate_for!(root.revision)
    ensure
      duplicate_workspace.remove
    end

    unsupported_workspace = ProjectNativeCompilerWorkspace.new("unsupported")
    begin
      parsed = project_native_parse(unsupported_workspace)
      origins = project_native_seal(parsed)
      inventory = AdamasV2::ProjectFunctionInventory.build(origins)
      candidate = inventory.candidates.first
      candidate.supported?.should be_false
      candidate.unsupported_reason.should_not be_nil
      signature = candidate.signature_fact.not_nil!
      signature.parameters.size.should eq(1)
      signature.parameters.first.scalar_type.should be_nil
      signature.parameters.first.type_span.not_nil!.validate_for!(candidate.origin.revision)
      project_native_text(candidate.origin.revision, signature.parameters.first.type_span.not_nil!).should eq("String")
      signature.result_type_span.not_nil!.validate_for!(candidate.origin.revision)
      project_native_text(candidate.origin.revision, signature.result_type_span.not_nil!).should eq("Int32")

      root = origins.origin_for(parsed.sources.root).not_nil!
      call = project_native_call_node(root, "text_length")
      resolver = AdamasV2::ProjectCallResolver.new(origins, inventory, root)
      error = expect_raises(AdamasV2::ProjectCallResolutionError) { resolver.resolve("text_length", 1, call.span) }
      error.failure_kind.should eq(AdamasV2::ProjectCallResolutionFailureKind::UnsupportedSignature)
      project_native_span(error).validate_for!(root.revision)
    ensure
      unsupported_workspace.remove
    end
  end

  it "parses a nullable tuple result but refuses it at the project scalar signature boundary" do
    workspace = ProjectNativeCompilerWorkspace.new("unsupported")
    begin
      File.write(
        workspace.absolute("helper.cr"),
        "def tuple_result(value : Int32) : {Int32, String}?\n  nil\nend\n"
      )
      File.write(
        workspace.absolute("root.cr"),
        "require \"./helper\"\ntuple_result(1)\n"
      )

      parsed = project_native_parse(workspace)
      parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      parsed.parses.each do |key, result|
        result.status.should eq(AdamasV2::ParseStatus::Complete), "#{key.uri}: #{result.issue.try(&.message)}"
      end

      origins = project_native_seal(parsed)
      inventory = AdamasV2::ProjectFunctionInventory.build(origins)
      candidate = inventory.lookup_top_level_free_function("tuple_result").as(
        AdamasV2::ProjectFunctionUnique
      ).candidate
      candidate.supported?.should be_false
      candidate.unsupported_reason.should eq("function result signature is outside the supported scalar types")
      candidate.origin.unit_key.uri.should end_with("helper.cr")
      signature = candidate.signature_fact.not_nil!
      signature.result_scalar_type.should be_nil
      result_span = signature.result_type_span.not_nil!
      result_span.validate_for!(candidate.origin.revision)
      project_native_text(candidate.origin.revision, result_span).should eq("{Int32, String}?")

      root = origins.origin_for(parsed.sources.root).not_nil!
      call = project_native_call_node(root, "tuple_result")
      resolver = AdamasV2::ProjectCallResolver.new(origins, inventory, root)
      error = expect_raises(AdamasV2::ProjectCallResolutionError) do
        resolver.resolve("tuple_result", 1, call.span)
      end
      error.failure_kind.should eq(AdamasV2::ProjectCallResolutionFailureKind::UnsupportedSignature)
      error.diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      error.message.should eq("function result signature is outside the supported scalar types")
      project_native_text(root.revision, project_native_span(error)).should eq("tuple_result(1)")
    ensure
      workspace.remove
    end
  end

  it "seals the validated graph without requiring nominal registration" do
    workspace = ProjectNativeCompilerWorkspace.new("nominal-conflict")
    begin
      parsed = project_native_parse(workspace)
      AdamasV2::ProjectNominalIndexBuilder.build(parsed, project_native_budget).should be_a(AdamasV2::ProjectNominalRejected)

      origins = project_native_seal(parsed)
      inventory = AdamasV2::ProjectFunctionInventory.build(origins)
      inventory.candidates.map(&.name).should eq(["root_entry", "helper_entry"])
      inventory.candidates.map { |candidate| candidate.origin.unit_key.uri }.should eq([
        parsed.sources.root.uri,
        parsed.sources.units.keys.find { |key| key.uri.ends_with?("child.cr") }.not_nil!.uri,
      ])
    ensure
      workspace.remove
    end
  end

  it "rejects foreign same-tree seals and qualifies missing and wrong-arity diagnostics to the caller" do
    workspace = ProjectNativeCompilerWorkspace.new("increment")
    begin
      parsed = project_native_parse(workspace)
      origins = project_native_seal(parsed)
      foreign_seal = project_native_seal(parsed)
      inventory = AdamasV2::ProjectFunctionInventory.build(origins)
      root = origins.origin_for(parsed.sources.root).not_nil!
      foreign_root = foreign_seal.origin_for(parsed.sources.root).not_nil!

      expect_raises(ArgumentError) do
        AdamasV2::ProjectCallResolver.new(origins, inventory, foreign_root)
      end
      foreign_inventory = AdamasV2::ProjectFunctionInventory.build(foreign_seal)
      expect_raises(ArgumentError) do
        AdamasV2::ProjectCallResolver.new(foreign_seal, inventory, foreign_root)
      end
      expect_raises(ArgumentError) do
        AdamasV2::ProjectCallResolver.new(origins, foreign_inventory, root)
      end

      call = project_native_call_node(root, "increment")
      resolver = AdamasV2::ProjectCallResolver.new(origins, inventory, root)
      wrong_arity = expect_raises(AdamasV2::ProjectCallResolutionError) do
        resolver.resolve("increment", 0, call.span)
      end
      wrong_arity.failure_kind.should eq(AdamasV2::ProjectCallResolutionFailureKind::WrongArity)
      span = project_native_span(wrong_arity)
      span.validate_for!(root.revision)
      span.start_byte.should eq(call.span.start_byte)
      span.end_byte.should eq(call.span.end_byte)

      missing = expect_raises(AdamasV2::ProjectCallResolutionError) do
        resolver.resolve("missing", 0, call.span)
      end
      missing.failure_kind.should eq(AdamasV2::ProjectCallResolutionFailureKind::MissingCapturedFunction)
      project_native_span(missing).validate_for!(root.revision)

      helper = origins.origin_for(parsed.sources.units.keys.find { |key| key.uri.ends_with?("helper.cr") }.not_nil!).not_nil!
      helper_span = helper.tree.resolve(helper.tree.root).span
      expect_raises(ArgumentError) { resolver.resolve("increment", 1, helper_span) }
    ensure
      workspace.remove
    end
  end
end

describe AdamasV2::ProjectScalarProgramLowerer do
  it "rejects a source-origin subclass before calling its virtual getters" do
    workspace = ProjectNativeCompilerWorkspace.new("two-unit-increment")
    begin
      ready = project_native_ready_program(workspace)
      subclassed_root = ProjectNativeSourceOriginSubclass.new(ready[:root])

      direct_result = AdamasV2::ProjectScalarProgram.lower(
        ready[:origins],
        ready[:inventory],
        subclassed_root
      )
      direct_result.success?.should be_false
      direct_result.unavailable.not_nil!.caller_origin.same?(ready[:root]).should be_true
      subclassed_root.tree_getter_called?.should be_false

      expect_raises(ArgumentError) do
        AdamasV2::ProjectScalarProgramLowerer.new(
          ready[:origins],
          ready[:inventory],
          subclassed_root
        )
      end
      subclassed_root.tree_getter_called?.should be_false
    ensure
      workspace.remove
    end
  end

  it "rejects a budget subclass before invoking its virtual accounting method" do
    workspace = ProjectNativeCompilerWorkspace.new("two-unit-increment")
    begin
      parsed = project_native_parse(workspace, "main.cr")
      origins = project_native_seal(parsed)
      inventory = AdamasV2::ProjectFunctionInventory.build(origins)
      root = origins.root_origin

      direct_budget = ProjectNativeBudgetSubclass.new
      direct = AdamasV2::ProjectScalarProgram.lower(
        origins,
        inventory,
        root,
        direct_budget
      )
      direct.success?.should be_false
      direct.unavailable.not_nil!.reason.should eq(AdamasV2::ProjectScalarProgramUnavailableReason::ProjectLoweringUnavailable)
      direct.unavailable.not_nil!.diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidScalarTree)
      direct_budget.consume_calls.should eq(0)

      facade_budget = ProjectNativeBudgetSubclass.new
      facade = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, root).lower(facade_budget)
      facade.success?.should be_false
      facade.unavailable.not_nil!.reason.should eq(AdamasV2::ProjectScalarProgramUnavailableReason::ProjectLoweringUnavailable)
      facade.unavailable.not_nil!.diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidScalarTree)
      facade_budget.consume_calls.should eq(0)
    ensure
      workspace.remove
    end
  end

  it "publishes a lower-only program for the exact two-unit increment source pair" do
    workspace = ProjectNativeCompilerWorkspace.new("two-unit-increment")
    begin
      parsed = project_native_parse(workspace, "main.cr")
      parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      parsed.sources.units.size.should eq(2)
      origins = project_native_seal(parsed)
      root = origins.origin_for(parsed.sources.root).not_nil!
      helper_key = parsed.sources.units.keys.find { |key| key.uri.ends_with?("lib/increment.cr") }.not_nil!
      helper = origins.origin_for(helper_key).not_nil!
      root.revision.bytes.size.should eq(40)
      helper.revision.bytes.size.should eq(53)
      String.new(root.revision.bytes).should eq("require \"./lib/increment\"\nincrement(41)\n")
      String.new(helper.revision.bytes).should eq("def increment(value : Int32) : Int32\n  value + 1\nend\n")

      inventory = AdamasV2::ProjectFunctionInventory.build(origins)
      candidate = inventory.lookup_top_level_free_function("increment").as(AdamasV2::ProjectFunctionUnique).candidate
      resolved = AdamasV2::ProjectCallResolver.new(origins, inventory, root).resolve(
        "increment",
        1,
        project_native_call_node(root, "increment").span
      )
      resolved.reference.should eq(candidate.reference)
      inventory.resolve(resolved.reference).origin.same?(helper).should be_true

      result = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, root).lower
      result.success?.should be_true
      program = result.program.not_nil!
      program.source_origins.same?(origins).should be_true
      program.root_origin.same?(root).should be_true
      program.main.result_type.should eq(AdamasV2::ScalarValueType::Int32)
      program.reachable_bodies.size.should eq(1)
      program.resolve(candidate.reference).origin.same?(helper).should be_true
    ensure
      workspace.remove
    end
  end

  it "keeps wrapping addition outside scalar project lowering after frontend admission" do
    workspace = ProjectNativeCompilerWorkspace.new("two-unit-increment")
    begin
      File.write(
        workspace.absolute("lib/increment.cr"),
        "def increment(value : Int32) : Int32\n  value &+ 1\nend\n"
      )
      parsed = project_native_parse(workspace, "main.cr")
      parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      origins = project_native_seal(parsed)
      helper_key = parsed.sources.units.keys.find { |key| key.uri.ends_with?("lib/increment.cr") }.not_nil!
      helper = origins.origin_for(helper_key).not_nil!
      inventory = AdamasV2::ProjectFunctionInventory.build(origins)

      result = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, origins.root_origin).lower
      result.success?.should be_false
      unavailable = result.unavailable.not_nil!
      unavailable.reason.should eq(AdamasV2::ProjectScalarProgramUnavailableReason::ProjectLoweringUnavailable)
      unavailable.caller_origin.same?(helper).should be_true
      unavailable.diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      unavailable.diagnostic.message.should eq("call form is outside the scalar slice")
      range = unavailable.diagnostic.range.as(AdamasV2::SourceSpan)
      range.validate_for!(helper.revision)
      project_native_text(helper.revision, range).should eq("value &+ 1")
    ensure
      workspace.remove
    end
  end
end

describe AdamasV2::ProjectScalarProgramLowerer do
  it "preserves root and helper caller origins and exact missing or wrong-arity call failures" do
    root_cases = {
      {"missing(41)", AdamasV2::ProjectCallResolutionFailureKind::MissingCapturedFunction, "missing(41)"},
      {"increment()", AdamasV2::ProjectCallResolutionFailureKind::WrongArity, "increment()"},
    }
    root_cases.each_with_index do |entry, index|
      workspace = ProjectNativeCompilerWorkspace.new("two-unit-increment")
      begin
        File.write(workspace.absolute("main.cr"), "require \"./lib/increment\"\n#{entry[0]}\n")
        parsed = project_native_parse(workspace, "main.cr")
        origins = project_native_seal(parsed)
        root = origins.root_origin
        inventory = AdamasV2::ProjectFunctionInventory.build(origins)
        result = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, root).lower
        result.success?.should be_false
        unavailable = result.unavailable.not_nil!
        unavailable.reason.should eq(AdamasV2::ProjectScalarProgramUnavailableReason::ProjectLoweringUnavailable)
        unavailable.caller_origin.same?(root).should be_true
        unavailable.call_failure_kind.should eq(entry[1])
        range = unavailable.diagnostic.range.as(AdamasV2::SourceSpan)
        range.validate_for!(root.revision)
        project_native_text(root.revision, range).should eq(entry[2])
      ensure
        workspace.remove
      end
    end

    helper_cases = {
      {"missing(value)", AdamasV2::ProjectCallResolutionFailureKind::MissingCapturedFunction, "missing(value)"},
      {"increment()", AdamasV2::ProjectCallResolutionFailureKind::WrongArity, "increment()"},
    }
    helper_cases.each do |entry|
      workspace = ProjectNativeCompilerWorkspace.new("two-unit-increment")
      begin
        File.write(
          workspace.absolute("lib/increment.cr"),
          "def increment(value : Int32) : Int32\n  #{entry[0]}\nend\n"
        )
        parsed = project_native_parse(workspace, "main.cr")
        origins = project_native_seal(parsed)
        helper_key = parsed.sources.units.keys.find { |key| key.uri.ends_with?("lib/increment.cr") }.not_nil!
        helper = origins.origin_for(helper_key).not_nil!
        inventory = AdamasV2::ProjectFunctionInventory.build(origins)
        result = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, origins.root_origin).lower
        result.success?.should be_false
        unavailable = result.unavailable.not_nil!
        unavailable.caller_origin.same?(helper).should be_true
        unavailable.call_failure_kind.should eq(entry[1])
        range = unavailable.diagnostic.range.as(AdamasV2::SourceSpan)
        range.validate_for!(helper.revision)
        project_native_text(helper.revision, range).should eq(entry[2])
      ensure
        workspace.remove
      end
    end
  end

  it "eagerly refuses unreachable duplicate and unsupported declarations" do
    duplicate_workspace = ProjectNativeCompilerWorkspace.new("duplicates")
    begin
      File.write(
        duplicate_workspace.absolute("root.cr"),
        "require \"./first\"\nrequire \"./second\"\nrequire \"./third\"\n41\n"
      )
      parsed = project_native_parse(duplicate_workspace)
      origins = project_native_seal(parsed)
      inventory = AdamasV2::ProjectFunctionInventory.build(origins)
      inventory.lookup_top_level_free_function("step").should be_a(AdamasV2::ProjectFunctionMultiple)
      result = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, origins.root_origin).lower
      result.success?.should be_false
      result.unavailable.not_nil!.diagnostic.message.should contain("duplicate")
    ensure
      duplicate_workspace.remove
    end

    unsupported_workspace = ProjectNativeCompilerWorkspace.new("unsupported")
    begin
      File.write(unsupported_workspace.absolute("root.cr"), "require \"./helper\"\n41\n")
      parsed = project_native_parse(unsupported_workspace)
      origins = project_native_seal(parsed)
      inventory = AdamasV2::ProjectFunctionInventory.build(origins)
      result = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, origins.root_origin).lower
      result.success?.should be_false
      unavailable = result.unavailable.not_nil!
      unavailable.call_failure_kind.should be_nil
      unavailable.caller_origin.unit_key.uri.should end_with("helper.cr")
      unavailable.diagnostic.message.should contain("explicit supported scalar signature")
    ensure
      unsupported_workspace.remove
    end
  end

  it "keeps sparse inventory slots and deduplicates repeated, self, and mutual reaches" do
    sparse_workspace = ProjectNativeCompilerWorkspace.new("increment")
    begin
      ready = project_native_ready_program(sparse_workspace, "root.cr")
      program = ready[:program]
      inventory = ready[:inventory]
      program.reachable_bodies.size.should eq(1)
      scale = inventory.lookup_top_level_free_function("scale").as(AdamasV2::ProjectFunctionUnique).candidate
      scale.reference.slot.should eq(1)
      expect_raises(ArgumentError) { program.resolve(scale.reference) }
      copy = program.reachable_bodies
      copy.clear
      program.reachable_bodies.size.should eq(1)
    ensure
      sparse_workspace.remove
    end

    later_sparse_workspace = ProjectNativeCompilerWorkspace.new("sparse-later")
    begin
      ready = project_native_ready_program(later_sparse_workspace, "main.cr")
      inventory = ready[:inventory]
      program = ready[:program]
      unused = inventory.lookup_top_level_free_function("unused").as(AdamasV2::ProjectFunctionUnique).candidate
      selected = inventory.lookup_top_level_free_function("selected").as(AdamasV2::ProjectFunctionUnique).candidate
      unused.reference.slot.should eq(0_i64)
      selected.reference.slot.should eq(1_i64)
      program.reachable_bodies.size.should eq(1)
      program.resolve(selected.reference).candidate.same?(selected).should be_true
      expect_raises(ArgumentError) { program.resolve(unused.reference) }
    ensure
      later_sparse_workspace.remove
    end

    recursive_workspace = ProjectNativeCompilerWorkspace.new("recursive")
    begin
      ready = project_native_ready_program(recursive_workspace, "root.cr")
      program = ready[:program]
      program.reachable_bodies.size.should eq(3)
      {"repeat", "left", "right"}.each do |name|
        candidate = ready[:inventory].lookup_top_level_free_function(name).as(AdamasV2::ProjectFunctionUnique).candidate
        program.resolve(candidate.reference).candidate.same?(candidate).should be_true
      end
      body_copy = program.reachable_bodies
      body_copy.clear
      program.reachable_bodies.size.should eq(3)
    ensure
      recursive_workspace.remove
    end
  end

  it "issues only from the exact sealed root and matching inventory" do
    workspace = ProjectNativeCompilerWorkspace.new("two-unit-increment")
    begin
      ready = project_native_ready_program(workspace)
      foreign_origins = project_native_seal(ready[:parsed])
      foreign_root = foreign_origins.root_origin
      foreign_root.revision.same?(ready[:root].revision).should be_true
      # Sealing the same parsed snapshot preserves the captured SyntaxTree;
      # the seal owner, not the ArenaId, distinguishes these origins.
      foreign_root.tree.arena_id.same?(ready[:root].tree.arena_id).should be_true

      foreign_root_result = AdamasV2::ProjectScalarProgram.lower(
        ready[:origins],
        ready[:inventory],
        foreign_root
      )
      foreign_root_result.success?.should be_false
      foreign_root_error = foreign_root_result.unavailable.not_nil!
      foreign_root_error.caller_origin.same?(ready[:root]).should be_true
      foreign_root_error.diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidScalarTree)

      foreign_inventory = AdamasV2::ProjectFunctionInventory.build(foreign_origins)
      foreign_inventory_result = AdamasV2::ProjectScalarProgram.lower(
        ready[:origins],
        foreign_inventory,
        ready[:root]
      )
      foreign_inventory_result.success?.should be_false
      foreign_inventory_result.unavailable.not_nil!.caller_origin.same?(ready[:root]).should be_true

      reparsed = project_native_reparse(ready[:parsed])
      reparsed_origins = project_native_seal(reparsed)
      reparsed_root = reparsed_origins.root_origin
      reparsed_root.revision.same?(ready[:root].revision).should be_true
      reparsed_root.tree.arena_id.same?(ready[:root].tree.arena_id).should be_false
      reparsed_inventory = AdamasV2::ProjectFunctionInventory.build(reparsed_origins)

      foreign_arena_root_result = AdamasV2::ProjectScalarProgram.lower(
        ready[:origins],
        ready[:inventory],
        reparsed_root
      )
      foreign_arena_root_result.success?.should be_false
      foreign_arena_root_result.unavailable.not_nil!.caller_origin.same?(ready[:root]).should be_true

      foreign_arena_inventory_result = AdamasV2::ProjectScalarProgram.lower(
        ready[:origins],
        reparsed_inventory,
        ready[:root]
      )
      foreign_arena_inventory_result.success?.should be_false
      foreign_arena_inventory_result.unavailable.not_nil!.caller_origin.same?(ready[:root]).should be_true

      foreign_call_node = project_native_call_node(reparsed_root, "increment")
      foreign_main = project_native_tree_with_foreign_function_call_ref(ready[:program].main, foreign_call_node.ref)
      expect_raises(ArgumentError) do
        AdamasV2::ProjectScalarProgramValidator.validate!(
          ready[:origins],
          ready[:inventory],
          ready[:root],
          foreign_main,
          ready[:program].root_statement_refs,
          ready[:program].reachable_bodies,
          AdamasV2::ScalarCompileBudget.new
        )
      end

      increment = ready[:inventory].lookup_top_level_free_function("increment").as(AdamasV2::ProjectFunctionUnique).candidate
      body = ready[:program].resolve(increment.reference)
      helper = body.origin
      reparsed_helper = reparsed_origins.origin_for(helper.unit_key).not_nil!
      reparsed_helper.revision.same?(helper.revision).should be_true
      reparsed_helper.tree.arena_id.same?(helper.tree.arena_id).should be_false
      foreign_parameter_node = reparsed_helper.tree.nodes.find(&.kind.parameter?).not_nil!
      original_parameter = body.parameters.first
      foreign_parameter = AdamasV2::ScalarParameter.new(
        original_parameter.name,
        original_parameter.value_type,
        original_parameter.name_span,
        foreign_parameter_node.ref
      )
      forged_body = AdamasV2::ProjectScalarFunctionBody.issue(
        increment,
        helper,
        body.source_body_ref,
        body.tree,
        [foreign_parameter]
      )
      forged_bodies = ready[:program].reachable_bodies
      forged_bodies[increment.reference] = forged_body
      expect_raises(ArgumentError) do
        AdamasV2::ProjectScalarProgramValidator.validate!(
          ready[:origins],
          ready[:inventory],
          ready[:root],
          ready[:program].main,
          ready[:program].root_statement_refs,
          forged_bodies,
          AdamasV2::ScalarCompileBudget.new
        )
      end
    ensure
      workspace.remove
    end
  end

  it "preserves parser precedence through the source-only issuance path" do
    workspace = ProjectNativeCompilerWorkspace.new("increment")
    begin
      File.write(workspace.absolute("root.cr"), "1 + 2 * 3\n")
      parsed = project_native_parse(workspace, "root.cr")
      origins = project_native_seal(parsed)
      inventory = AdamasV2::ProjectFunctionInventory.build(origins)
      program = AdamasV2::ProjectScalarProgram.lower(origins, inventory, origins.root_origin).program.not_nil!

      sequence = program.main.resolve(program.main.root)
      sequence.kind.should eq(AdamasV2::ScalarNodeKind::Sequence)
      expression = program.main.resolve(sequence.children.first)
      expression.kind.should eq(AdamasV2::ScalarNodeKind::AddChecked)
      right = program.main.resolve(expression.children.last)
      right.kind.should eq(AdamasV2::ScalarNodeKind::MultiplyChecked)
    ensure
      workspace.remove
    end
  end

  it "rejects nominal declarations and dependency effects before issuing a program" do
    nominal_workspace = ProjectNativeCompilerWorkspace.new("nominal-conflict")
    begin
      parsed = project_native_parse(nominal_workspace)
      origins = project_native_seal(parsed)
      inventory = AdamasV2::ProjectFunctionInventory.build(origins)
      inventory.candidate_count.should eq(2)
      result = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, origins.root_origin).lower
      result.success?.should be_false
      unavailable = result.unavailable.not_nil!
      unavailable.diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      unavailable.caller_origin.unit_key.uri.should end_with("child.cr")
      project_native_text(
        unavailable.caller_origin.revision,
        unavailable.diagnostic.range.as(AdamasV2::SourceSpan)
      ).should contain("struct SharedName")
    ensure
      nominal_workspace.remove
    end

    initializer_workspace = ProjectNativeCompilerWorkspace.new("two-unit-increment")
    begin
      File.write(initializer_workspace.absolute("main.cr"), "require \"./lib/increment\"\n41\n")
      File.write(
        initializer_workspace.absolute("lib/increment.cr"),
        "initialized = 1\ndef increment(value : Int32) : Int32\n  value + 1\nend\n"
      )
      parsed = project_native_parse(initializer_workspace, "main.cr")
      origins = project_native_seal(parsed)
      inventory = AdamasV2::ProjectFunctionInventory.build(origins)
      root = origins.root_origin
      result = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, root).lower
      result.success?.should be_false
      unavailable = result.unavailable.not_nil!
      unavailable.diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      unavailable.caller_origin.unit_key.uri.should end_with("increment.cr")
      project_native_text(
        unavailable.caller_origin.revision,
        unavailable.diagnostic.range.as(AdamasV2::SourceSpan)
      ).should contain("initialized = 1")
    ensure
      initializer_workspace.remove
    end
  end

  it "lowers a declaration-only local require cycle without claiming runtime cycle semantics" do
    workspace = ProjectNativeCompilerWorkspace.new("declaration-cycle")
    begin
      parsed = project_native_parse(workspace, "main.cr")
      parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      parsed.sources.local_requires.size.should eq(3)
      parsed.sources.local_requires.each do |edge|
        edge.resolution.should eq(AdamasV2::LocalRequireResolution::Resolved)
      end

      origins = project_native_seal(parsed)
      inventory = AdamasV2::ProjectFunctionInventory.build(origins)
      inventory.candidates.map(&.name).should eq(["from_a", "from_b"])
      result = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, origins.root_origin).lower
      result.success?.should be_true
      program = result.program.not_nil!
      program.main.result_type.should eq(AdamasV2::ScalarValueType::Int32)
      program.reachable_bodies.size.should eq(0)
    ensure
      workspace.remove
    end
  end

  it "keeps one aggregate budget across project graph and scalar publication work" do
    workspace = ProjectNativeCompilerWorkspace.new("two-unit-increment")
    begin
      parsed = project_native_parse(workspace, "main.cr")
      origins = project_native_seal(parsed)
      inventory = AdamasV2::ProjectFunctionInventory.build(origins)
      root = origins.root_origin
      budget = AdamasV2::ScalarCompileBudget.new
      budget.consume!(root.tree.resolve(root.tree.root).span, AdamasV2::ScalarCompileBudget::MAX_ITEMS - 1)
      result = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, root).lower(budget)
      result.success?.should be_false
      unavailable = result.unavailable.not_nil!
      unavailable.diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::BudgetExceeded)
      unavailable.caller_origin.same?(root).should be_true
      unavailable.diagnostic.range.as(AdamasV2::SourceSpan).validate_for!(root.revision)

      calibrated = AdamasV2::ScalarCompileBudget.new
      calibration = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, root).lower(calibrated)
      calibration.success?.should be_true
      measured_work = calibrated.used
      measured_work.should be > 0
      measured_work.should be < AdamasV2::ScalarCompileBudget::MAX_ITEMS

      exact_budget = AdamasV2::ScalarCompileBudget.new
      exact_budget.consume!(
        root.tree.resolve(root.tree.root).span,
        AdamasV2::ScalarCompileBudget::MAX_ITEMS - measured_work
      )
      exact = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, root).lower(exact_budget)
      exact.success?.should be_true
      exact_budget.used.should eq(AdamasV2::ScalarCompileBudget::MAX_ITEMS)

      one_short_budget = AdamasV2::ScalarCompileBudget.new
      one_short_budget.consume!(
        root.tree.resolve(root.tree.root).span,
        AdamasV2::ScalarCompileBudget::MAX_ITEMS - measured_work + 1
      )
      one_short = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, root).lower(one_short_budget)
      one_short.success?.should be_false
      one_short.unavailable.not_nil!.diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::BudgetExceeded)
      one_short.unavailable.not_nil!.caller_origin.same?(root).should be_true
      one_short.unavailable.not_nil!.diagnostic.range.as(AdamasV2::SourceSpan).validate_for!(root.revision)
    ensure
      workspace.remove
    end
  end
end

describe AdamasV2::ProjectScalarProgramLowerer do
  it "keeps root MethodDef outside the function inventory and refuses it in main" do
    cases = [
      {
        "alone",
        "def plain_add(value)\n  value + 1\nend\n\nplain_add(1)\n",
        [] of String,
      },
      {
        "mixed",
        "def typed_add(value : Int32) : Int32\n  value + 1\nend\n\ndef plain_add(value)\n  value + 1\nend\n\nplain_add(1)\n",
        ["typed_add"],
      },
    ]

    cases.each do |label, source, expected_function_names|
      workspace = ProjectNativeCompilerWorkspace.new("increment")
      begin
        File.write(workspace.absolute("root.cr"), source)
        parsed = project_native_parse(workspace)
        parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
        origins = project_native_seal(parsed)
        root = origins.root_origin
        inventory = AdamasV2::ProjectFunctionInventory.build(origins)
        inventory.candidates.map(&.name).should eq(expected_function_names)
        inventory.lookup_top_level_free_function("plain_add").should be_a(
          AdamasV2::ProjectFunctionAbsentWithinCapturedTopLevelFreeFunctions
        )

        method = root.tree.nodes.find do |node|
          node.kind.method_def? && node.name == "plain_add"
        end.not_nil!
        project_native_top_level_refs(root).includes?(method.ref).should be_true

        result = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, root).lower
        result.success?.should be_false
        unavailable = result.unavailable.not_nil!
        unavailable.call_failure_kind.should be_nil
        diagnostic = unavailable.diagnostic
        diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
        span = diagnostic.range.as(AdamasV2::SourceSpan)
        span.validate_for!(root.revision)
        span.start_byte.should eq(method.span.start_byte)
        span.end_byte.should eq(method.span.end_byte)
        project_native_text(root.revision, span).should contain("def plain_add")
      ensure
        workspace.remove
      end
    end
  end
end

describe AdamasV2::NativeSliceCompiler do
  it "executes the exact captured two-unit increment snapshot" do
    workspace = ProjectNativeCompilerWorkspace.new("two-unit-increment")
    output = workspace.absolute("native-output")
    begin
      parsed = project_native_parse(workspace, "main.cr")
      parsed.sources.units.size.should eq(2)
      root_capture = parsed.sources.units[parsed.sources.root].not_nil!
      helper_capture = parsed.sources.units.values.find do |unit|
        unit.key.uri.ends_with?("lib/increment.cr")
      end.not_nil!
      root_capture.revision.bytes.size.should eq(40)
      helper_capture.revision.bytes.size.should eq(53)
      String.new(root_capture.revision.bytes).should eq("require \"./lib/increment\"\nincrement(41)\n")
      String.new(helper_capture.revision.bytes).should eq("def increment(value : Int32) : Int32\n  value + 1\nend\n")

      origins = project_native_seal(parsed)
      inventory = AdamasV2::ProjectFunctionInventory.build(origins)
      lowered = AdamasV2::ProjectScalarProgramLowerer.new(
        origins,
        inventory,
        origins.root_origin
      ).lower
      lowered.success?.should be_true

      result = AdamasV2::NativeSliceCompiler.new(PROJECT_NATIVE_MANIFEST).compile(
        parsed,
        output,
        PROJECT_NATIVE_TARGET,
        "debug",
        true
      )
      result.success?.should be_true
      {"module.ll", "module.bc", "module.opt.bc", "module.o", "program"}.each do |name|
        File.file?(File.join(output, name)).should be_true
      end
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      status = Process.run(result.executable_path.not_nil!, output: stdout, error: stderr)
      status.success?.should be_true
      stdout.to_s.should eq("VALUE 42\n")
      stderr.to_s.should eq("")
    ensure
      workspace.remove
    end
  end

  it "maps sparse project refs to dense callable symbols and executes nested calls" do
    workspace = ProjectNativeCompilerWorkspace.new("sparse-nested")
    output = workspace.absolute("native-output")
    begin
      ready = project_native_ready_program(workspace, "main.cr")
      inventory = ready[:inventory]
      program = ready[:program]

      ignored = inventory.lookup_top_level_free_function("ignored_first").as(AdamasV2::ProjectFunctionUnique).candidate
      choose = inventory.lookup_top_level_free_function("choose_later").as(AdamasV2::ProjectFunctionUnique).candidate
      finish = inventory.lookup_top_level_free_function("finish").as(AdamasV2::ProjectFunctionUnique).candidate
      [ignored.reference.slot, choose.reference.slot, finish.reference.slot].should eq([0_i64, 1_i64, 2_i64])

      plan = AdamasV2::ProjectScalarEmissionPlan.build(program)
      entries = plan.callable_entries
      entries.map { |entry| entry.reference.as(AdamasV2::FunctionRef).slot }.should eq([1_i64, 2_i64])
      entries.map(&.transport_slot).should eq([0, 1])
      entries.map(&.symbol).should eq(["adamas_project_fn0", "adamas_project_fn1"])

      root_call = program.main.nodes.find do |node|
        node.kind.function_call? && node.name == "choose_later"
      end.not_nil!
      root_entry = plan.resolve(root_call.call_target.not_nil!)
      root_entry.reference.as(AdamasV2::FunctionRef).should eq(choose.reference)
      root_entry.transport_slot.should eq(0)

      choose_body = program.resolve(choose.reference).tree
      nested_call = choose_body.nodes.find do |node|
        node.kind.function_call? && node.name == "finish"
      end.not_nil!
      nested_entry = plan.resolve(nested_call.call_target.not_nil!)
      nested_entry.reference.as(AdamasV2::FunctionRef).should eq(finish.reference)
      nested_entry.transport_slot.should eq(1)

      foreign_reference = AdamasV2::FunctionRef.new(AdamasV2::FunctionProgramOwner.issue, choose.reference.slot)
      expect_raises(ArgumentError) { plan.resolve(AdamasV2::ScalarCallTarget.new(foreign_reference)) }
      expect_raises(ArgumentError) do
        plan.resolve(AdamasV2::ScalarCallTarget.new(AdamasV2::FunctionRef.new(choose.reference.owner, -1_i64)))
      end
      expect_raises(ArgumentError) do
        plan.resolve(AdamasV2::ScalarCallTarget.new(
          AdamasV2::FunctionRef.new(choose.reference.owner, inventory.candidate_count.to_i64)
        ))
      end
      nominal_reference = AdamasV2::NominalStaticMethodRef.issue(
        AdamasV2::NominalStaticMethodTableOwner.issue,
        0_i64
      )
      expect_raises(ArgumentError) { plan.resolve(AdamasV2::ScalarCallTarget.new(nominal_reference)) }

      result = AdamasV2::NativeSliceCompiler.new(PROJECT_NATIVE_MANIFEST).compile(
        ready[:parsed],
        output,
        PROJECT_NATIVE_TARGET,
        "debug",
        true
      )
      result.success?.should be_true
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      status = Process.run(result.executable_path.not_nil!, output: stdout, error: stderr)
      status.success?.should be_true
      stdout.to_s.should eq("VALUE 42\n")
      stderr.to_s.should eq("")
    ensure
      workspace.remove
    end
  end

  it "rejects snapshot subclasses before invoking their virtual getters" do
    workspace = ProjectNativeCompilerWorkspace.new("two-unit-increment")
    output = workspace.absolute("snapshot-subclass-output")
    begin
      parsed = project_native_parse(workspace, "main.cr")
      subclass = ProjectNativeParsedSnapshotSubclass.new(parsed)
      result = AdamasV2::NativeSliceCompiler.new(PROJECT_NATIVE_MANIFEST).compile(
        subclass,
        output,
        PROJECT_NATIVE_TARGET,
        "debug",
        true
      )
      result.success?.should be_false
      result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidScalarTree)
      subclass.virtual_getter_calls.should eq(0)
      project_native_expect_no_artifacts(output)
    ensure
      workspace.remove
    end
  end

  it "rejects unready and foreign parse/source snapshots without staging" do
    workspace = ProjectNativeCompilerWorkspace.new("two-unit-increment")
    foreign_workspace = ProjectNativeCompilerWorkspace.new("two-unit-increment")
    not_ready_output = workspace.absolute("not-ready-output")
    foreign_output = workspace.absolute("foreign-snapshot-output")
    begin
      parsed = project_native_parse(workspace, "main.cr")
      not_ready = AdamasV2::ParsedSourceSnapshot.new(
        parsed.sources,
        parsed.parses,
        parsed.diagnostics,
        AdamasV2::CompileReadiness::NotReady
      )
      not_ready_result = AdamasV2::NativeSliceCompiler.new(PROJECT_NATIVE_MANIFEST).compile(
        not_ready,
        not_ready_output,
        PROJECT_NATIVE_TARGET,
        "debug",
        true
      )
      not_ready_result.success?.should be_false
      not_ready_result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      not_ready_result.diagnostic.not_nil!.message.should contain("not ready")
      project_native_expect_no_artifacts(not_ready_output)

      foreign = project_native_parse(foreign_workspace, "main.cr")
      mixed_snapshot = AdamasV2::ParsedSourceSnapshot.new(
        parsed.sources,
        foreign.parses,
        foreign.diagnostics,
        AdamasV2::CompileReadiness::ReadyForSemanticPhase
      )
      foreign_result = AdamasV2::NativeSliceCompiler.new(PROJECT_NATIVE_MANIFEST).compile(
        mixed_snapshot,
        foreign_output,
        PROJECT_NATIVE_TARGET,
        "debug",
        true
      )
      foreign_result.success?.should be_false
      foreign_result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidScalarTree)
      foreign_result.diagnostic.not_nil!.message.should contain("key sets differ")
      project_native_expect_no_artifacts(foreign_output)
    ensure
      workspace.remove
      foreign_workspace.remove
    end
  end

  it "refuses helper top-level effects with the exact dependency source span" do
    workspace = ProjectNativeCompilerWorkspace.new("two-unit-increment")
    output = workspace.absolute("helper-effect-output")
    begin
      File.write(
        workspace.absolute("lib/increment.cr"),
        "initialized = 1\ndef increment(value : Int32) : Int32\n  value + 1\nend\n"
      )
      parsed = project_native_parse(workspace, "main.cr")
      result = AdamasV2::NativeSliceCompiler.new(PROJECT_NATIVE_MANIFEST).compile(
        parsed,
        output,
        PROJECT_NATIVE_TARGET,
        "debug",
        true
      )
      result.success?.should be_false
      diagnostic = result.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      diagnostic.message.should contain("dependency units may contain only free functions")
      span = diagnostic.range.as(AdamasV2::SourceSpan)
      helper = parsed.sources.units.values.find { |unit| unit.key.uri.ends_with?("lib/increment.cr") }.not_nil!
      span.validate_for!(helper.revision)
      project_native_text(helper.revision, span).should eq("initialized = 1")
      project_native_expect_no_artifacts(output)
    ensure
      workspace.remove
    end
  end

  it "refuses duplicate signatures at the later source-owned declaration" do
    workspace = ProjectNativeCompilerWorkspace.new("duplicates")
    output = workspace.absolute("duplicate-output")
    begin
      parsed = project_native_parse(workspace, "root.cr")
      result = AdamasV2::NativeSliceCompiler.new(PROJECT_NATIVE_MANIFEST).compile(
        parsed,
        output,
        PROJECT_NATIVE_TARGET,
        "debug",
        true
      )
      result.success?.should be_false
      diagnostic = result.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      diagnostic.message.should contain("duplicate top-level free-function names")
      span = diagnostic.range.as(AdamasV2::SourceSpan)
      duplicate = parsed.sources.units.values.find { |unit| unit.key.uri.ends_with?("second.cr") }.not_nil!
      span.validate_for!(duplicate.revision)
      project_native_text(duplicate.revision, span).should start_with("def step(left")
      project_native_expect_no_artifacts(output)
    ensure
      workspace.remove
    end
  end

  it "refuses an unsupported captured signature at its declaration span" do
    workspace = ProjectNativeCompilerWorkspace.new("unsupported")
    output = workspace.absolute("unsupported-signature-output")
    begin
      parsed = project_native_parse(workspace, "root.cr")
      result = AdamasV2::NativeSliceCompiler.new(PROJECT_NATIVE_MANIFEST).compile(
        parsed,
        output,
        PROJECT_NATIVE_TARGET,
        "debug",
        true
      )
      result.success?.should be_false
      diagnostic = result.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      diagnostic.message.should contain("explicit supported scalar signature")
      span = diagnostic.range.as(AdamasV2::SourceSpan)
      helper = parsed.sources.units.values.find { |unit| unit.key.uri.ends_with?("helper.cr") }.not_nil!
      span.validate_for!(helper.revision)
      project_native_text(helper.revision, span).should start_with("def text_length(value : String)")
      project_native_expect_no_artifacts(output)
    ensure
      workspace.remove
    end
  end

  it "cleans staging after a verified llvm-as shim fails on IR input" do
    workspace = ProjectNativeCompilerWorkspace.new("two-unit-increment")
    support_root = workspace.absolute("../tool-support")
    manifest_dir = File.join(support_root, "tools", "native")
    oracle_dir = File.join(support_root, "tools", "oracle")
    manifest_path = File.join(manifest_dir, "toolchain-manifest.json")
    failing_llvm_as = File.join(support_root, "llvm-as-fails-after-version")
    output = workspace.absolute("backend-failure-output")
    begin
      FileUtils.mkdir_p(manifest_dir)
      FileUtils.mkdir_p(oracle_dir)
      File.copy(PROJECT_NATIVE_ORACLE_MANIFEST, File.join(oracle_dir, "oracle-manifest.json"))
      File.write(
        failing_llvm_as,
        "#!/bin/sh\nif [ \"$1\" = \"--version\" ]; then\n  echo 'LLVM version 22.1.8'\n  exit 0\nfi\necho 'injected project llvm-as failure' >&2\nexit 78\n"
      )
      File.chmod(failing_llvm_as, 0o755)

      manifest = JSON.parse(File.read(PROJECT_NATIVE_MANIFEST))
      llvm_as = manifest["tools"]["llvm_as"].as_h
      llvm_as["path"] = JSON::Any.new(failing_llvm_as)
      llvm_as["sha256"] = JSON::Any.new(Digest::SHA256.hexdigest(File.read(failing_llvm_as)))
      File.write(manifest_path, manifest.to_json)

      parsed = project_native_parse(workspace, "main.cr")
      result = AdamasV2::NativeSliceCompiler.new(manifest_path).compile(
        parsed,
        output,
        PROJECT_NATIVE_TARGET,
        "debug",
        true
      )
      result.success?.should be_false
      diagnostic = result.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::BackendFailure)
      diagnostic.message.should contain("injected project llvm-as failure")
      project_native_expect_no_artifacts(output)
    ensure
      workspace.remove
    end
  end
end
