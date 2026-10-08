require "spec"
require "file_utils"
require "../../src/adamas_v2"
require "../../src/adamas_v2/native/project_call_resolver"

private class ProjectNativeCompilerWorkspace
  @@next_id = 0

  getter root : String
  @base : String

  def initialize(fixture : String)
    @@next_id += 1
    @base = File.join(
      Dir.current,
      ".cache/oracle/verification/project-native-b1/preparation/runtime",
      "#{Process.pid}-#{@@next_id}"
    )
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

private def project_native_call_node(origin : AdamasV2::ProjectSourceOrigin, name : String) : AdamasV2::SyntaxNode
  origin.tree.nodes.find { |node| node.kind.call? && node.name == name }.not_nil!
end

private def project_native_span(error : AdamasV2::ProjectCallResolutionError) : AdamasV2::SourceSpan
  error.diagnostic.range.should be_a(AdamasV2::SourceSpan)
  error.diagnostic.range.as(AdamasV2::SourceSpan)
end

private def project_native_text(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : String
  String.new(revision.bytes).byte_slice(span.start_byte.to_i32, (span.end_byte - span.start_byte).to_i32)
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
