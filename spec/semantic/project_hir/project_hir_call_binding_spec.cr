# Focused cross-unit project HIR specification.
require "../../spec_helper"
require "../../../src/adamas_v2"

private class ProjectHirSpecWorkspace
  getter root : String
  @owned : Bool = false
  @created_files : Array(String) = [] of String

  def initialize
    @root = ""
    32.times do
      candidate = File.join(
        Dir.tempdir,
        "adamas-v2-project-hir-s0-#{Process.pid}-#{Random::Secure.rand(UInt64)}"
      )
      begin
        # Dir.mkdir is the exclusive create. The random name only reduces
        # collisions; ownership comes from this successful atomic operation.
        Dir.mkdir(candidate, 0o700)
        @root = candidate
        @owned = true
        break
      rescue ex : File::AlreadyExistsError
        next
      end
    end
    raise IO::Error.new("could not create an exclusive HIR fixture directory") unless @owned
  end

  def write(name : String, bytes : String) : Nil
    unless ["main.cr", "lib.cr", "leaf.cr"].includes?(name)
      raise ArgumentError.new("fixture name is outside the owned workspace")
    end
    unless @owned && !File.symlink?(@root) && Dir.exists?(@root)
      raise ArgumentError.new("fixture workspace is not owned")
    end
    @created_files << name unless @created_files.includes?(name)
    File.write(File.join(@root, name), bytes)
  end

  def path(name : String) : String
    unless ["main.cr", "lib.cr", "leaf.cr"].includes?(name)
      raise ArgumentError.new("fixture name is outside the owned workspace")
    end
    File.expand_path(name, @root)
  end

  def remove : Nil
    return unless @owned
    if File.symlink?(@root) || !Dir.exists?(@root)
      raise IO::Error.new("owned HIR fixture directory changed identity")
    end
    @created_files.each do |name|
      path = File.join(@root, name)
      if File.symlink?(path) || File.file?(path)
        File.delete(path)
      elsif File.exists?(path)
        raise IO::Error.new("unexpected entry in owned HIR fixture directory")
      end
    end
    # Dir.delete refuses unknown leftovers; no recursive deletion is used.
    Dir.delete(@root)
    @owned = false
  end
end

private def project_hir_budget : AdamasV2::ProjectNominalIndexBudget
  AdamasV2::ProjectNominalIndexBudget.new(
    max_units: 4,
    max_nodes: 4_000_i64,
    max_require_edges: 4_i64,
    max_events: 4_000_i64,
    max_unit_depth: 2,
    max_ast_depth: 128,
    max_total_source_bytes: 16_384_i64
  )
end

private def project_hir_capture(workspace : ProjectHirSpecWorkspace)
  provider = AdamasV2::FileSourceProvider.new(
    project_root: workspace.root,
    workspace_id: "project-hir-shared-workspace",
    resolution_root_id: "project-hir-shared-resolution-root"
  )
  budget = AdamasV2::CompileSessionBudget.new(
    max_units: 4,
    max_require_edges: 4_i64,
    max_dependency_depth: 2,
    max_file_bytes: 16_384_i64,
    max_aggregate_bytes: 32_768_i64,
    parse_budget: AdamasV2::ParseBudget.new(max_nesting: 32, max_nodes: 4_000, max_ast_depth: 128)
  )
  AdamasV2::CompileSession.new(
    source_provider: provider,
    unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
    budget: budget
  ).run(root_path: workspace.path("main.cr"))
end

private def project_hir_main_key(parsed : AdamasV2::ParsedSourceSnapshot) : AdamasV2::SourceUnitKey
  parsed.sources.units.values.find { |unit| unit.key.uri.ends_with?("/main.cr") }.not_nil!.key
end

private def project_hir_lib_key(parsed : AdamasV2::ParsedSourceSnapshot) : AdamasV2::SourceUnitKey
  parsed.sources.units.values.find { |unit| unit.key.uri.ends_with?("/lib.cr") }.not_nil!.key
end

private def project_hir_reversed_parse_order(parsed : AdamasV2::ParsedSourceSnapshot) : AdamasV2::ParsedSourceSnapshot
  reversed = {} of AdamasV2::SourceUnitKey => AdamasV2::ParseResult
  parses = parsed.parses
  parses.keys.reverse_each { |key| reversed[key] = parses[key] }
  AdamasV2::ParsedSourceSnapshot.new(parsed.sources, reversed, parsed.diagnostics, parsed.readiness)
end

private def project_hir_expect_complete_capture(
  parsed : AdamasV2::ParsedSourceSnapshot,
  unit_count : Int32,
  require_edge_count : Int32,
) : Nil
  parsed.readiness.ready_for_semantic_phase?.should be_true
  parsed.diagnostic_count.should eq(0)
  parsed.sources.closure_status.captured_for_local_profile?.should be_true
  parsed.sources.capture_status.stable?.should be_true
  parsed.sources.contains_pinned_sources?.should be_false
  parsed.sources.units.size.should eq(unit_count)
  parsed.parses.size.should eq(unit_count)
  parsed.sources.local_requires.size.should eq(require_edge_count)
  parsed.parses.values.each { |parse| parse.status.should eq(AdamasV2::ParseStatus::Complete) }
