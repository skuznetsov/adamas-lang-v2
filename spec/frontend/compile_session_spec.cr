# Focused contract tests for the bounded CompileSession source-capture path.
# This layer stops before semantic lowering or code generation:
#
#   CompileSession.new(source_provider:, unit_parser:, budget:).run(root_path:)
#   SourceProvider#context exposes canonical root/workspace/resolution identity
#   SourceProvider#capture(canonical_absolute_path, ordinal, byte_limit)
#     -> CapturedUnit | typed SourceCaptureFailure
#   SourceProvider#revalidate(captured, byte_limit)
#   SingleUnitParserPort#parse(revision, exact_parse_budget)
# CompileSession verifies capture path/key/revision correspondence and parser
# ParseResult revision/unit ownership before retaining or publishing a parse.
#
# Root depth is 0; every authored require edge, including a duplicate, consumes
# one edge slot; root counts as one unit; aggregate bytes count unique captures.
# These tests do not imply semantic, code-generation, or bootstrap support.

require "spec"
require "file_utils"
require "digest/sha256"
require "../../src/adamas_v2"
require "../support/pinned_crystal_source_workspace"

private class CompileSessionSpecWorkspace
  @@next_id = 0

  getter root : String
  @base : String

  def initialize
    @@next_id += 1
    runtime_root = ENV["TMPDIR"]? || File.join(
      Dir.current,
      ".cache/oracle/verification/compile-session/preparation/runtime"
    )
    @base = File.join(runtime_root, "compile-session-#{Process.pid}-#{@@next_id}")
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

  def read(path : String) : String
    File.read(File.join(@root, path))
  end

  def absolute(path : String) : String
    File.expand_path(path, @root)
  end

  def outside_path(path : String) : String
    File.expand_path(path, @base)
  end

  def sibling_project_path(path : String) : String
    File.join(@base, "project-shadow", path)
  end

  def write_sibling_project(path : String, source : String) : Nil
    absolute_path = sibling_project_path(path)
    FileUtils.mkdir_p(File.dirname(absolute_path))
    File.write(absolute_path, source)
  end

  def write_outside(path : String, source : String) : Nil
    absolute_path = outside_path(path)
    FileUtils.mkdir_p(File.dirname(absolute_path))
    File.write(absolute_path, source)
  end

  def remove : Nil
    FileUtils.rm_rf(@base)
  end
end

# Test-only instrumentation for the bounded SourceProvider port. Its
# methods receive canonical absolute paths, and both capture and revalidation
# are explicitly bounded by max_bytes.
private class RecordingFileSourceProvider < AdamasV2::FileSourceProvider
  getter capture_attempts = [] of NamedTuple(path: String, ordinal: UInt64, limit: Int64)
  getter capture_success_counts = Hash(String, Int32).new(0)
  getter capture_limits = Hash(String, Int64).new
  getter capture_ordinals = Hash(String, Array(UInt64)).new { |hash, key| hash[key] = [] of UInt64 }
  getter revalidation_attempts = [] of NamedTuple(path: String, limit: Int64)
  getter revalidation_results = [] of NamedTuple(path: String, result: AdamasV2::SourceRevalidation)
  @root : String
  @mutate_after_capture = Hash(String, String).new
  @restore_before_revalidation = Hash(String, String).new
  @symlink_after_capture = Hash(String, String).new

  def initialize(root : String)
    @root = root
    super(
      project_root: root,
      workspace_id: "compile-session-spec",
      resolution_root_id: "compile-session-resolution-root"
    )
  end

  def mutate_after_capture(canonical_path : String, replacement : String) : Nil
    @mutate_after_capture[canonical_path] = replacement
  end

  def restore_before_revalidation(canonical_path : String, original : String) : Nil
    @restore_before_revalidation[canonical_path] = original
  end

  def replace_after_capture_with_symlink(canonical_path : String, outside_target : String) : Nil
    @symlink_after_capture[canonical_path] = outside_target
  end

  def capture(canonical_absolute_path : String, discovery_ordinal : UInt64, max_bytes : Int64) : AdamasV2::SourceCaptureResult
    @capture_attempts << {path: canonical_absolute_path, ordinal: discovery_ordinal, limit: max_bytes}
    @capture_limits[canonical_absolute_path] = max_bytes
    @capture_ordinals[canonical_absolute_path] << discovery_ordinal
    result = super(canonical_absolute_path, discovery_ordinal, max_bytes)
    if captured = result.as?(AdamasV2::CapturedUnit)
      @capture_success_counts[canonical_absolute_path] += 1
      if replacement = @mutate_after_capture.delete(canonical_absolute_path)
        File.write(canonical_absolute_path, replacement)
      end
      if outside_target = @symlink_after_capture.delete(canonical_absolute_path)
        File.delete(canonical_absolute_path)
        File.symlink(outside_target, canonical_absolute_path)
      end
    end
    result
  end

  def revalidate(captured : AdamasV2::CapturedUnit, max_bytes : Int64) : AdamasV2::SourceRevalidation
    path = captured.canonical_absolute_path
    @revalidation_attempts << {path: path, limit: max_bytes}
    if original = @restore_before_revalidation.delete(path)
      File.write(path, original)
    end
    result = super(captured, max_bytes)
    @revalidation_results << {path: path, result: result}
    result
  end
end

private class ForgingCapturedUnitProvider < AdamasV2::SourceProvider
  getter context : AdamasV2::SourceProviderContext
  @delegate : RecordingFileSourceProvider
  @forgery : Symbol

  def initialize(root : String, @forgery : Symbol)
    @delegate = RecordingFileSourceProvider.new(root)
    @context = @delegate.context
  end

  def capture(canonical_absolute_path : String, discovery_ordinal : UInt64, max_bytes : Int64) : AdamasV2::SourceCaptureResult
    result = @delegate.capture(canonical_absolute_path, discovery_ordinal, max_bytes)
    if captured = result.as?(AdamasV2::CapturedUnit)
      case @forgery
      when :canonical_path
        AdamasV2::CapturedUnit.new(
          File.join(File.dirname(canonical_absolute_path), "forged.cr"),
          captured.revision,
          discovery_ordinal
        )
      when :revision_unit
        wrong_key = AdamasV2::SourceUnitKey.new(
          @context.workspace_id,
          "mem://forged-unit.cr",
          @context.resolution_root_id
        )
        wrong_revision = AdamasV2::SourceRevision.capture(wrong_key, captured.revision.bytes)
        AdamasV2::CapturedUnit.new(canonical_absolute_path, wrong_revision, discovery_ordinal)
      when :child_revision_unit
        if canonical_absolute_path.ends_with?("/unit.cr")
          wrong_key = AdamasV2::SourceUnitKey.new(
            @context.workspace_id,
            "mem://forged-child.cr",
            @context.resolution_root_id
          )
          wrong_revision = AdamasV2::SourceRevision.capture(wrong_key, captured.revision.bytes)
          AdamasV2::CapturedUnit.new(canonical_absolute_path, wrong_revision, discovery_ordinal)
        else
          captured
        end
      when :discovery_ordinal
        AdamasV2::CapturedUnit.new(canonical_absolute_path, captured.revision, discovery_ordinal + 1_u64)
      when :oversized_bytes
        if canonical_absolute_path.ends_with?("/unit.cr")
          oversized_revision = AdamasV2::SourceRevision.capture(
            captured.key,
            "123".to_slice
          )
          AdamasV2::CapturedUnit.new(canonical_absolute_path, oversized_revision, discovery_ordinal)
        else
          captured
        end
      else
        raise "unknown capture forgery: #{@forgery}"
      end
    else
      result
    end
  end

  def revalidate(captured : AdamasV2::CapturedUnit, max_bytes : Int64) : AdamasV2::SourceRevalidation
    @delegate.revalidate(captured, max_bytes)
  end
end

private class RecordingSingleUnitParser < AdamasV2::SingleUnitParserPort
  getter calls = Hash(AdamasV2::SourceUnitKey, Int32).new(0)
  getter budgets = Hash(AdamasV2::SourceUnitKey, AdamasV2::ParseBudget).new

  def parse(revision : AdamasV2::SourceRevision, budget : AdamasV2::ParseBudget) : AdamasV2::ParseResult
    @calls[revision.unit] += 1
    @budgets[revision.unit] = budget
    AdamasV2::Parser.new(revision, budget).parse
  end
end

private class WrongRevisionSingleUnitParser < AdamasV2::SingleUnitParserPort
  getter received_revisions = [] of AdamasV2::SourceRevision
  getter budgets = [] of AdamasV2::ParseBudget
  @wrong_result : AdamasV2::ParseResult

  def initialize(@wrong_result : AdamasV2::ParseResult)
  end

  def parse(revision : AdamasV2::SourceRevision, budget : AdamasV2::ParseBudget) : AdamasV2::ParseResult
    @received_revisions << revision
    @budgets << budget
    @wrong_result
  end
end

private def compile_session_budget(
  *,
  max_units : Int32 = 16,
  max_require_edges : Int32 = 32,
  max_dependency_depth : Int32 = 8,
  max_file_bytes : Int64 = 16_384_i64,
  max_aggregate_bytes : Int64 = 65_536_i64,
  parse_budget : AdamasV2::ParseBudget = AdamasV2::ParseBudget.new,
) : AdamasV2::CompileSessionBudget
  AdamasV2::CompileSessionBudget.new(
    max_units: max_units,
    max_require_edges: max_require_edges,
    max_dependency_depth: max_dependency_depth,
    max_file_bytes: max_file_bytes,
    max_aggregate_bytes: max_aggregate_bytes,
    parse_budget: parse_budget
  )
end

private def run_compile_session(
  workspace : CompileSessionSpecWorkspace,
  budget : AdamasV2::CompileSessionBudget = compile_session_budget,
  provider : RecordingFileSourceProvider? = nil,
  parser : RecordingSingleUnitParser? = nil,
  root_path : String? = nil,
  pinned_configuration : AdamasV2::PinnedCrystalSourceEnvironment | AdamasV2::PinnedProfileRefusal | Nil = nil,
  target : String? = nil,
)
  source_provider = provider || RecordingFileSourceProvider.new(workspace.root)
  unit_parser = parser || RecordingSingleUnitParser.new
  result = AdamasV2::CompileSession.new(
    source_provider: source_provider,
    unit_parser: unit_parser,
    budget: budget,
    pinned_configuration: pinned_configuration
  ).run(root_path: root_path || workspace.absolute("root.cr"), target: target)
  {result, source_provider, unit_parser}
end

private def compile_session_require_once_fixture(workspace : CompileSessionSpecWorkspace) : Hash(String, String)
  source_bytes = {
    "root.cr" => "require \"./a\"\nrequire \"./a\"\nrequire \"./b\"\n\"ROOT\"\n",
    "a.cr"    => "\"A\"\nrequire \"./c\"\n",
    "c.cr"    => "\"C\"\nrequire \"./a\"\n",
    "b.cr"    => "\"B\"\nrequire \"./c\"\n",
  }
  source_bytes.each { |path, source| workspace.write(path, source) }
  source_bytes
end