end

private def project_hir_main_receiver_ref(parsed : AdamasV2::ParsedSourceSnapshot) : AdamasV2::NodeRef
  main_key = project_hir_main_key(parsed)
  tree = parsed.parses[main_key].tree.not_nil!
  call = tree.resolve(tree.resolve(tree.root).children.last)
  call.children.first
end

private def project_hir_tree_has_name?(tree : AdamasV2::SyntaxTree, ref : AdamasV2::NodeRef, expected : String) : Bool
  node = tree.resolve(ref)
  return true if node.name == expected
  node.children.any? { |child| project_hir_tree_has_name?(tree, child, expected) }
end

describe "bounded cross-unit HIR receiver binding" do
  it "changes the cold imported result identity and rejects A's live handle in B" do
    workspace = ProjectHirSpecWorkspace.new
    begin
      workspace.write("main.cr", "require \"./lib\"\nHirProbeBox.answer()\n")
      workspace.write("lib.cr", <<-CR)
        class HirProbeResultA
        end
        class HirProbeResultB
        end
        class HirProbeBox
          def self.answer : HirProbeResultA
            HirProbeResultA.new
          end
        end
        CR
      cold_a = project_hir_capture(workspace)
      result_a = AdamasV2::ProjectHirCallBindingIndex.build(cold_a, project_hir_budget)
      result_a.should be_a(AdamasV2::ProjectHirCallBindingIndex)
      index_a = result_a.as(AdamasV2::ProjectHirCallBindingIndex)
      index_a.bindings.size.should eq(1)
      binding_a = index_a.bindings.first

      workspace.write("lib.cr", <<-CR)
        class HirProbeResultA
        end
        class HirProbeResultB
        end
        class HirProbeBox
          def self.answer : HirProbeResultB
            HirProbeResultB.new
          end
        end
        CR
      cold_b = project_hir_capture(workspace)
      result_b = AdamasV2::ProjectHirCallBindingIndex.build(cold_b, project_hir_budget)
      result_b.should be_a(AdamasV2::ProjectHirCallBindingIndex)
      index_b = result_b.as(AdamasV2::ProjectHirCallBindingIndex)
      index_b.bindings.size.should eq(1)
      binding_b = index_b.bindings.first

      project_hir_main_key(cold_a).should eq(project_hir_main_key(cold_b))
      binding_a.owner_type.should eq(binding_b.owner_type)
      binding_a.method_name.should eq(binding_b.method_name)
      binding_a.declared_result_type.should_not eq(binding_b.declared_result_type)
      binding_a.declared_result_type.qualified_names.should eq(["HirProbeResultA"])
      binding_b.declared_result_type.qualified_names.should eq(["HirProbeResultB"])

      call_a = binding_a.call
      index_a.resolve_node(call_a).kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      expect_raises(ArgumentError) { index_b.inventory.sources.handle(call_a.source_ref) }
      expect_raises(ArgumentError) { index_b.resolve_node(call_a) }
    ensure
      workspace.remove
    end
  end

  it "indexes transitive multi-method closures and root calls independent of parse-map order" do
    workspace = ProjectHirSpecWorkspace.new
    begin
      workspace.write("main.cr", <<-CR)
        require "./lib"
        require "./leaf"
        HirProbeBox.first()
        HirProbeBox.second()
        HirProbeOtherBox.third()
        CR
      workspace.write("lib.cr", <<-CR)
        require "./leaf"
        class HirProbeResultA
        end
        class HirProbeBox
          def self.first : HirProbeResultA
            HirProbeResultA.new
          end
          def self.second : HirProbeResultB
            HirProbeResultB.new
          end
        end
        CR
      workspace.write("leaf.cr", <<-CR)
        class HirProbeResultB
        end
        class HirProbeOtherBox
          def self.third : HirProbeResultB
            HirProbeResultB.new
          end
        end
        CR

      parsed = project_hir_capture(workspace)
      project_hir_expect_complete_capture(parsed, 3, 3)

      normal_result = AdamasV2::ProjectHirCallBindingIndex.build(parsed, project_hir_budget)
      normal_result.should be_a(AdamasV2::ProjectHirCallBindingIndex)
      normal = normal_result.as(AdamasV2::ProjectHirCallBindingIndex)
      method_identities = normal.inventory.methods.map do |method|
        "#{method.owner_type.qualified_names.first}.#{method.method_name}->#{method.declared_result_type.qualified_names.first}"
      end
      method_identities.should eq([
        "HirProbeOtherBox.third->HirProbeResultB",
        "HirProbeBox.first->HirProbeResultA",
        "HirProbeBox.second->HirProbeResultB",
      ])
      binding_identities = normal.bindings.map do |binding|
        "#{binding.owner_type.qualified_names.first}.#{binding.method_name}->#{binding.declared_result_type.qualified_names.first}"
      end
      binding_identities.should eq([
        "HirProbeBox.first->HirProbeResultA",
        "HirProbeBox.second->HirProbeResultB",
        "HirProbeOtherBox.third->HirProbeResultB",
      ])
      normal.bindings.all? { |binding| binding.call.source_ref.unit_key.uri.ends_with?("/main.cr") }.should be_true

      reversed_parsed = project_hir_reversed_parse_order(parsed)
      reversed_result = AdamasV2::ProjectHirCallBindingIndex.build(reversed_parsed, project_hir_budget)
      reversed_result.should be_a(AdamasV2::ProjectHirCallBindingIndex)
      reversed = reversed_result.as(AdamasV2::ProjectHirCallBindingIndex)
      reversed.inventory.methods.map do |method|
        "#{method.owner_type.qualified_names.first}.#{method.method_name}->#{method.declared_result_type.qualified_names.first}"
      end.should eq(method_identities)
      reversed.bindings.map do |binding|
        "#{binding.owner_type.qualified_names.first}.#{binding.method_name}->#{binding.declared_result_type.qualified_names.first}"
      end.should eq(binding_identities)
    ensure
      workspace.remove
    end
  end

  it "returns an empty ordered binding index when the root contains no receiver calls" do
    workspace = ProjectHirSpecWorkspace.new
    begin
      workspace.write("main.cr", "require \"./lib\"\n")
      workspace.write("lib.cr", <<-CR)
        class HirProbeResultA
        end
        class HirProbeBox
          def self.answer : HirProbeResultA
            HirProbeResultA.new
          end
        end
        CR

      parsed = project_hir_capture(workspace)
      project_hir_expect_complete_capture(parsed, 2, 1)
      result = AdamasV2::ProjectHirCallBindingIndex.build(parsed, project_hir_budget)
      result.should be_a(AdamasV2::ProjectHirCallBindingIndex)
      index = result.as(AdamasV2::ProjectHirCallBindingIndex)
      index.bindings.should be_empty
      index.inventory.methods.map(&.method_name).should eq(["answer"])
    ensure
      workspace.remove
    end
  end

  it "refuses missing methods, duplicate signatures, unsupported call arity, and method parameters" do
    workspace = ProjectHirSpecWorkspace.new
    begin
      workspace.write("lib.cr", <<-CR)
        class HirProbeResultA
        end
        class HirProbeBox
          def self.answer : HirProbeResultA
            HirProbeResultA.new
          end
        end
        CR

      workspace.write("main.cr", "require \"./lib\"\nHirProbeBox.missing()\n")
      missing_parsed = project_hir_capture(workspace)
      project_hir_expect_complete_capture(missing_parsed, 2, 1)
      missing_method = AdamasV2::ProjectHirCallBindingIndex.build(missing_parsed, project_hir_budget)
      missing_method.should be_a(AdamasV2::ProjectHirRejected)
      missing_rejection = missing_method.as(AdamasV2::ProjectHirRejected)
      missing_rejection.code.should eq("UnresolvedCrossUnitCall")
      missing_rejection.message.should eq("explicit receiver has no unique captured direct method")

      workspace.write("main.cr", "require \"./lib\"\nHirProbeBox.answer(1)\n")
      wrong_call_parsed = project_hir_capture(workspace)
      project_hir_expect_complete_capture(wrong_call_parsed, 2, 1)
      wrong_call_arity = AdamasV2::ProjectHirCallBindingIndex.build(wrong_call_parsed, project_hir_budget)
      wrong_call_arity.should be_a(AdamasV2::ProjectHirRejected)
      wrong_call_rejection = wrong_call_arity.as(AdamasV2::ProjectHirRejected)
      wrong_call_rejection.code.should eq("UnsupportedCrossUnitHirShape")
      wrong_call_rejection.message.should eq("HIR S0 accepts only a direct zero-argument parenthesized receiver call")

      workspace.write("main.cr", "require \"./lib\"\nHirProbeBox.answer()\n")
      workspace.write("lib.cr", <<-CR)
        class HirProbeResultA
        end
        class HirProbeBox
          def self.answer(value : Int32) : HirProbeResultA
            HirProbeResultA.new
          end
        end
        CR
      wrong_method_parsed = project_hir_capture(workspace)
      project_hir_expect_complete_capture(wrong_method_parsed, 2, 1)
      wrong_method_arity = AdamasV2::ProjectHirCallBindingIndex.build(wrong_method_parsed, project_hir_budget)
      wrong_method_arity.should be_a(AdamasV2::ProjectHirRejected)
      wrong_method_rejection = wrong_method_arity.as(AdamasV2::ProjectHirRejected)
      wrong_method_rejection.code.should eq("UnsupportedCrossUnitHirShape")
      wrong_method_rejection.message.should eq("method inventory requires one direct zero-argument self method")

      workspace.write("lib.cr", <<-CR)
        class HirProbeResultA
        end
        class HirProbeBox
          def self.answer : HirProbeResultA
            HirProbeResultA.new
          end
          def self.answer : HirProbeResultA
            HirProbeResultA.new
          end
        end
        CR
      duplicate_parsed = project_hir_capture(workspace)
      project_hir_expect_complete_capture(duplicate_parsed, 2, 1)
      duplicate_signature = AdamasV2::ProjectHirCallBindingIndex.build(duplicate_parsed, project_hir_budget)
      duplicate_signature.should be_a(AdamasV2::ProjectHirRejected)
      duplicate_rejection = duplicate_signature.as(AdamasV2::ProjectHirRejected)
      duplicate_rejection.code.should eq("UnsupportedCrossUnitHirShape")
      duplicate_rejection.message.should eq("method inventory contains a duplicate direct signature")
    ensure
      workspace.remove
    end
  end

  it "continues to refuse top-level receiver calls in dependency units" do
    workspace = ProjectHirSpecWorkspace.new
    begin
      workspace.write("main.cr", "require \"./lib\"\n")
      workspace.write("lib.cr", <<-CR)
        class HirProbeResultA
        end
        class HirProbeBox
          def self.answer : HirProbeResultA
            HirProbeResultA.new
          end
        end
        HirProbeBox.answer()
        CR
      parsed = project_hir_capture(workspace)
      project_hir_expect_complete_capture(parsed, 2, 1)
      result = AdamasV2::ProjectHirCallBindingIndex.build(parsed, project_hir_budget)
      result.should be_a(AdamasV2::ProjectHirRejected)
      rejection = result.as(AdamasV2::ProjectHirRejected)
      rejection.code.should eq("UnsupportedCrossUnitHirShape")
      rejection.message.should eq("HIR S0 refuses unsupported top-level declarations or expressions")
    ensure
      workspace.remove
    end
  end

  it "rejects a forged Ready snapshot whose parse revision differs from its captured unit" do
    workspace = ProjectHirSpecWorkspace.new
    begin
      workspace.write("main.cr", "require \"./lib\"\nHirProbeBox.answer()\n")
      workspace.write("lib.cr", <<-CR)
        class HirProbeResultA
        end
        class HirProbeResultB
        end
        class HirProbeBox
          def self.answer : HirProbeResultA
            HirProbeResultA.new
          end
        end
        CR
      parsed = project_hir_capture(workspace)
      root_key = project_hir_main_key(parsed)
      root_unit = parsed.sources.units[root_key]
      forged_revision = AdamasV2::SourceRevision.capture(root_key, "class NotTheCapturedRevision\nend\n".to_slice)
      forged_parse = AdamasV2::Parser.new(forged_revision).parse
      forged_parses = parsed.parses
      forged_parses[root_key] = forged_parse
      forged_ready = AdamasV2::ParsedSourceSnapshot.new(
        parsed.sources,
        forged_parses,
        ([] of AdamasV2::CompileDiagnostic),
        AdamasV2::CompileReadiness::ReadyForSemanticPhase
      )

      result = AdamasV2::ProjectHirCallBindingIndex.build(forged_ready, project_hir_budget)
      result.should be_a(AdamasV2::ProjectHirRejected)
      root_unit.revision.id.should_not eq(forged_revision.id)
    ensure
      workspace.remove
    end
  end

  it "rejects a forged Ready snapshot with a missing captured-unit parse" do
    workspace = ProjectHirSpecWorkspace.new
    begin
      workspace.write("main.cr", "require \"./lib\"\nHirProbeBox.answer()\n")
      workspace.write("lib.cr", <<-CR)
        class HirProbeResultA
        end
        class HirProbeResultB
        end
        class HirProbeBox
          def self.answer : HirProbeResultA
            HirProbeResultA.new
          end
        end
        CR
      parsed = project_hir_capture(workspace)
      missing_parses = parsed.parses
      missing_parses.delete(project_hir_lib_key(parsed))
      forged_ready = AdamasV2::ParsedSourceSnapshot.new(
        parsed.sources,
        missing_parses,
        ([] of AdamasV2::CompileDiagnostic),
        AdamasV2::CompileReadiness::ReadyForSemanticPhase
      )

      result = AdamasV2::ProjectHirCallBindingIndex.build(forged_ready, project_hir_budget)
      result.should be_a(AdamasV2::ProjectHirRejected)
    ensure
      workspace.remove
    end
  end

  it "refuses unsupported top-level declarations and direct method overloads" do
    workspace = ProjectHirSpecWorkspace.new
    begin
      workspace.write("main.cr", "require \"./lib\"\nHirProbeBox.answer()\nmodule Extra\nend\n")
      workspace.write("lib.cr", <<-CR)
        class HirProbeResultA
        end
        class HirProbeResultB
        end
        class HirProbeBox
          def self.answer : HirProbeResultA
            HirProbeResultA.new
          end
        end
        CR
      unsupported_top_level = AdamasV2::ProjectHirCallBindingIndex.build(
        project_hir_capture(workspace), project_hir_budget
      )
      unsupported_top_level.should be_a(AdamasV2::ProjectHirRejected)

      workspace.write("main.cr", "require \"./lib\"\nHirProbeBox.answer()\n")
      workspace.write("lib.cr", <<-CR)
        class HirProbeResultA
        end
        class HirProbeResultB
        end
        class HirProbeBox
          def self.answer : HirProbeResultA
            HirProbeResultA.new
          end
          def self.answer : HirProbeResultB
            HirProbeResultB.new
          end
        end
        CR
      overloaded = AdamasV2::ProjectHirCallBindingIndex.build(
        project_hir_capture(workspace), project_hir_budget
      )
      overloaded.should be_a(AdamasV2::ProjectHirRejected)
    ensure
      workspace.remove
    end
  end

  it "keeps nominal-body local execution outside the current call-binding HIR shape" do
    workspace = ProjectHirSpecWorkspace.new
    begin
      workspace.write("main.cr", "require \"./lib\"\nHirProbeBox.answer()\n")
      workspace.write("lib.cr", <<-CR)
        class HirProbeResultA
        end
        class HirProbeBox
          cached_value = 1
          def self.answer : HirProbeResultA
            HirProbeResultA.new
          end
        end
        CR

      parsed = project_hir_capture(workspace)
      parsed.parses.values.each do |parse|
        parse.status.should eq(AdamasV2::ParseStatus::Complete), parse.issue.try(&.message)
      end
      result = AdamasV2::ProjectHirCallBindingIndex.build(parsed, project_hir_budget)
      result.should be_a(AdamasV2::ProjectHirRejected)
    ensure
      workspace.remove
    end
  end

  it "refuses a reopened root nominal instead of choosing one contribution" do
    workspace = ProjectHirSpecWorkspace.new
    begin
      workspace.write("main.cr", "require \"./lib\"\nHirProbeBox.answer()\n")
      workspace.write("lib.cr", <<-CR)
        class HirProbeResultA
        end
        class HirProbeResultB
        end
        class HirProbeBox
          def self.answer : HirProbeResultA
            HirProbeResultA.new
          end
        end
        class HirProbeBox
        end
        CR
      result = AdamasV2::ProjectHirCallBindingIndex.build(
        project_hir_capture(workspace), project_hir_budget
      )
      result.should be_a(AdamasV2::ProjectHirRejected)
    ensure
      workspace.remove
    end
  end

  it "rejects an absent root receiver path instead of using its spelling as identity" do
    workspace = ProjectHirSpecWorkspace.new
    begin
      workspace.write("main.cr", "require \"./lib\"\nMissing.answer()\n")
      workspace.write("lib.cr", <<-CR)
        class HirProbeResultA
        end
        class HirProbeResultB
        end
        class HirProbeBox
          def self.answer : HirProbeResultA
            HirProbeResultA.new
          end
        end
        CR
      result = AdamasV2::ProjectHirCallBindingIndex.build(
        project_hir_capture(workspace), project_hir_budget
      )
      result.should be_a(AdamasV2::ProjectHirRejected)
    ensure
      workspace.remove
    end
  end

  it "refuses an incomplete imported parse instead of constructing an empty HIR" do
    workspace = ProjectHirSpecWorkspace.new
    begin
      workspace.write("main.cr", "require \"./lib\"\nHirProbeBox.answer()\n")
      workspace.write("lib.cr", "class HirProbeBox\n")
      parsed = project_hir_capture(workspace)
      parsed.parses[project_hir_lib_key(parsed)].status.should eq(AdamasV2::ParseStatus::Rejected)
      result = AdamasV2::ProjectHirCallBindingIndex.build(parsed, project_hir_budget)
      result.should be_a(AdamasV2::ProjectHirRejected)
    ensure
      workspace.remove
    end
  end

  it "returns Unknown for a receiver path shadowed by an unresolved nested declaration" do
    workspace = ProjectHirSpecWorkspace.new
    begin
      workspace.write("main.cr", "require \"./lib\"\nHirProbeBox.answer()\n")
      workspace.write("lib.cr", <<-CR)
        class HirProbeResultA
        end
        class HirProbeResultB
        end
        class HirProbeBox
          def self.answer : HirProbeResultA
            HirProbeResultA.new
          end
        end
        class HirProbeBox::Nested
        end
        CR
      parsed = project_hir_capture(workspace)
      parsed.parses.values.each { |parse| parse.status.should eq(AdamasV2::ParseStatus::Complete) }
      main_key = project_hir_main_key(parsed)
      tree = parsed.parses[main_key].tree.not_nil!
      call = tree.resolve(tree.resolve(tree.root).children.last)
      receiver_ref = call.children.first
      unit = parsed.sources.units[main_key]
      sources = AdamasV2::ProjectHirSourceSnapshot.capture(parsed, project_hir_budget)
      sources.should be_a(AdamasV2::ProjectHirSourceSnapshot)
      source_snapshot = sources.as(AdamasV2::ProjectHirSourceSnapshot)
      query = source_snapshot.nominal_path(
        AdamasV2::ProjectNominalNodeRef.new(main_key, unit.revision, tree.arena_id, receiver_ref)
      )
      query.should be_a(AdamasV2::ProjectHirNominalPathUnknown)
      query.as(AdamasV2::ProjectHirNominalPathUnknown).source_result.should be_a(
        AdamasV2::ProjectNominalPathUnknown
      )
      AdamasV2::ProjectHirCallBindingIndex.build(parsed, project_hir_budget).should be_a(AdamasV2::ProjectHirRejected)
    ensure
      workspace.remove
    end
  end

  it "rejects foreign-arena and out-of-range node references before issuing handles" do
    workspace = ProjectHirSpecWorkspace.new
    begin
      workspace.write("main.cr", "require \"./lib\"\nHirProbeBox.answer()\n")
      workspace.write("lib.cr", <<-CR)
        class HirProbeResultA
        end
        class HirProbeResultB
        end
        class HirProbeBox
          def self.answer : HirProbeResultA
            HirProbeResultA.new
          end
        end
        CR
      parsed = project_hir_capture(workspace)
      main_key = project_hir_main_key(parsed)
      unit = parsed.sources.units[main_key]
      tree = parsed.parses[main_key].tree.not_nil!
      sources = AdamasV2::ProjectHirSourceSnapshot.capture(parsed, project_hir_budget).as(AdamasV2::ProjectHirSourceSnapshot)

      foreign_arena = AdamasV2::ArenaId.create(unit.revision, "foreign-hir-test")
      foreign_ref = AdamasV2::ProjectNominalNodeRef.new(
        main_key, unit.revision, foreign_arena, AdamasV2::NodeRef.new(foreign_arena, 0_i64)
      )
      expect_raises(ArgumentError) { sources.handle(foreign_ref) }

      out_of_range_ref = AdamasV2::ProjectNominalNodeRef.new(
        main_key, unit.revision, tree.arena_id,
        AdamasV2::NodeRef.new(tree.arena_id, tree.node_count)
      )
      expect_raises(ArgumentError) { sources.handle(out_of_range_ref) }
    ensure
      workspace.remove
    end
  end

  it "refuses abstract and non-class receiver owners in this bounded slice" do
    workspace = ProjectHirSpecWorkspace.new
    begin
      workspace.write("main.cr", "require \"./lib\"\nHirProbeBox.answer()\n")
      ["struct HirProbeBox", "abstract class HirProbeBox"].each do |owner_header|
        workspace.write("lib.cr", <<-CR)
          class HirProbeResultA
          end
          class HirProbeResultB
          end
          #{owner_header}
            def self.answer : HirProbeResultA
              HirProbeResultA.new
            end
          end
          CR
        parsed = project_hir_capture(workspace)
        parsed.parses.values.each { |parse| parse.status.should eq(AdamasV2::ParseStatus::Complete) }
        result = AdamasV2::ProjectHirCallBindingIndex.build(parsed, project_hir_budget)
        result.should be_a(AdamasV2::ProjectHirRejected)
      end
    ensure
      workspace.remove
    end
  end

  it "preserves Found, Unknown, Absent, and InvalidReference as typed HIR lookup results" do
    workspace = ProjectHirSpecWorkspace.new
    begin
      workspace.write("main.cr", "require \"./lib\"\nHirProbeBox.answer()\n")
      workspace.write("lib.cr", <<-CR)
        class HirProbeResultA
        end
        class HirProbeResultB
        end
        class HirProbeBox
          def self.answer : HirProbeResultA
            HirProbeResultA.new
          end
        end
        CR
      found_parsed = project_hir_capture(workspace)
      found_sources = AdamasV2::ProjectHirSourceSnapshot.capture(
        found_parsed, project_hir_budget
      ).as(AdamasV2::ProjectHirSourceSnapshot)
      main_key = project_hir_main_key(found_parsed)
      main_unit = found_parsed.sources.units[main_key]
      main_tree = found_parsed.parses[main_key].tree.not_nil!
      receiver_ref = project_hir_main_receiver_ref(found_parsed)
      found = found_sources.nominal_path(
        AdamasV2::ProjectNominalNodeRef.new(main_key, main_unit.revision, main_tree.arena_id, receiver_ref)
      )
      found.should be_a(AdamasV2::ProjectHirNominalPathFound)
      found.state.should eq(AdamasV2::ProjectHirNominalLookupState::Found)

      foreign_arena = AdamasV2::ArenaId.create(main_unit.revision, "foreign-hir-lookup")
      foreign_ref = AdamasV2::ProjectNominalNodeRef.new(
        main_key, main_unit.revision, foreign_arena,
        AdamasV2::NodeRef.new(foreign_arena, 0_i64)
      )
      invalid = found_sources.nominal_path(foreign_ref)
      invalid.should be_a(AdamasV2::ProjectHirNominalPathInvalidReference)
      invalid.state.should eq(AdamasV2::ProjectHirNominalLookupState::InvalidReference)

      workspace.write("lib.cr", <<-CR)
        class HirProbeResultA
        end
        class HirProbeResultB
        end
        class HirProbeBox
          def self.answer : HirProbeResultA
            HirProbeResultA.new
          end
        end
        class HirProbeBox::Nested
        end
        CR
      unknown_parsed = project_hir_capture(workspace)
      unknown_sources = AdamasV2::ProjectHirSourceSnapshot.capture(
        unknown_parsed, project_hir_budget
      ).as(AdamasV2::ProjectHirSourceSnapshot)
      unknown_key = project_hir_main_key(unknown_parsed)
      unknown_unit = unknown_parsed.sources.units[unknown_key]
      unknown_tree = unknown_parsed.parses[unknown_key].tree.not_nil!
      unknown = unknown_sources.nominal_path(
        AdamasV2::ProjectNominalNodeRef.new(
          unknown_key, unknown_unit.revision, unknown_tree.arena_id,
          project_hir_main_receiver_ref(unknown_parsed)
        )
      )
      unknown.should be_a(AdamasV2::ProjectHirNominalPathUnknown)
      unknown.state.should eq(AdamasV2::ProjectHirNominalLookupState::Unknown)
      unknown_build = AdamasV2::ProjectHirCallBindingIndex.build(unknown_parsed, project_hir_budget)
      unknown_build.should be_a(AdamasV2::ProjectHirRejected)
      unknown_build.as(AdamasV2::ProjectHirRejected).nominal_lookup.should be_a(
        AdamasV2::ProjectHirNominalPathUnknown
      )

      workspace.write("main.cr", "require \"./lib\"\nHirProbeMissing.answer()\n")
      absent_parsed = project_hir_capture(workspace)
      absent_sources = AdamasV2::ProjectHirSourceSnapshot.capture(
        absent_parsed, project_hir_budget
      ).as(AdamasV2::ProjectHirSourceSnapshot)
      absent_key = project_hir_main_key(absent_parsed)
      absent_unit = absent_parsed.sources.units[absent_key]
      absent_tree = absent_parsed.parses[absent_key].tree.not_nil!
      absent = absent_sources.nominal_path(
        AdamasV2::ProjectNominalNodeRef.new(
          absent_key, absent_unit.revision, absent_tree.arena_id,
          project_hir_main_receiver_ref(absent_parsed)
        )
      )
      absent.should be_a(AdamasV2::ProjectHirNominalPathAbsent)
      absent.state.should eq(AdamasV2::ProjectHirNominalLookupState::Absent)
      absent_query = absent.as(AdamasV2::ProjectHirNominalPathAbsent)
      absent_query.source_result.should be_a(
        AdamasV2::ProjectNominalPathAbsentWithinCapturedProjectInventory
      )
      absent_query.source_result.queried_names.should eq(["HirProbeMissing"])

      # The direct missing-path query is Absent, but the builder first scans
      # the still-open nested Box fixture and refuses on its earlier Unknown.
      absent_build = AdamasV2::ProjectHirCallBindingIndex.build(absent_parsed, project_hir_budget)
      absent_build.should be_a(AdamasV2::ProjectHirRejected)
      inventory_first = absent_build.as(AdamasV2::ProjectHirRejected)
      inventory_first.code.should eq("NominalLookupUnknown")
      inventory_unknown = inventory_first.nominal_lookup.not_nil!
      inventory_unknown.should be_a(AdamasV2::ProjectHirNominalPathUnknown)
      inventory_unknown_result = inventory_unknown.as(AdamasV2::ProjectHirNominalPathUnknown).source_result
      inventory_unknown_result.reasons.empty?.should be_false
      source_unit_keys = inventory_unknown_result.source_refs.map(&.unit_key)
      source_unit_keys.empty?.should be_false
      source_unit_keys.all? { |unit_key| unit_key == project_hir_lib_key(absent_parsed) }.should be_true
    ensure
      workspace.remove
    end
  end

  it "preserves a builder Absent result when the captured library is closed for that path" do
    workspace = ProjectHirSpecWorkspace.new
    begin
      workspace.write("main.cr", "require \"./lib\"\nHirProbeMissing.answer()\n")
      workspace.write("lib.cr", <<-CR)
        class HirProbeResultA
        end
        class HirProbeResultB
        end
        class HirProbeBox
          def self.answer : HirProbeResultA
            HirProbeResultA.new
          end
        end
        CR
      parsed = project_hir_capture(workspace)
      parsed.parses.values.each { |parse| parse.status.should eq(AdamasV2::ParseStatus::Complete) }

      result = AdamasV2::ProjectHirCallBindingIndex.build(parsed, project_hir_budget)
      result.should be_a(AdamasV2::ProjectHirRejected)
      rejection = result.as(AdamasV2::ProjectHirRejected)
      rejection.code.should eq("NominalLookupAbsent")
      lookup = rejection.nominal_lookup.not_nil!
      lookup.should be_a(AdamasV2::ProjectHirNominalPathAbsent)
      absent = lookup.as(AdamasV2::ProjectHirNominalPathAbsent)
      absent.state.should eq(AdamasV2::ProjectHirNominalLookupState::Absent)
      absent.source_result.queried_names.should eq(["HirProbeMissing"])
    ensure
      workspace.remove
    end
  end

  it "takes the declared result key from the annotation without inferring body type" do
    workspace = ProjectHirSpecWorkspace.new
    begin
      workspace.write("main.cr", "require \"./lib\"\nHirProbeBox.answer()\n")
      # This parse-only fixture deliberately disagrees with the annotation.
      # It tests provenance only; it does not claim Crystal typechecks or runs.
      workspace.write("lib.cr", <<-CR)
        class HirProbeResultA
        end
        class HirProbeResultB
        end
        class HirProbeBox
          def self.answer : HirProbeResultA
            HirProbeResultB.new
          end
        end
        CR
      parsed = project_hir_capture(workspace)
      parsed.parses.values.each { |parse| parse.status.should eq(AdamasV2::ParseStatus::Complete) }
      result = AdamasV2::ProjectHirCallBindingIndex.build(parsed, project_hir_budget)
      result.should be_a(AdamasV2::ProjectHirCallBindingIndex)
      index = result.as(AdamasV2::ProjectHirCallBindingIndex)
      binding = index.bindings.first
      binding.declared_result_type.qualified_names.should eq(["HirProbeResultA"])
      binding.method.declared_result_type.qualified_names.should eq(["HirProbeResultA"])

      body_ref = binding.method.body.source_ref
      body_tree = index.inventory.sources.tree_for(body_ref.unit_key)
      project_hir_tree_has_name?(body_tree, body_ref.node_ref, "HirProbeResultB").should be_true
    ensure
      workspace.remove
    end
  end

  it "keeps an explicit-result typed block method parser-complete but outside the receiver-method HIR shape" do
    workspace = ProjectHirSpecWorkspace.new
    begin
      workspace.write("main.cr", "require \"./lib\"\nHirTypedBlockHost.parse()\n")
      workspace.write("lib.cr", <<-CR)
        class HirTypedBlockHost
          def parse(&callback : -> NodeRef) : Int32
            0
          end
        end
        CR

      parsed = project_hir_capture(workspace)
      parsed.parses.values.each { |parse| parse.status.should eq(AdamasV2::ParseStatus::Complete) }

      tree = parsed.parses[project_hir_lib_key(parsed)].tree.not_nil!
      definition = tree.nodes.find { |node| node.kind.method_def? && node.name == "parse" }.not_nil!
      definition.children.size.should eq(2)
      signature = tree.resolve(definition.children.first)
      signature.children.size.should eq(2)
      tree.resolve(signature.children.first).kind.method_block_parameter?.should be_true
      tree.resolve(signature.children.last).kind.path?.should be_true

      result = AdamasV2::ProjectHirCallBindingIndex.build(parsed, project_hir_budget)
      result.should be_a(AdamasV2::ProjectHirRejected)
      rejection = result.as(AdamasV2::ProjectHirRejected)
      rejection.code.should eq("UnsupportedCrossUnitHirShape")
      rejection.message.should eq("method inventory refuses wrapped, overloaded, or unsupported members")
    ensure
      workspace.remove
    end
  end

  it "parses a direct-self wildcard callback but keeps it outside the zero-argument HIR signature" do
    workspace = ProjectHirSpecWorkspace.new
    begin
      workspace.write("main.cr", "require \"./lib\"\nHirTypedBlockHost.parse()\n")
      workspace.write("lib.cr", <<-CR)
        class HirTypedBlockHost
          def self.parse(&callback : String -> _) : Int32
            0
          end
        end
        CR

      parsed = project_hir_capture(workspace)
      parsed.parses.values.each { |parse| parse.status.should eq(AdamasV2::ParseStatus::Complete) }

      tree = parsed.parses[project_hir_lib_key(parsed)].tree.not_nil!
      definition = tree.nodes.find { |node| node.kind.method_def? && node.name == "parse" }.not_nil!
      definition.children.size.should eq(3)
      tree.resolve(definition.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
      signature = tree.resolve(definition.children[1])
      signature_nodes = signature.children.map { |ref| tree.resolve(ref) }
      signature_nodes.size.should eq(2)
      formal = signature_nodes.first
      formal.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBlockParameter)
      proc_type = tree.resolve(formal.children.first)
      tree.resolve(proc_type.children.first).children.size.should eq(1)
      tree.resolve(proc_type.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::WildcardType)
      signature_nodes.last.kind.should eq(AdamasV2::SyntaxNodeKind::Path)

      result = AdamasV2::ProjectHirCallBindingIndex.build(parsed, project_hir_budget)
      result.should be_a(AdamasV2::ProjectHirRejected)
      rejection = result.as(AdamasV2::ProjectHirRejected)
      rejection.code.should eq("UnsupportedCrossUnitHirShape")
      rejection.message.should eq("method inventory requires one direct zero-argument self method")
    ensure
      workspace.remove
    end
  end

  it "keeps a no-result typed block method's sole signature child as a block formal, not a result" do
    workspace = ProjectHirSpecWorkspace.new
    begin
      workspace.write("main.cr", "require \"./lib\"\nHirTypedBlockHost.parse()\n")
      workspace.write("lib.cr", <<-CR)
        class HirTypedBlockHost
          def parse(&callback : -> NodeRef)
            0
          end
        end
        CR

      parsed = project_hir_capture(workspace)
      parsed.parses.values.each { |parse| parse.status.should eq(AdamasV2::ParseStatus::Complete) }

      tree = parsed.parses[project_hir_lib_key(parsed)].tree.not_nil!
      definition = tree.nodes.find { |node| node.kind.method_def? && node.name == "parse" }.not_nil!
      definition.children.size.should eq(2)
      signature = tree.resolve(definition.children.first)
      signature.children.size.should eq(1)
      tree.resolve(signature.children.first).kind.method_block_parameter?.should be_true

      result = AdamasV2::ProjectHirCallBindingIndex.build(parsed, project_hir_budget)
      result.should be_a(AdamasV2::ProjectHirRejected)
      rejection = result.as(AdamasV2::ProjectHirRejected)
      rejection.code.should eq("UnsupportedCrossUnitHirShape")
      rejection.message.should eq("method inventory refuses wrapped, overloaded, or unsupported members")
    ensure
      workspace.remove
    end
  end
end