describe "AdamasV2::CompileSession" do
  it "freezes a stable two-unit closure and preserves duplicate edges while capturing and parsing once" do
    workspace = CompileSessionSpecWorkspace.new
    begin
      workspace.write("root.cr", "require \"./unit\"\nrequire \"./unit\"\n1\n")
      workspace.write("unit.cr", "2\n")

      parse_budget = AdamasV2::ParseBudget.new(max_nesting: 17, max_nodes: 123, max_ast_depth: 29)
      result, provider, unit_parser = run_compile_session(
        workspace,
        compile_session_budget(parse_budget: parse_budget)
      )
      sources = result.sources

      sources.units.size.should eq(2)
      sources.local_requires.size.should eq(2)
      sources.local_requires.map(&.ordinal).should eq([0_u64, 1_u64])
      sources.local_requires.map(&.target).uniq.size.should eq(1)
      sources.closure_status.to_s.should eq("CapturedForLocalProfile")
      sources.capture_status.to_s.should eq("Stable")
      result.readiness.to_s.should eq("ReadyForSemanticPhase")

      root = sources.units.values.find { |unit| unit.key.uri.ends_with?("/root.cr") }.not_nil!
      dependency = sources.units.values.find { |unit| unit.key.uri.ends_with?("/unit.cr") }.not_nil!
      root_path = workspace.absolute("root.cr")
      unit_path = workspace.absolute("unit.cr")
      provider.context.canonical_project_root.should eq(File.expand_path(workspace.root))
      provider.context.workspace_id.should eq("compile-session-spec")
      provider.context.resolution_root_id.should eq("compile-session-resolution-root")
      root.canonical_absolute_path.should eq(root_path)
      dependency.canonical_absolute_path.should eq(unit_path)
      root.key.should eq(provider.context.key_for(root_path))
      dependency.key.should eq(provider.context.key_for(unit_path))
      root.revision.unit.should eq(root.key)
      dependency.revision.unit.should eq(dependency.key)
      root.byte_count.should eq(root.revision.bytes.size.to_i64)
      dependency.byte_count.should eq(dependency.revision.bytes.size.to_i64)
      root.content_sha256.should eq(Digest::SHA256.hexdigest(root.revision.bytes))
      dependency.content_sha256.should eq(Digest::SHA256.hexdigest(dependency.revision.bytes))
      root.discovery_ordinal.should eq(0_u64)
      dependency.discovery_ordinal.should eq(1_u64)
      provider.capture_success_counts[root_path].should eq(1)
      provider.capture_success_counts[unit_path].should eq(1)
      provider.capture_limits[root_path].should eq(16_384_i64)
      provider.capture_limits[unit_path].should eq(16_384_i64)
      provider.capture_ordinals[root_path].should eq([0_u64])
      provider.capture_ordinals[unit_path].should eq([1_u64])
      provider.capture_attempts.size.should eq(2)
      provider.capture_attempts.all? { |attempt| File.expand_path(attempt[:path]) == attempt[:path] }.should be_true
      provider.revalidation_attempts.map(&.[:limit]).should eq([16_384_i64, 16_384_i64])
      unit_parser.calls[root.key].should eq(1)
      unit_parser.calls[dependency.key].should eq(1)
      {root.key, dependency.key}.each do |key|
        unit_parser.budgets[key].max_nesting.should eq(17)
        unit_parser.budgets[key].max_nodes.should eq(123)
        unit_parser.budgets[key].max_ast_depth.should eq(29)
      end
      result.parses.size.should eq(2)
      result.parses[root.key].revision.id.should eq(root.revision.id)
      result.parses[dependency.key].revision.id.should eq(dependency.revision.id)
    ensure
      workspace.remove
    end
  end

  it "keeps terminal snapshot collections stable when callers mutate returned copies" do
    workspace = CompileSessionSpecWorkspace.new
    begin
      workspace.write("root.cr", "require \"./missing\"\n1\n")
      result = run_compile_session(workspace)[0]

      result.sources.units.size.should eq(1)
      result.sources.local_requires.size.should eq(1)
      result.parses.size.should eq(1)
      result.diagnostics.any? { |item| item.code.to_s == "MissingRequire" }.should be_true

      units_copy = result.sources.units
      edges_copy = result.sources.local_requires
      parses_copy = result.parses
      diagnostics_copy = result.diagnostics
      units_copy.clear
      edges_copy.pop
      parses_copy.clear
      diagnostics_copy.clear

      result.sources.units.size.should eq(1)
      result.sources.local_requires.size.should eq(1)
      result.parses.size.should eq(1)
      result.diagnostics.size.should eq(1)
      result.diagnostics.first.code.to_s.should eq("MissingRequire")
      result.readiness.to_s.should eq("NotReady")
    ensure
      workspace.remove
    end
  end

  it "uses fresh traversal state when one session is run again after a source edit" do
    workspace = CompileSessionSpecWorkspace.new
    begin
      root_path = workspace.absolute("root.cr")
      workspace.write("root.cr", "1\n")
      provider = RecordingFileSourceProvider.new(workspace.root)
      parser = RecordingSingleUnitParser.new
      session = AdamasV2::CompileSession.new(
        source_provider: provider,
        unit_parser: parser,
        budget: compile_session_budget
      )

      first = session.run(root_path: root_path)
      first_unit = first.sources.units.values.first
      first_parse = first.parses[first_unit.key]
      String.new(first_unit.revision.bytes).should eq("1\n")

      workspace.write("root.cr", "2\n")
      second = session.run(root_path: root_path)
      second_unit = second.sources.units.values.first

      second_unit.key.should eq(first_unit.key)
      second_unit.revision.id.should_not eq(first_unit.revision.id)
      String.new(first_parse.revision.bytes).should eq("1\n")
      String.new(second_unit.revision.bytes).should eq("2\n")
      first.sources.units.values.first.revision.id.should eq(first_unit.revision.id)
      second.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      provider.capture_success_counts[root_path].should eq(2)
    ensure
      workspace.remove
    end
  end

  it "reports a missing local require at its consumer revision and exact authored range" do
    workspace = CompileSessionSpecWorkspace.new
    begin
      source = "require \"./missing\"\n1\n"
      workspace.write("root.cr", source)

      result = run_compile_session(workspace)[0]
      diagnostic = result.diagnostics.find { |item| item.code.to_s == "MissingRequire" }.not_nil!

      diagnostic.unit.not_nil!.uri.ends_with?("/root.cr").should be_true
      diagnostic.revision.not_nil!.id.should eq(result.sources.units.values.first.revision.id)
      range = diagnostic.range.not_nil!.as(AdamasV2::SourceSpan)
      range.start_byte.should eq(0_i64)
      range.end_byte.should eq("require \"./missing\"".bytesize.to_i64)
      source.byte_slice(range.start_byte.to_i, (range.end_byte - range.start_byte).to_i).should eq("require \"./missing\"")
      result.readiness.to_s.should eq("NotReady")
    ensure
      workspace.remove
    end
  end

  it "includes a four-unit repeated and cyclic require graph once within exact budgets" do
    workspace = CompileSessionSpecWorkspace.new
    begin
      source_bytes = compile_session_require_once_fixture(workspace)
      result, provider, unit_parser = run_compile_session(
        workspace,
        compile_session_budget(max_units: 4, max_require_edges: 6, max_dependency_depth: 2)
      )

      # Establish that every real parse completed before asserting the disputed
      # require-cycle behavior.
      result.parses.size.should eq(4)
      result.parses.values.each do |parsed|
        parsed.status.should eq(AdamasV2::ParseStatus::Complete)
      end

      ordered_units = result.sources.units.values.to_a.sort_by(&.discovery_ordinal)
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
        unit.byte_count.should eq(source_bytes[filename].bytesize.to_i64)
        unit.content_sha256.should eq(Digest::SHA256.hexdigest(source_bytes[filename]))
        result.parses[unit.key].revision.id.should eq(unit.revision.id)
        provider.capture_success_counts[unit.canonical_absolute_path].should eq(1)
        unit_parser.calls[unit.key].should eq(1)
      end
      provider.capture_attempts.map(&.[:path]).should eq(expected_paths)
      provider.capture_attempts.map(&.[:ordinal]).should eq([0_u64, 1_u64, 2_u64, 3_u64])
      provider.revalidation_attempts.size.should eq(4)
      provider.revalidation_attempts.map(&.[:path]).sort.should eq(expected_paths.sort)
      unit_parser.calls.size.should eq(4)

      edges = result.sources.local_requires
      edges.size.should eq(6)
      edges.map(&.ordinal).should eq([0_u64, 1_u64, 2_u64, 3_u64, 4_u64, 5_u64])
      edges.map { |edge| edge.consumer.uri.split('/').last }.should eq([
        "root.cr", "a.cr", "c.cr", "root.cr", "root.cr", "b.cr",
      ])
      edges.map(&.literal).should eq(["./a", "./c", "./a", "./a", "./b", "./c"])
      edges.map { |edge| edge.target.not_nil!.uri.split('/').last }.should eq([
        "a.cr", "c.cr", "a.cr", "a.cr", "b.cr", "c.cr",
      ])
      result.sources.capture_status.should eq(AdamasV2::SourceCaptureStatus::Stable)
      result.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      result.sources.closure_status.should eq(AdamasV2::SourceClosureStatus::CapturedForLocalProfile)
      result.diagnostics.any? { |item| item.code.to_s == "RequireCycle" }.should be_false
      edges.all? { |edge| edge.resolution.resolved? }.should be_true

      unit_limited = run_compile_session(
        workspace,
        compile_session_budget(max_units: 3, max_require_edges: 6, max_dependency_depth: 2)
      )[0]
      unit_limited.readiness.should eq(AdamasV2::CompileReadiness::NotReady)
      unit_limited.diagnostics.any? { |item| item.code.to_s == "BudgetExceeded" }.should be_true

      edge_limited = run_compile_session(
        workspace,
        compile_session_budget(max_units: 4, max_require_edges: 5, max_dependency_depth: 2)
      )[0]
      edge_limited.readiness.should eq(AdamasV2::CompileReadiness::NotReady)
      edge_limited.diagnostics.any? { |item| item.code.to_s == "BudgetExceeded" }.should be_true

      depth_limited = run_compile_session(
        workspace,
        compile_session_budget(max_units: 4, max_require_edges: 6, max_dependency_depth: 1)
      )[0]
      depth_limited.readiness.should eq(AdamasV2::CompileReadiness::NotReady)
      depth_limited.diagnostics.any? { |item| item.code.to_s == "BudgetExceeded" }.should be_true

      # Backing files may change after publication; the captured revisions and
      # their parse ownership remain immutable.
      source_bytes.each do |path, _source|
        workspace.write(path, "\"changed after capture\"\n")
      end
      ordered_units.each do |unit|
        filename = unit.canonical_absolute_path.split('/').last
        String.new(unit.revision.bytes).should eq(source_bytes[filename])
        unit.content_sha256.should eq(Digest::SHA256.hexdigest(source_bytes[filename]))
        result.parses[unit.key].revision.id.should eq(unit.revision.id)
      end
    ensure
      workspace.remove
    end
  end

  it "retains a two-unit require cycle as a ready exact-budget closure" do
    workspace = CompileSessionSpecWorkspace.new
    begin
      workspace.write("root.cr", "require \"./unit\"\n1\n")
      workspace.write("unit.cr", "require \"./root\"\n2\n")

      result = run_compile_session(
        workspace,
        compile_session_budget(max_units: 2, max_require_edges: 2, max_dependency_depth: 1)
      )[0]

      result.sources.local_requires.size.should eq(2)
      result.sources.local_requires.map(&.consumer.uri).map(&.split('/').last).should eq(["root.cr", "unit.cr"])
      result.sources.local_requires.map(&.ordinal).should eq([0_u64, 1_u64])
      result.sources.units.size.should eq(2)
      result.parses.size.should eq(2)
      result.parses.values.each { |parsed| parsed.status.should eq(AdamasV2::ParseStatus::Complete) }
      result.sources.capture_status.should eq(AdamasV2::SourceCaptureStatus::Stable)
      result.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      result.diagnostics.any? { |item| item.code.to_s == "RequireCycle" }.should be_false
      result.sources.local_requires.all? { |edge| edge.resolution.resolved? }.should be_true
    ensure
      workspace.remove
    end
  end

  it "accepts each exact session budget and rejects the corresponding plus-one input" do
    # Unit count: root + one dependency is exactly two unique captures.
    workspace = CompileSessionSpecWorkspace.new
    begin
      workspace.write("root.cr", "require \"./unit\"\n1\n")
      workspace.write("unit.cr", "2\n")
      exact_units = run_compile_session(workspace, compile_session_budget(max_units: 2))[0]
      exact_units.readiness.to_s.should eq("ReadyForSemanticPhase")
      plus_one_units = run_compile_session(workspace, compile_session_budget(max_units: 1))[0]
      plus_one_units.diagnostics.any? { |item| item.code.to_s == "BudgetExceeded" }.should be_true
      plus_one_units.sources.local_requires.first.resolution.should eq(AdamasV2::LocalRequireResolution::BudgetExceeded)
    ensure
      workspace.remove
    end

    # Edge count: two duplicate authored edges consume two slots, while the
    # captured target and aggregate bytes remain unique.
    workspace = CompileSessionSpecWorkspace.new
    begin
      workspace.write("root.cr", "require \"./unit\"\nrequire \"./unit\"\nrequire \"./unit\"\n1\n")
      workspace.write("unit.cr", "2\n")
      exact_edges = run_compile_session(workspace, compile_session_budget(max_require_edges: 3))[0]
      exact_edges.readiness.to_s.should eq("ReadyForSemanticPhase")
      plus_one_edges = run_compile_session(workspace, compile_session_budget(max_require_edges: 1))[0]
      plus_one_edges.diagnostics.any? { |item| item.code.to_s == "BudgetExceeded" }.should be_true
      plus_one_edges.sources.local_requires.size.should eq(2)
      plus_one_edges.sources.local_requires.last.resolution.should eq(AdamasV2::LocalRequireResolution::BudgetExceeded)
    ensure
      workspace.remove
    end

    # Depth: the root is depth zero; one dependency is depth one.
    workspace = CompileSessionSpecWorkspace.new
    begin
      workspace.write("root.cr", "require \"./unit\"\n1\n")
      workspace.write("unit.cr", "2\n")
      exact_depth = run_compile_session(workspace, compile_session_budget(max_dependency_depth: 1))[0]
      exact_depth.readiness.to_s.should eq("ReadyForSemanticPhase")
      workspace.write("unit.cr", "require \"./leaf\"\n2\n")
      workspace.write("leaf.cr", "3\n")
      plus_one_depth = run_compile_session(workspace, compile_session_budget(max_dependency_depth: 1))[0]
      plus_one_depth.diagnostics.any? { |item| item.code.to_s == "BudgetExceeded" }.should be_true
      plus_one_depth.sources.local_requires.last.resolution.should eq(AdamasV2::LocalRequireResolution::BudgetExceeded)
    ensure
      workspace.remove
    end

    # Per-file bytes: one-byte input is exact; two bytes is plus one.
    workspace = CompileSessionSpecWorkspace.new
    begin
      workspace.write("root.cr", "1")
      exact_file, exact_provider = run_compile_session(workspace, compile_session_budget(max_file_bytes: 1_i64))
      exact_file.readiness.to_s.should eq("ReadyForSemanticPhase")
      exact_provider.capture_limits[workspace.absolute("root.cr")].should eq(1_i64)
      exact_provider.revalidation_attempts.map(&.[:limit]).should eq([1_i64])
      workspace.write("root.cr", "1\n")
      plus_one_file, plus_one_provider = run_compile_session(workspace, compile_session_budget(max_file_bytes: 1_i64))
      plus_one_file.diagnostics.any? { |item| item.code.to_s == "BudgetExceeded" }.should be_true
      plus_one_provider.capture_limits[workspace.absolute("root.cr")].should eq(1_i64)
      over_limit_attempt = plus_one_provider.capture_attempts.first
      over_limit_attempt[:path].should eq(workspace.absolute("root.cr"))
      over_limit_attempt[:ordinal].should eq(0_u64)
      over_limit_attempt[:limit].should eq(1_i64)
      plus_one_provider.capture_success_counts.has_key?(workspace.absolute("root.cr")).should be_false
    ensure
      workspace.remove
    end

    # Aggregate bytes count each unique captured unit once.
    workspace = CompileSessionSpecWorkspace.new
    begin
      workspace.write("root.cr", "require \"./unit\"\nrequire \"./unit\"\n1\n")
      workspace.write("unit.cr", "2\n")
      total = (workspace.read("root.cr").bytesize + workspace.read("unit.cr").bytesize).to_i64
      exact_total, exact_provider = run_compile_session(workspace, compile_session_budget(max_aggregate_bytes: total))
      exact_total.readiness.to_s.should eq("ReadyForSemanticPhase")
      root_bytes = workspace.read("root.cr").bytesize.to_i64
      dependency_bytes = workspace.read("unit.cr").bytesize.to_i64
      dependency_path = workspace.absolute("unit.cr")
      exact_provider.capture_attempts.find { |attempt| attempt[:path] == dependency_path }.not_nil![:limit].should eq(dependency_bytes)
      exact_provider.capture_success_counts[dependency_path].should eq(1)

      plus_one_total, plus_one_provider = run_compile_session(workspace, compile_session_budget(max_aggregate_bytes: total - 1_i64))
      plus_one_total.diagnostics.any? { |item| item.code.to_s == "BudgetExceeded" }.should be_true
      remaining = (total - 1_i64) - root_bytes
      plus_one_provider.capture_attempts.find { |attempt| attempt[:path] == dependency_path }.not_nil![:limit].should eq(remaining)
      remaining.should eq(dependency_bytes - 1_i64)
      plus_one_provider.capture_success_counts.has_key?(dependency_path).should be_false
    ensure
      workspace.remove
    end

    # Zero remaining aggregate bytes is still a valid bounded capture request:
    # an empty dependency fits, while one byte is refused before parsing.
    workspace = CompileSessionSpecWorkspace.new
    begin
      root_source = "require \"./unit\"\n"
      root_bytes = root_source.bytesize.to_i64
      root_path = workspace.absolute("root.cr")
      unit_path = workspace.absolute("unit.cr")
      workspace.write("root.cr", root_source)
      workspace.write("unit.cr", "")

      exact_zero, zero_provider = run_compile_session(
        workspace,
        compile_session_budget(max_aggregate_bytes: root_bytes)
      )
      exact_zero.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      zero_provider.capture_attempts.find { |attempt| attempt[:path] == unit_path }.not_nil![:limit].should eq(0_i64)
      exact_zero.sources.local_requires.first.resolution.should eq(AdamasV2::LocalRequireResolution::Resolved)

      workspace.write("unit.cr", "1")
      over_zero, over_zero_provider = run_compile_session(
        workspace,
        compile_session_budget(max_aggregate_bytes: root_bytes)
      )
      over_zero.readiness.should eq(AdamasV2::CompileReadiness::NotReady)
      over_zero.sources.local_requires.first.resolution.should eq(AdamasV2::LocalRequireResolution::BudgetExceeded)
      over_zero_provider.capture_attempts.find { |attempt| attempt[:path] == unit_path }.not_nil![:limit].should eq(0_i64)
      over_zero_provider.capture_success_counts.has_key?(unit_path).should be_false
    ensure
      workspace.remove
    end
  end

  it "clamps bounded reads to SourceRevision representability without rejecting large Int64 caps" do
    AdamasV2::FileSourceProvider.effective_read_limit(1_i64, 9_i64).should eq(1_i64)
    AdamasV2::FileSourceProvider.effective_read_limit(Int64::MAX, Int64::MAX).should eq(Int32::MAX.to_i64)
    AdamasV2::FileSourceProvider.effective_read_limit(Int64::MAX, 0_i64).should eq(0_i64)
    expect_raises(ArgumentError) do
      AdamasV2::FileSourceProvider.effective_read_limit(-1_i64, 0_i64)
    end
    expect_raises(ArgumentError) do
      AdamasV2::FileSourceProvider.effective_read_limit(1_i64, -1_i64)
    end

    exact_io = IO::Memory.new("123")
    exact = AdamasV2::FileSourceProvider.read_bounded(exact_io, 3_i64)
    complete = exact.as(AdamasV2::BoundedSourceReadComplete)
    String.new(complete.bytes).should eq("123")
    exact_io.pos.should eq(3_i32)

    plus_one_io = IO::Memory.new("123456789")
    plus_one = AdamasV2::FileSourceProvider.read_bounded(plus_one_io, 3_i64)
    plus_one.should be_a(AdamasV2::BoundedSourceReadTooLarge)
    plus_one_io.pos.should eq(4_i32)

    empty_zero_io = IO::Memory.new("")
    empty_zero = AdamasV2::FileSourceProvider.read_bounded(empty_zero_io, 0_i64)
    empty_zero.as(AdamasV2::BoundedSourceReadComplete).bytes.should be_empty
    empty_zero_io.pos.should eq(0_i32)

    nonempty_zero_io = IO::Memory.new("xyz")
    nonempty_zero = AdamasV2::FileSourceProvider.read_bounded(nonempty_zero_io, 0_i64)
    nonempty_zero.should be_a(AdamasV2::BoundedSourceReadTooLarge)
    nonempty_zero_io.pos.should eq(1_i32)
  end

  it "rejects every non-positive required session budget" do
    expect_raises(ArgumentError) { compile_session_budget(max_units: 0) }
    expect_raises(ArgumentError) { compile_session_budget(max_require_edges: 0) }
    expect_raises(ArgumentError) { compile_session_budget(max_dependency_depth: 0) }
    expect_raises(ArgumentError) { compile_session_budget(max_file_bytes: 0_i64) }
    expect_raises(ArgumentError) { compile_session_budget(max_aggregate_bytes: 0_i64) }
  end

  it "keeps every revision-owned diagnostic attached to the matching non-nil unit" do
    unit = AdamasV2::SourceUnitKey.new("workspace", "/project/root.cr", "resolution")
    other_unit = AdamasV2::SourceUnitKey.new("workspace", "/project/other.cr", "resolution")
    revision = AdamasV2::SourceRevision.capture(unit, "1\n".to_slice)

    expect_raises(ArgumentError) do
      AdamasV2::CompileDiagnostic.new(
        AdamasV2::CompileDiagnosticPhase::Capture,
        AdamasV2::CompileDiagnosticCode::CaptureFailure,
        "missing unit",
        nil,
        revision
      )
    end
    expect_raises(ArgumentError) do
      AdamasV2::CompileDiagnostic.new(
        AdamasV2::CompileDiagnosticPhase::Capture,
        AdamasV2::CompileDiagnosticCode::CaptureFailure,
        "wrong unit",
        other_unit,
        revision
      )
    end
  end

  it "passes the exact session ParseBudget to the single-unit parser port" do
    workspace = CompileSessionSpecWorkspace.new
    begin
      workspace.write("root.cr", "1 + 2 + 3\n")
      parse_budget = AdamasV2::ParseBudget.new(max_nesting: 9, max_nodes: 2, max_ast_depth: 11)

      result, _, unit_parser = run_compile_session(
        workspace,
        compile_session_budget(parse_budget: parse_budget)
      )
      root = result.sources.units.values.first
      parsed = result.parses[root.key]

      unit_parser.calls[root.key].should eq(1)
      unit_parser.budgets[root.key].max_nesting.should eq(9)
      unit_parser.budgets[root.key].max_nodes.should eq(2)
      unit_parser.budgets[root.key].max_ast_depth.should eq(11)
      parsed.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
      parsed.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::NodeLimit)
      result.readiness.to_s.should eq("NotReady")
    ensure
      workspace.remove
    end
  end

  it "rejects a parser port result from another revision even when its unit key matches" do
    workspace = CompileSessionSpecWorkspace.new
    begin
      root_path = workspace.absolute("root.cr")
      workspace.write("root.cr", "1\n")
      provider = RecordingFileSourceProvider.new(workspace.root)
      same_unit_key = provider.context.key_for(root_path)
      wrong_revision = AdamasV2::SourceRevision.capture(same_unit_key, "7\n".to_slice)
      wrong_result = AdamasV2::Parser.new(wrong_revision).parse
      wrong_result.status.should eq(AdamasV2::ParseStatus::Complete)
      wrong_revision_parser = WrongRevisionSingleUnitParser.new(wrong_result)
      parse_budget = AdamasV2::ParseBudget.new(max_nesting: 13, max_nodes: 77, max_ast_depth: 31)

      result = AdamasV2::CompileSession.new(
        source_provider: provider,
        unit_parser: wrong_revision_parser,
        budget: compile_session_budget(parse_budget: parse_budget)
      ).run(root_path: root_path)
      captured = result.sources.units.values.first

      captured.key.should eq(same_unit_key)
      captured.revision.id.should_not eq(wrong_revision.id)
      wrong_revision_parser.received_revisions.size.should eq(1)
      wrong_revision_parser.received_revisions.first.id.should eq(captured.revision.id)
      wrong_revision_parser.budgets.first.max_nesting.should eq(13)
      wrong_revision_parser.budgets.first.max_nodes.should eq(77)
      wrong_revision_parser.budgets.first.max_ast_depth.should eq(31)
      diagnostic = result.diagnostics.find { |item| item.code.to_s == "ParserOwnershipMismatch" }.not_nil!
      diagnostic.unit.not_nil!.should eq(captured.key)
      diagnostic.revision.not_nil!.id.should eq(captured.revision.id)
      result.parses.has_key?(captured.key).should be_false
      result.readiness.to_s.should eq("NotReady")
    ensure
      workspace.remove
    end
  end

  it "rejects provider captures with a forged path, revision unit, discovery ordinal, or remaining-byte overrun" do
    [:canonical_path, :revision_unit, :discovery_ordinal].each do |forgery|
      workspace = CompileSessionSpecWorkspace.new
      begin
        root_path = workspace.absolute("root.cr")
        workspace.write("root.cr", "1\n")
        provider = ForgingCapturedUnitProvider.new(workspace.root, forgery)
        parser = RecordingSingleUnitParser.new
        expected_key = provider.context.key_for(root_path)
        result = AdamasV2::CompileSession.new(
          source_provider: provider,
          unit_parser: parser,
          budget: compile_session_budget
        ).run(root_path: root_path)

        result.diagnostics.any? { |item| item.code.to_s == "CaptureOwnershipMismatch" }.should be_true
        result.parses.has_key?(expected_key).should be_false
        parser.calls.empty?.should be_true
        result.parses.empty?.should be_true
        result.readiness.to_s.should eq("NotReady")
      ensure
        workspace.remove
      end
    end

    workspace = CompileSessionSpecWorkspace.new
    begin
      root_source = "require \"./unit\"\n"
      root_path = workspace.absolute("root.cr")
      unit_path = workspace.absolute("unit.cr")
      workspace.write("root.cr", root_source)
      workspace.write("unit.cr", "1\n")
      provider = ForgingCapturedUnitProvider.new(workspace.root, :oversized_bytes)
      parser = RecordingSingleUnitParser.new
      result = AdamasV2::CompileSession.new(
        source_provider: provider,
        unit_parser: parser,
        budget: compile_session_budget(max_aggregate_bytes: root_source.bytesize.to_i64 + 1_i64)
      ).run(root_path: root_path)

      result.sources.local_requires.first.resolution.should eq(AdamasV2::LocalRequireResolution::BudgetExceeded)
      result.sources.units.has_key?(provider.context.key_for(unit_path)).should be_false
      parser.calls.size.should eq(1)
      parser.calls.has_key?(provider.context.key_for(unit_path)).should be_false
      result.readiness.should eq(AdamasV2::CompileReadiness::NotReady)
    ensure
      workspace.remove
    end
  end

  it "attributes a forged child capture diagnostic to the authored consumer edge" do
    workspace = CompileSessionSpecWorkspace.new
    begin
      root_source = "require \"./unit\"\n1\n"
      root_path = workspace.absolute("root.cr")
      child_path = workspace.absolute("unit.cr")
      workspace.write("root.cr", root_source)
      workspace.write("unit.cr", "2\n")
      provider = ForgingCapturedUnitProvider.new(workspace.root, :child_revision_unit)
      parser = RecordingSingleUnitParser.new

      result = AdamasV2::CompileSession.new(
        source_provider: provider,
        unit_parser: parser,
        budget: compile_session_budget
      ).run(root_path: root_path)

      root_key = provider.context.key_for(root_path)
      child_key = provider.context.key_for(child_path)
      root_unit = result.sources.units[root_key]
      root_parse = result.parses[root_key]
      root_parse.status.should eq(AdamasV2::ParseStatus::Complete)
      authored_edge = AdamasV2::LocalRequireDiscovery.discover(root_parse).first
      edge = result.sources.local_requires.first
      diagnostic = result.diagnostics.find { |item| item.code == AdamasV2::CompileDiagnosticCode::CaptureOwnershipMismatch }.not_nil!

      result.readiness.should eq(AdamasV2::CompileReadiness::NotReady)
      result.sources.closure_status.should eq(AdamasV2::SourceClosureStatus::Rejected)
      edge.consumer.should eq(root_key)
      edge.consumer_revision.id.should eq(root_unit.revision.id)
      edge.source_range.should eq(authored_edge.source_range)
      edge.target.should eq(child_key)
      edge.resolution.should eq(AdamasV2::LocalRequireResolution::CaptureFailure)
      result.sources.units.has_key?(child_key).should be_false
      result.parses.has_key?(child_key).should be_false
      parser.calls.should eq({root_key => 1})

      diagnostic.unit.not_nil!.should eq(root_key)
      diagnostic.revision.not_nil!.id.should eq(root_unit.revision.id)
      diagnostic.range.not_nil!.should eq(authored_edge.source_range)
      diagnostic.range.not_nil!.as(AdamasV2::SourceSpan).validate_for!(root_unit.revision)
    ensure
      workspace.remove
    end
  end

  it "retains but refuses excluded require spellings even when their normalized targets exist" do
    ["./unit.cr", "./x/../unit"].each_with_index do |literal, index|
      workspace = CompileSessionSpecWorkspace.new
      begin
        workspace.write("root.cr", "require \"#{literal}\"\n1\n")
        workspace.write("unit.cr", "2\n")
        workspace.write("x/unit.cr", "3\n") if index == 1

        result, provider = run_compile_session(workspace)

        result.sources.local_requires.size.should eq(1)
        result.sources.local_requires.first.literal.should eq(literal)
        result.diagnostics.any? { |item| item.code.to_s == "UnsupportedRequire" }.should be_true
        result.sources.units.size.should eq(1)
        result.readiness.to_s.should eq("NotReady")
        provider.capture_success_counts.size.should eq(1)
      ensure
        workspace.remove
      end
    end
  end

  it "distinguishes an unknown external dependency from unsupported non-ASCII local spelling" do
    workspace = CompileSessionSpecWorkspace.new
    begin
      workspace.write("root.cr", "require \"json\"\n1\n")
      external, external_provider = run_compile_session(workspace)
      external.sources.closure_status.should eq(AdamasV2::SourceClosureStatus::UnknownExternalDependency)
      external.sources.local_requires.first.resolution.should eq(AdamasV2::LocalRequireResolution::UnknownExternalDependency)
      external.diagnostics.first.code.should eq(AdamasV2::CompileDiagnosticCode::UnknownExternalDependency)
      external_provider.capture_success_counts.size.should eq(1)

      workspace.write("root.cr", "require \"./café\"\n1\n")
      workspace.write("café.cr", "2\n")
      non_ascii, non_ascii_provider = run_compile_session(workspace)
      non_ascii.sources.closure_status.should eq(AdamasV2::SourceClosureStatus::Unsupported)
      non_ascii.sources.local_requires.first.literal.should eq("./café")
      non_ascii.sources.local_requires.first.resolution.should eq(AdamasV2::LocalRequireResolution::UnsupportedPath)
      non_ascii.diagnostics.first.code.should eq(AdamasV2::CompileDiagnosticCode::UnsupportedRequire)
      non_ascii_provider.capture_success_counts.size.should eq(1)
    ensure
      workspace.remove
    end
  end

  it "rejects a parent escape and a symlinked component under the confined profile" do
    # A leading ../ spelling is admitted only when the canonical target remains
    # below the declared project root.
    workspace = CompileSessionSpecWorkspace.new
    begin
      project_root = workspace.root
      File.write(File.join(project_root, "root.cr"), "require \"../escape\"\n1\n")
      workspace.write_outside("escape.cr", "2\n")
      provider = RecordingFileSourceProvider.new(project_root)

      escaped = run_compile_session(
        workspace,
        provider: provider,
        root_path: File.join(project_root, "root.cr")
      )[0]
      escaped.diagnostics.any? { |item| item.code.to_s == "UnsupportedRequire" }.should be_true
      escaped.sources.units.size.should eq(1)
      escaped.readiness.to_s.should eq("NotReady")
    ensure
      workspace.remove
    end

    # A sibling whose name shares the project prefix is not inside the root.
    workspace = CompileSessionSpecWorkspace.new
    begin
      workspace.write("root.cr", "require \"../project-shadow/unit\"\n1\n")
      workspace.write_sibling_project("unit.cr", "2\n")
      result, provider = run_compile_session(workspace)
      result.sources.closure_status.should eq(AdamasV2::SourceClosureStatus::Unsupported)
      result.sources.local_requires.first.resolution.should eq(AdamasV2::LocalRequireResolution::UnsupportedPath)
      result.sources.units.size.should eq(1)
      provider.capture_success_counts.size.should eq(1)
      result.readiness.should eq(AdamasV2::CompileReadiness::NotReady)
    ensure
      workspace.remove
    end

    # A link inside the project may point outside it; the resolver rejects the
    # symlink component before provider capture follows it.
    workspace = CompileSessionSpecWorkspace.new
    begin
      workspace.write("root.cr", "require \"./linked\"\n1\n")
      workspace.write_outside("target.cr", "2\n")
      File.symlink(workspace.outside_path("target.cr"), workspace.absolute("linked.cr"))

      linked, provider = run_compile_session(workspace)
      linked.diagnostics.any? { |item| item.code.to_s == "UnsupportedRequire" }.should be_true
      linked.sources.units.size.should eq(1)
      provider.capture_success_counts.keys.should eq([workspace.absolute("root.cr")])
      linked.readiness.to_s.should eq("NotReady")
    ensure
      workspace.remove
    end
  end

  it "parses only the captured revision, withholds ready publication after revalidation detects an edit, and retries with a new revision" do
    workspace = CompileSessionSpecWorkspace.new
    begin
      workspace.write("root.cr", "require \"./unit\"\n1\n")
      workspace.write("unit.cr", "2\n")
      provider = RecordingFileSourceProvider.new(workspace.root)
      provider.mutate_after_capture(workspace.absolute("unit.cr"), "3\n")

      stale, _, parser = run_compile_session(workspace, provider: provider)
      captured = stale.sources.units.values.find { |unit| unit.key.uri.ends_with?("/unit.cr") }.not_nil!
      parsed = stale.parses[captured.key]

      parsed.revision.id.should eq(captured.revision.id)
      String.new(parsed.revision.bytes).should eq("2\n")
      parser.calls[captured.key].should eq(1)
      stale.sources.capture_status.to_s.should eq("ChangedDuringCapture")
      stale.readiness.to_s.should eq("NotReady")
      provider.revalidation_attempts.map(&.[:limit]).should eq([16_384_i64, 16_384_i64])
      stale_diagnostic = stale.diagnostics.find { |item| item.code.to_s == "StaleSnapshot" }.not_nil!
      stale_diagnostic.code.to_s.should eq("StaleSnapshot")
      stale_diagnostic.unit.not_nil!.should eq(captured.key)
      stale_diagnostic.revision.not_nil!.id.should eq(captured.revision.id)
      if diagnostic_range = stale_diagnostic.range
        diagnostic_range.validate_for!(captured.revision)
      end

      retried = run_compile_session(workspace, provider: provider)[0]
      retried_unit = retried.sources.units.values.find { |unit| unit.key.uri.ends_with?("/unit.cr") }.not_nil!
      retried_unit.revision.id.should_not eq(captured.revision.id)
      String.new(retried_unit.revision.bytes).should eq("3\n")
      retried.sources.capture_status.to_s.should eq("Stable")
      retried.readiness.to_s.should eq("ReadyForSemanticPhase")
      provider.capture_success_counts[workspace.absolute("unit.cr")].should eq(2)
      provider.revalidation_attempts.map(&.[:limit]).should eq([16_384_i64, 16_384_i64, 16_384_i64, 16_384_i64])
    ensure
      workspace.remove
    end
  end

  it "documents digest-only revalidation by accepting a change restored before the revalidation read" do
    workspace = CompileSessionSpecWorkspace.new
    begin
      root_path = workspace.absolute("root.cr")
      workspace.write("root.cr", "1\n")
      provider = RecordingFileSourceProvider.new(workspace.root)
      provider.mutate_after_capture(root_path, "2\n")
      provider.restore_before_revalidation(root_path, "1\n")

      result = run_compile_session(workspace, provider: provider)[0]
      captured = result.sources.units.values.first
      parsed = result.parses[captured.key]

      result.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      result.sources.capture_status.should eq(AdamasV2::SourceCaptureStatus::Stable)
      File.read(root_path).should eq("1\n")
      String.new(captured.revision.bytes).should eq("1\n")
      parsed.revision.id.should eq(captured.revision.id)
      result.diagnostics.empty?.should be_true
    ensure
      workspace.remove
    end
  end

  it "rejects a NUL-containing root before touching the filesystem or parser" do
    workspace = CompileSessionSpecWorkspace.new
    begin
      workspace.write("root.cr", "1\n")
      provider = RecordingFileSourceProvider.new(workspace.root)
      parser = RecordingSingleUnitParser.new
      result = AdamasV2::CompileSession.new(
        source_provider: provider,
        unit_parser: parser,
        budget: compile_session_budget
      ).run(root_path: workspace.absolute("root.cr") + "\0")

      result.readiness.should eq(AdamasV2::CompileReadiness::NotReady)
      result.sources.closure_status.should eq(AdamasV2::SourceClosureStatus::Unsupported)
      result.diagnostics.first.code.should eq(AdamasV2::CompileDiagnosticCode::UnsupportedRequire)
      provider.capture_attempts.empty?.should be_true
      parser.calls.empty?.should be_true
    ensure
      workspace.remove
    end
  end

  it "bounds revalidation growth to N+1 and rejects an identical-content outside symlink before reading it" do
    workspace = CompileSessionSpecWorkspace.new
    begin
      root_path = workspace.absolute("root.cr")
      workspace.write("root.cr", "1")
      provider = RecordingFileSourceProvider.new(workspace.root)
      provider.mutate_after_capture(root_path, "12")

      grown = run_compile_session(
        workspace,
        compile_session_budget(max_file_bytes: 1_i64, max_aggregate_bytes: 1_i64),
        provider: provider
      )[0]
      captured = grown.sources.units.values.first
      String.new(grown.parses[captured.key].revision.bytes).should eq("1")
      grown.readiness.to_s.should eq("NotReady")
      grown.diagnostics.any? { |item| item.code.to_s == "StaleSnapshot" && item.unit == captured.key }.should be_true
      provider.revalidation_attempts.map(&.[:limit]).should eq([1_i64])
      growth_result = provider.revalidation_results.first[:result].as(AdamasV2::SourceRevalidationFailure)
      growth_result.code.should eq(AdamasV2::SourceRevalidationFailureCode::TooLarge)
    ensure
      workspace.remove
    end

    workspace = CompileSessionSpecWorkspace.new
    begin
      workspace.write("root.cr", "require \"./unit\"\n1\n")
      workspace.write("unit.cr", "2\n")
      workspace.write_outside("same.cr", "2\n")
      unit_path = workspace.absolute("unit.cr")
      provider = RecordingFileSourceProvider.new(workspace.root)
      provider.replace_after_capture_with_symlink(unit_path, workspace.outside_path("same.cr"))

      linked = run_compile_session(workspace, provider: provider)[0]
      captured = linked.sources.units.values.find { |unit| unit.key.uri.ends_with?("/unit.cr") }.not_nil!
      linked.parses[captured.key].status.should eq(AdamasV2::ParseStatus::Complete)
      String.new(linked.parses[captured.key].revision.bytes).should eq("2\n")
      File.symlink?(unit_path).should be_true
      String.new(File.read(unit_path).to_slice).should eq("2\n")
      linked.readiness.to_s.should eq("NotReady")
      linked.diagnostics.any? { |item| item.code.to_s == "StaleSnapshot" && item.unit == captured.key }.should be_true
      provider.revalidation_attempts.any? { |attempt| attempt[:path] == unit_path }.should be_true
      symlink_result = provider.revalidation_results.find { |entry| entry[:path] == unit_path }.not_nil![:result]
      symlink_failure = symlink_result.as(AdamasV2::SourceRevalidationFailure)
      symlink_failure.code.should eq(AdamasV2::SourceRevalidationFailureCode::Symlink)
    ensure
      workspace.remove
    end
  end

  it "preserves a dependency parse failure and never discovers requires from a partial tree" do
    workspace = CompileSessionSpecWorkspace.new
    begin
      workspace.write("root.cr", "require \"./broken\"\n1\n")
      workspace.write("broken.cr", "require \"./must_not_be_walked\"\n)\n")

      result = run_compile_session(workspace)[0]
      broken = result.sources.units.values.find { |unit| unit.key.uri.ends_with?("/broken.cr") }.not_nil!
      failed_parse = result.parses[broken.key]

      failed_parse.status.should_not eq(AdamasV2::ParseStatus::Complete)
      failed_parse.issue.should_not be_nil
      result.sources.local_requires.map(&.literal).should eq(["./broken"])
      result.sources.units.values.any? { |unit| unit.key.uri.ends_with?("/must_not_be_walked.cr") }.should be_false
      result.readiness.to_s.should eq("NotReady")
    ensure
      workspace.remove
    end
  end

  it "rejects a NodeRef owned by one unit when resolved through another unit's tree" do
    first_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("compile-session-spec", "mem://a.cr", "mem://root"),
      "1".to_slice
    )
    second_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("compile-session-spec", "mem://b.cr", "mem://root"),
      "2".to_slice
    )
    first = AdamasV2::Parser.new(first_revision).parse
    second = AdamasV2::Parser.new(second_revision).parse

    first.status.should eq(AdamasV2::ParseStatus::Complete)
    second.status.should eq(AdamasV2::ParseStatus::Complete)
    first_tree = first.tree.not_nil!
    second_tree = second.tree.not_nil!
    expect_raises(AdamasV2::NodeRef::OwnerMismatchError) do
      second_tree.resolve(first_tree.root)
    end
  end

  it "captures an exact pinned mutex source and keeps the resulting graph out of semantic readiness" do
    workspace = CompileSessionSpecWorkspace.new
    profile_workspace = AdamasV2::SpecSupport::PinnedCrystalSourceWorkspace.new
    begin
      workspace.write("root.cr", "require \"sync/mutex\"\n1\n")
      profile_result = profile_workspace.load_profile
      profile_result.should be_a(AdamasV2::PinnedCrystalSourceEnvironment)
      environment = profile_result.as(AdamasV2::PinnedCrystalSourceEnvironment)

      result, _, _ = run_compile_session(
        workspace,
        pinned_configuration: environment,
        target: environment.target
      )

      mutex_path = File.join(profile_workspace.pin_src_root, "sync", "mutex.cr")
      mutex = result.sources.units.values.find { |unit| unit.canonical_absolute_path == mutex_path }
      mutex.should_not be_nil
      captured_mutex = mutex.not_nil!
      captured_mutex.byte_count.should eq(2_647_i64)
      captured_mutex.content_sha256.should eq(AdamasV2::SpecSupport::PINNED_CRYSTAL_MUTEX_SHA256)
      result.sources.pinned_requires.any? do |edge|
        edge.literal == "sync/mutex" && edge.target == captured_mutex.key
      end.should be_true
      result.sources.require_edge_count.should eq(
        result.sources.local_requires.size + result.sources.pinned_requires.size
      )
      ordinals = result.sources.local_requires.map(&.ordinal) + result.sources.pinned_requires.map(&.ordinal)
      ordinals = ordinals.sort
      ordinals.should eq(Array(UInt64).new(ordinals.size) { |index| index.to_u64 })
      result.sources.contains_pinned_sources?.should be_true
      result.readiness.should eq(AdamasV2::CompileReadiness::NotReady)

      limited, local_provider, _ = run_compile_session(
        workspace,
        compile_session_budget(max_units: 1),
        pinned_configuration: environment,
        target: environment.target
      )
      limited.sources.unit_count.should eq(1)
      limited.sources.pinned_requires.size.should eq(1)
      limited.sources.pinned_requires.first.ordinal.should eq(0_u64)
      limited.sources.pinned_requires.first.resolution.should eq(AdamasV2::PinnedRequireEdgeResolution::BudgetExceeded)
      local_provider.capture_attempts.size.should eq(1)
      limited.sources.contains_pinned_sources?.should be_true
      limited.readiness.should eq(AdamasV2::CompileReadiness::NotReady)
    ensure
      profile_workspace.remove
      workspace.remove
    end
  end

  it "walks pinned wildcard leaves in locked order with DFS captures and global edge ordinals" do
    workspace = CompileSessionSpecWorkspace.new
    profile_workspace = AdamasV2::SpecSupport::PinnedCrystalSourceWorkspace.new
    begin
      workspace.write("root.cr", "require \"sanitize\"\n1\n")
      environment = profile_workspace.load_profile.as(AdamasV2::PinnedCrystalSourceEnvironment)

      result, _, _ = run_compile_session(
        workspace,
        pinned_configuration: environment,
        target: environment.target
      )

      pin_root = profile_workspace.pin_lib_root
      sanitize_path = File.join(pin_root, "sanitize", "src", "sanitize.cr")
      html_path = File.join(pin_root, "sanitize", "src", "policy", "html_sanitizer.cr")
      text_path = File.join(pin_root, "sanitize", "src", "policy", "text.cr")
      whitelist_path = File.join(pin_root, "sanitize", "src", "policy", "whitelist.cr")
      sanitize = result.sources.units.values.find { |unit| unit.canonical_absolute_path == sanitize_path }.not_nil!
      html = result.sources.units.values.find { |unit| unit.canonical_absolute_path == html_path }.not_nil!
      text = result.sources.units.values.find { |unit| unit.canonical_absolute_path == text_path }.not_nil!
      whitelist = result.sources.units.values.find { |unit| unit.canonical_absolute_path == whitelist_path }.not_nil!

      direct_edges = result.sources.pinned_requires.select do |edge|
        edge.consumer == sanitize.key && edge.literal == "./policy/*"
      end
      direct_edges.map { |edge| result.sources.units[edge.target.not_nil!].canonical_absolute_path }.should eq([
        html_path,
        text_path,
        whitelist_path,
      ])
      direct_edges.each do |edge|
        edge.resolution.should eq(AdamasV2::PinnedRequireEdgeResolution::Resolved)
      end

      # html_sanitizer.cr requires ./whitelist before the remaining wildcard
      # leaves are visited. The already captured target must be reused.
      html_whitelist_edge = result.sources.pinned_requires.find do |edge|
        edge.consumer == html.key && edge.literal == "./whitelist"
      end.not_nil!
      text_edge = direct_edges[1]
      html_whitelist_edge.ordinal.should be < text_edge.ordinal
      result.sources.units[html_whitelist_edge.target.not_nil!].key.should eq(whitelist.key)
      ordered_units = result.sources.units.values.to_a.sort_by(&.discovery_ordinal)
      ordered_paths = ordered_units.map(&.canonical_absolute_path)
      html.discovery_ordinal.should be < whitelist.discovery_ordinal
      whitelist.discovery_ordinal.should be < text.discovery_ordinal
      ordered_paths.count(whitelist_path).should eq(1)

      ordinals = result.sources.local_requires.map(&.ordinal) + result.sources.pinned_requires.map(&.ordinal)
      ordinals = ordinals.sort
      ordinals.should eq(Array(UInt64).new(ordinals.size) { |index| index.to_u64 })
      result.sources.contains_pinned_sources?.should be_true
      result.readiness.should eq(AdamasV2::CompileReadiness::NotReady)
    ensure
      profile_workspace.remove
      workspace.remove
    end
  end

  it "preflights a wildcard batch before capturing any leaf when the unit budget is short" do
    workspace = CompileSessionSpecWorkspace.new
    profile_workspace = AdamasV2::SpecSupport::PinnedCrystalSourceWorkspace.new
    begin
      workspace.write("root.cr", "require \"sanitize\"\n1\n")
      environment = profile_workspace.load_profile.as(AdamasV2::PinnedCrystalSourceEnvironment)
      result, _, _ = run_compile_session(
        workspace,
        compile_session_budget(max_units: 4),
        pinned_configuration: environment,
        target: environment.target
      )

      policy_paths = [
        File.join(profile_workspace.pin_lib_root, "sanitize", "src", "policy", "html_sanitizer.cr"),
        File.join(profile_workspace.pin_lib_root, "sanitize", "src", "policy", "text.cr"),
        File.join(profile_workspace.pin_lib_root, "sanitize", "src", "policy", "whitelist.cr"),
      ]
      policy_paths.each do |path|
        result.sources.units.values.any? { |unit| unit.canonical_absolute_path == path }.should be_false
      end
      result.sources.pinned_requires.any? do |edge|
        edge.literal == "./policy/*" && edge.resolution == AdamasV2::PinnedRequireEdgeResolution::BudgetExceeded
      end.should be_true
      result.sources.closure_status.should eq(AdamasV2::SourceClosureStatus::BudgetExceeded)
      result.sources.contains_pinned_sources?.should be_true
      result.readiness.should eq(AdamasV2::CompileReadiness::NotReady)
    ensure
      profile_workspace.remove
      workspace.remove
    end
  end

  it "preflights the complete wildcard leaf batch against the require-edge budget" do
    workspace = CompileSessionSpecWorkspace.new
    profile_workspace = AdamasV2::SpecSupport::PinnedCrystalSourceWorkspace.new
    begin
      workspace.write("root.cr", "require \"sanitize\"\n1\n")
      environment = profile_workspace.load_profile.as(AdamasV2::PinnedCrystalSourceEnvironment)
      result, _, _ = run_compile_session(
        workspace,
        compile_session_budget(max_require_edges: 3),
        pinned_configuration: environment,
        target: environment.target
      )

      policy_paths = [
        File.join(profile_workspace.pin_lib_root, "sanitize", "src", "policy", "html_sanitizer.cr"),
        File.join(profile_workspace.pin_lib_root, "sanitize", "src", "policy", "text.cr"),
        File.join(profile_workspace.pin_lib_root, "sanitize", "src", "policy", "whitelist.cr"),
      ]
      policy_paths.each do |path|
        result.sources.units.values.any? { |unit| unit.canonical_absolute_path == path }.should be_false
      end
      result.sources.pinned_requires.any? do |edge|
        edge.literal == "./policy/*" && edge.resolution == AdamasV2::PinnedRequireEdgeResolution::BudgetExceeded
      end.should be_true
      result.sources.closure_status.should eq(AdamasV2::SourceClosureStatus::BudgetExceeded)
      result.sources.contains_pinned_sources?.should be_true
      result.readiness.should eq(AdamasV2::CompileReadiness::NotReady)
    ensure
      profile_workspace.remove
      workspace.remove
    end
  end

  it "preflights wildcard leaves against the depth budget without publishing a partial closure" do
    workspace = CompileSessionSpecWorkspace.new
    profile_workspace = AdamasV2::SpecSupport::PinnedCrystalSourceWorkspace.new
    begin
      workspace.write("root.cr", "require \"sanitize\"\n1\n")
      environment = profile_workspace.load_profile.as(AdamasV2::PinnedCrystalSourceEnvironment)
      result, _, _ = run_compile_session(
        workspace,
        compile_session_budget(max_dependency_depth: 1),
        pinned_configuration: environment,
        target: environment.target
      )

      policy_paths = [
        File.join(profile_workspace.pin_lib_root, "sanitize", "src", "policy", "html_sanitizer.cr"),
        File.join(profile_workspace.pin_lib_root, "sanitize", "src", "policy", "text.cr"),
        File.join(profile_workspace.pin_lib_root, "sanitize", "src", "policy", "whitelist.cr"),
      ]
      policy_paths.each do |path|
        result.sources.units.values.any? { |unit| unit.canonical_absolute_path == path }.should be_false
      end
      result.sources.pinned_requires.any? do |edge|
        edge.literal == "./policy/*" && edge.resolution == AdamasV2::PinnedRequireEdgeResolution::BudgetExceeded
      end.should be_true
      result.sources.closure_status.should eq(AdamasV2::SourceClosureStatus::BudgetExceeded)
      result.sources.contains_pinned_sources?.should be_true
      result.readiness.should eq(AdamasV2::CompileReadiness::NotReady)
    ensure
      profile_workspace.remove
      workspace.remove
    end
  end

  it "preflights wildcard leaves against the aggregate-byte budget as one batch" do
    workspace = CompileSessionSpecWorkspace.new
    profile_workspace = AdamasV2::SpecSupport::PinnedCrystalSourceWorkspace.new
    begin
      source = "require \"sanitize\"\n1\n"
      workspace.write("root.cr", source)
      environment = profile_workspace.load_profile.as(AdamasV2::PinnedCrystalSourceEnvironment)
      policy_paths = [
        File.join(profile_workspace.pin_lib_root, "sanitize", "src", "policy", "html_sanitizer.cr"),
        File.join(profile_workspace.pin_lib_root, "sanitize", "src", "policy", "text.cr"),
        File.join(profile_workspace.pin_lib_root, "sanitize", "src", "policy", "whitelist.cr"),
      ]
      sanitize_path = File.join(profile_workspace.pin_lib_root, "sanitize", "src", "sanitize.cr")
      policy_bytes = policy_paths.sum { |path| File.size(path) }
      aggregate_limit = source.bytesize.to_i64 + File.size(sanitize_path) + policy_bytes - 1_i64
      result, _, _ = run_compile_session(
        workspace,
        compile_session_budget(max_aggregate_bytes: aggregate_limit),
        pinned_configuration: environment,
        target: environment.target
      )

      policy_paths.each do |path|
        result.sources.units.values.any? { |unit| unit.canonical_absolute_path == path }.should be_false
      end
      result.sources.pinned_requires.any? do |edge|
        edge.literal == "./policy/*" && edge.resolution == AdamasV2::PinnedRequireEdgeResolution::BudgetExceeded
      end.should be_true
      result.sources.closure_status.should eq(AdamasV2::SourceClosureStatus::BudgetExceeded)
      result.sources.contains_pinned_sources?.should be_true
      result.readiness.should eq(AdamasV2::CompileReadiness::NotReady)
    ensure
      profile_workspace.remove
      workspace.remove
    end
  end

  it "shares unit and aggregate byte budgets across local and pinned graph edges" do
    workspace = CompileSessionSpecWorkspace.new
    profile_workspace = AdamasV2::SpecSupport::PinnedCrystalSourceWorkspace.new
    begin
      root_source = "require \"./local\"\nrequire \"sync/mutex\"\n1\n"
      local_source = "2\n"
      workspace.write("root.cr", root_source)
      workspace.write("local.cr", local_source)
      profile_result = profile_workspace.load_profile
      profile_result.should be_a(AdamasV2::PinnedCrystalSourceEnvironment)
      environment = profile_result.as(AdamasV2::PinnedCrystalSourceEnvironment)

      unit_limited, unit_provider, _ = run_compile_session(
        workspace,
        compile_session_budget(max_units: 2),
        pinned_configuration: environment,
        target: environment.target
      )
      unit_limited.sources.unit_count.should eq(2)
      unit_provider.capture_attempts.map(&.[:path]).should eq([
        workspace.absolute("root.cr"),
        workspace.absolute("local.cr"),
      ])
      unit_limited.sources.pinned_requires.size.should eq(1)
      unit_limited.sources.pinned_requires.first.literal.should eq("sync/mutex")
      unit_limited.sources.pinned_requires.first.ordinal.should eq(1_u64)
      unit_limited.sources.pinned_requires.first.resolution.should eq(AdamasV2::PinnedRequireEdgeResolution::BudgetExceeded)
      unit_limited.sources.local_requires.first.ordinal.should eq(0_u64)
      unit_limited.sources.require_edge_count.should eq(2)
      unit_limited.sources.contains_pinned_sources?.should be_true
      unit_limited.readiness.should eq(AdamasV2::CompileReadiness::NotReady)

      exact_local_bytes = root_source.bytesize.to_i64 + local_source.bytesize.to_i64
      byte_limited, byte_provider, _ = run_compile_session(
        workspace,
        compile_session_budget(max_aggregate_bytes: exact_local_bytes),
        pinned_configuration: environment,
        target: environment.target
      )
      byte_limited.sources.unit_count.should eq(2)
      byte_provider.capture_attempts.map(&.[:path]).should eq([
        workspace.absolute("root.cr"),
        workspace.absolute("local.cr"),
      ])
      byte_limited.sources.units.values.any? do |unit|
        unit.canonical_absolute_path == File.join(profile_workspace.pin_src_root, "sync", "mutex.cr")
      end.should be_false
      byte_limited.sources.pinned_requires.size.should eq(1)
      byte_limited.sources.pinned_requires.first.ordinal.should eq(1_u64)
      byte_limited.sources.pinned_requires.first.resolution.should eq(AdamasV2::PinnedRequireEdgeResolution::BudgetExceeded)
      byte_limited.sources.local_requires.first.ordinal.should eq(0_u64)
      byte_limited.sources.require_edge_count.should eq(2)
      byte_limited.sources.contains_pinned_sources?.should be_true
      byte_limited.readiness.should eq(AdamasV2::CompileReadiness::NotReady)
    ensure
      profile_workspace.remove
      workspace.remove
    end
  end

  it "fails closed on an explicit profile refusal without falling back to local-only capture" do
    workspace = CompileSessionSpecWorkspace.new
    profile_workspace = AdamasV2::SpecSupport::PinnedCrystalSourceWorkspace.new
    begin
      workspace.write("root.cr", "require \"sync/mutex\"\n1\n")
      File.write(profile_workspace.authority_path, "{}\n")
      profile_result = profile_workspace.load_profile
      profile_result.should be_a(AdamasV2::PinnedProfileRefusal)
      refusal = profile_result.as(AdamasV2::PinnedProfileRefusal)
      provider = RecordingFileSourceProvider.new(workspace.root)
      parser = RecordingSingleUnitParser.new

      result = AdamasV2::CompileSession.new(
        source_provider: provider,
        unit_parser: parser,
        budget: compile_session_budget,
        pinned_configuration: refusal
      ).run(root_path: workspace.absolute("root.cr"), target: AdamasV2::SpecSupport::PINNED_CRYSTAL_TARGET)

      provider.capture_attempts.should be_empty
      parser.calls.should be_empty
      result.sources.contains_pinned_sources?.should be_true
      result.sources.closure_status.should eq(AdamasV2::SourceClosureStatus::Rejected)
      result.readiness.should eq(AdamasV2::CompileReadiness::NotReady)
      result.diagnostics.first.code.should eq(AdamasV2::CompileDiagnosticCode::PinnedProfileRefusal)
      result.diagnostics.first.detail_code.should eq(refusal.code.to_s)
    ensure
      profile_workspace.remove
      workspace.remove
    end
  end

  it "refuses a mismatched explicit target before local capture or parsing" do
    workspace = CompileSessionSpecWorkspace.new
    profile_workspace = AdamasV2::SpecSupport::PinnedCrystalSourceWorkspace.new
    begin
      workspace.write("root.cr", "require \"sync/mutex\"\n1\n")
      profile_result = profile_workspace.load_profile
      profile_result.should be_a(AdamasV2::PinnedCrystalSourceEnvironment)
      environment = profile_result.as(AdamasV2::PinnedCrystalSourceEnvironment)
      provider = RecordingFileSourceProvider.new(workspace.root)
      parser = RecordingSingleUnitParser.new

      result = AdamasV2::CompileSession.new(
        source_provider: provider,
        unit_parser: parser,
        budget: compile_session_budget,
        pinned_configuration: environment
      ).run(root_path: workspace.absolute("root.cr"), target: "x86_64-unknown-linux-gnu")

      provider.capture_attempts.should be_empty
      parser.calls.should be_empty
      result.sources.contains_pinned_sources?.should be_true
      result.readiness.should eq(AdamasV2::CompileReadiness::NotReady)
      result.diagnostics.first.code.should eq(AdamasV2::CompileDiagnosticCode::PinnedTargetMismatch)
    ensure
      profile_workspace.remove
      workspace.remove
    end
  end

  it "refuses a configured profile when the requested target is missing" do
    workspace = CompileSessionSpecWorkspace.new
    profile_workspace = AdamasV2::SpecSupport::PinnedCrystalSourceWorkspace.new
    begin
      workspace.write("root.cr", "1\n")
      profile_result = profile_workspace.load_profile
      profile_result.should be_a(AdamasV2::PinnedCrystalSourceEnvironment)
      environment = profile_result.as(AdamasV2::PinnedCrystalSourceEnvironment)
      provider = RecordingFileSourceProvider.new(workspace.root)
      parser = RecordingSingleUnitParser.new

      result = AdamasV2::CompileSession.new(
        source_provider: provider,
        unit_parser: parser,
        budget: compile_session_budget,
        pinned_configuration: environment
      ).run(root_path: workspace.absolute("root.cr"))

      provider.capture_attempts.should be_empty
      parser.calls.should be_empty
      result.sources.contains_pinned_sources?.should be_true
      result.sources.closure_status.should eq(AdamasV2::SourceClosureStatus::Rejected)
      result.readiness.should eq(AdamasV2::CompileReadiness::NotReady)
      result.diagnostics.first.code.should eq(AdamasV2::CompileDiagnosticCode::PinnedTargetMismatch)
      result.diagnostics.first.detail_code.should eq("MissingTarget")
    ensure
      profile_workspace.remove
      workspace.remove
    end
  end

  it "marks a configured but absent pinned require as unresolved pinned participation" do
    workspace = CompileSessionSpecWorkspace.new
    profile_workspace = AdamasV2::SpecSupport::PinnedCrystalSourceWorkspace.new
    begin
      workspace.write("root.cr", "require \"unlisted_dependency\"\n1\n")
      profile_result = profile_workspace.load_profile
      profile_result.should be_a(AdamasV2::PinnedCrystalSourceEnvironment)
      environment = profile_result.as(AdamasV2::PinnedCrystalSourceEnvironment)

      result, provider, parser = run_compile_session(
        workspace,
        pinned_configuration: environment,
        target: environment.target
      )

      provider.capture_attempts.size.should eq(1)
      parser.calls.size.should eq(1)
      result.sources.pinned_requires.size.should eq(1)
      result.sources.pinned_requires.first.literal.should eq("unlisted_dependency")
      result.sources.pinned_requires.first.ordinal.should eq(0_u64)
      result.sources.pinned_requires.first.resolution.should eq(AdamasV2::PinnedRequireEdgeResolution::NotFound)
      result.sources.require_edge_count.should eq(1)
      result.sources.contains_pinned_sources?.should be_true
      result.sources.closure_status.should eq(AdamasV2::SourceClosureStatus::UnknownExternalDependency)
      result.readiness.should eq(AdamasV2::CompileReadiness::NotReady)
    ensure
      profile_workspace.remove
      workspace.remove
    end
  end
end
