require "../spec_helper"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

private def match_refusal_session(project : String) : AdamasV2::CompileSession
  AdamasV2::CompileSession.new(
    source_provider: AdamasV2::FileSourceProvider.new(
      project_root: project, workspace_id: "match-refusal", resolution_root_id: "project",
    ),
    unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
    budget: AdamasV2::CompileSessionBudget.new(
      max_units: 4, max_require_edges: 4, max_dependency_depth: 1,
      max_file_bytes: 32_768_i64, max_aggregate_bytes: 32_768_i64, parse_budget: AdamasV2::ParseBudget.new,
    ),
    experimental_adamas: true,
  )
end

private def match_refusal_tree(source : String) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("match-refusal", "mem://match-refusal", "root"), source.to_slice,
  )
  parsed = AdamasV2::Parser.new(revision, language_profile: AdamasV2::SourceLanguageProfile::ExperimentalAdamas).parse
  parsed.status.complete?.should be_true, parsed.issue.try(&.message)
  parsed.tree.not_nil!
end

private def match_refusal_node(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxNode
  tree.nodes.find! { |node| node.kind.case? && node.value == "match" }
end

private def match_refusal_domain(tree : AdamasV2::SyntaxTree) : AdamasV2::DeclaredFailureDomain
  enum_node = tree.nodes.find!(&.kind.enum_def?)
  AdamasV2::DeclaredFailureDomains.new(tree).resolve(enum_node.children.first).not_nil!
end

private def match_refusal_product(source : String, message : String, fragment : String? = nil) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("match-refusal") do |project|
    root = File.join(project, "main.adm")
    output = File.join(project, "product")
    File.write(root, source)
    result = AdamasV2::ProductCompiler.new(
      session: match_refusal_session(project),
      native_compiler: AdamasV2::NativeSliceCompiler.new(AdamasV2::SpecSupport.toolchain_manifest_path),
    ).compile(
      root_path: root, output_directory: output, target: AdamasV2::PinnedCrystalProfileLock::TARGET, mode: "debug",
    )
    result.snapshot.readiness.ready_for_semantic_phase?.should be_true, result.snapshot.diagnostics.first?.try(&.message)
    result.compiled?.should be_false, source
    diagnostic = result.native_result.not_nil!.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidType), diagnostic.message
    diagnostic.message.should eq(message), source
    revision = result.snapshot.sources.units[result.snapshot.sources.root].revision
    span = diagnostic.range.as(AdamasV2::SourceSpan)
    span.validate_for!(revision)
    if fragment
      String.new(revision.bytes[span.start_byte.to_i32...span.end_byte.to_i32]).should eq(fragment), diagnostic.message
    end
    File.exists?(output).should be_false
    File.symlink?(output).should be_false
    Dir.glob(File.join(project, ".product.adamas-native-*")).should be_empty
  end
end

private def match_refusal_lower(session : AdamasV2::CompileSession, root : String) : AdamasV2::ProjectScalarProgramLoweringResult
  snapshot = session.run(root_path: root)
  snapshot.readiness.ready_for_semantic_phase?.should be_true, snapshot.diagnostics.first?.try(&.message)
  budget = AdamasV2::ProjectNominalIndexBudget.new(
    max_units: 4, max_nodes: 2048_i64, max_require_edges: 4_i64, max_events: 128_i64,
    max_unit_depth: 1, max_ast_depth: 64, max_total_source_bytes: 32_768_i64,
  )
  origins = AdamasV2::ProjectSourceOrigins.seal(snapshot, budget).as(AdamasV2::ProjectSourceOriginsSealed).origins
  inventory = AdamasV2::ProjectFunctionInventory.build(origins)
  AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, origins.root_origin).lower
end

describe "native match refusal" do
  {
    {"missing Bool arm", "match true\nwhen true then 1\nend", "non-exhaustive native match, missing false", nil},
    {"duplicate Bool", "match true\nwhen true, true then 1\nelse 2\nend", "duplicate native match pattern true", "true"},
    {"wrong Bool pattern", "match true\nwhen 1 then 1\nelse 2\nend", "native match pattern must be a Bool literal", "1"},
    {"open integer", "match 1\nwhen 1 then 2\nend", "native match requires an else arm for Int32", nil},
    {"duplicate integer spelling", "match 1\nwhen 1, 0x1_i32 then 2\nelse 3\nend", "duplicate native match pattern 1", "0x1_i32"},
    {"unreachable Bool else", "match true\nwhen true, false then 1\nelse 2\nend", "native match else arm is unreachable", nil},
    {"missing enum", "enum Color\n Red\n Blue\nend\ncolor = Color::Red\nmatch color\nwhen Color::Red then 1\nend", "non-exhaustive native match, missing Color::Blue", nil},
    {"foreign enum", "enum Color\n Red\n Blue\nend\nenum Other\n Red\nend\ncolor = Color::Red\nmatch color\nwhen Other::Red then 1\nelse 2\nend", "native match pattern must be a variant of Color", "Other::Red"},
  }.each do |label, source, message, fragment|
    it "rejects #{label} before publishing artifacts" do
      match_refusal_product(source, message, fragment)
    end
  end

  it "rejects a case, a foreign node and a foreign domain even when their text matches" do
    source = "enum Color\n Red\n Blue\nend\nmatch 1\nwhen 1 then 1\nelse 2\nend"
    tree = match_refusal_tree(source)
    other = match_refusal_tree(source)
    match_node = match_refusal_node(tree)
    foreign_node = match_refusal_node(other)
    error = expect_raises(AdamasV2::ScalarMatchError, "native match requires an authenticated experimental Adamas match") do
      AdamasV2::ScalarMatchPlan.capture(tree, foreign_node, AdamasV2::ScalarValueType::Int32)
    end
    error.span.validate_for!(tree.revision)
    expect_raises(AdamasV2::ScalarMatchError, "native match domain belongs to a different syntax tree") do
      AdamasV2::ScalarMatchPlan.capture(tree, match_node, AdamasV2::ScalarValueType::EnumValue, match_refusal_domain(other))
    end
    ordinary = match_refusal_tree("case true\nwhen true then 1\nelse 2\nend")
    case_node = ordinary.nodes.find!(&.kind.case?)
    expect_raises(AdamasV2::ScalarMatchError, "native match requires an authenticated experimental Adamas match") do
      AdamasV2::ScalarMatchPlan.capture(ordinary, case_node, AdamasV2::ScalarValueType::Bool)
    end
  end

  it "rejects missing or incompatible domains and unsupported subject types" do
    tree = match_refusal_tree("enum Color\n Red\n Blue\nend\nmatch 1\nwhen 1 then 1\nelse 2\nend")
    node = match_refusal_node(tree)
    domain = match_refusal_domain(tree)
    expect_raises(AdamasV2::ScalarMatchError, "native fallible match requires a declared error domain") do
      AdamasV2::ScalarMatchPlan.capture(tree, node, AdamasV2::ScalarValueType::Int32, fallible: true)
    end
    expect_raises(AdamasV2::ScalarMatchError, "native enum match requires one declared enum domain") do
      AdamasV2::ScalarMatchPlan.capture(tree, node, AdamasV2::ScalarValueType::EnumValue)
    end
    expect_raises(AdamasV2::ScalarMatchError, "native match cannot attach a domain to a scalar subject") do
      AdamasV2::ScalarMatchPlan.capture(tree, node, AdamasV2::ScalarValueType::Int32, domain)
    end
    expect_raises(AdamasV2::ScalarMatchError, "native match requires a supported scalar subject") do
      AdamasV2::ScalarMatchPlan.capture(tree, node, AdamasV2::ScalarValueType::NoValue)
    end
  end

  it "requires explicit matching unsigned suffixes and rejects out-of-type patterns" do
    [
      {"match 1\nwhen 1 then 1\nelse 2\nend", AdamasV2::ScalarValueType::UInt32, "native match pattern must be a UInt32 literal"},
      {"match 1\nwhen 1_u32 then 1\nelse 2\nend", AdamasV2::ScalarValueType::UInt64, "native match pattern must be a UInt64 literal"},
      {"match 1\nwhen 1_u64 then 1\nelse 2\nend", AdamasV2::ScalarValueType::Int32, "native match pattern must be an Int32 literal"},
    ].each do |source, type, message|
      tree = match_refusal_tree(source)
      expect_raises(AdamasV2::ScalarMatchError, message) do
        AdamasV2::ScalarMatchPlan.capture(tree, match_refusal_node(tree), type)
      end
    end
  end

  it "rejects empty arms" do
    tree = match_refusal_tree("match true\nwhen true\nelse 2\nend")
    expect_raises(AdamasV2::ScalarMatchError, "native match arm requires a nonempty body") do
      AdamasV2::ScalarMatchPlan.capture(tree, match_refusal_node(tree), AdamasV2::ScalarValueType::Bool)
    end
  end

  {
    {"missing ok", "when Color::Red then 1\nwhen Color::Blue then 2", "native fallible match requires an ok arm"},
    {"duplicate ok", "when ok then 1\nwhen ok(value) then 2\nelse 3", "duplicate native match ok arm"},
    {"combined ok", "when ok(value), Color::Red then 1\nelse 2", "native match ok arm must be separate"},
    {"literal binding", "when ok(1) then 1\nelse 2", "native match expects ok, ok(name) or an ok variant pattern"},
    {"receiver binding", "when ok(value.foo) then 1\nelse 2", "native match expects ok, ok(name) or an ok variant pattern"},
    {"empty binding", "when ok() then 1\nelse 2", "native match expects ok, ok(name) or an ok variant pattern"},
    {"missing slot", "when ok(value) then 1\nelse 2", "native match ok binding requires a local slot"},
    {"else after full coverage", "when ok then 1\nwhen Color::Red, Color::Blue then 2\nelse 3", "native match else arm is unreachable"},
  }.each do |label, arms, message|
    it "rejects #{label} in a fallible match" do
      tree = match_refusal_tree("enum Color\n Red\n Blue\nend\nmatch 1\n#{arms}\nend")
      expect_raises(AdamasV2::ScalarMatchError, message) do
        AdamasV2::ScalarMatchPlan.capture(
          tree, match_refusal_node(tree), AdamasV2::ScalarValueType::Int32, match_refusal_domain(tree), fallible: true)
      end
    end
  end

  it "rechecks the current enum and else coverage across reused-session revisions" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("match-revisions") do |project|
      root = File.join(project, "main.adm")
      session = match_refusal_session(project)
      full = "enum Color\n Red\n Blue\nend\ncolor = Color::Red\nmatch color\nwhen Color::Red then 1\nwhen Color::Blue then 2\nend"
      File.write(root, full)
      match_refusal_lower(session, root).success?.should be_true

      File.write(root, full.sub(" Blue\n", " Blue\n Green\n"))
      added = match_refusal_lower(session, root).unavailable.not_nil!.diagnostic
      added.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidType), added.message
      added.message.should eq("non-exhaustive native match, missing Color::Green")

      File.write(root, full.sub(" Blue\n", ""))
      removed = match_refusal_lower(session, root).unavailable.not_nil!.diagnostic
      removed.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidType), removed.message
      removed.message.should eq("native match pattern must be a variant of Color")

      with_else = full.sub("when Color::Blue then 2", "else 2")
      File.write(root, with_else)
      match_refusal_lower(session, root).success?.should be_true
      File.write(root, with_else.sub(" Blue\n", ""))
      unreachable = match_refusal_lower(session, root).unavailable.not_nil!.diagnostic
      unreachable.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidType), unreachable.message
      unreachable.message.should eq("native match else arm is unreachable")
    end
  end
end

describe "native match binding ownership" do
  it "rejects a substituted outer slot, a swapped success slot and an escaped read in the scalar tree" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("match-slot") do |project|
      root = File.join(project, "main.adm")
      File.write(root, <<-ADM)
        enum E
          Bad
        end
        def f() : Int32 fails E
          2
        end
        x = 1
        match f()
        when ok(x)
          match f()
          when ok(x) then x
          else x
          end
        else x
        end
        ADM
      tree = match_refusal_lower(match_refusal_session(project), root).program.not_nil!.main
      reads = tree.nodes.select(&.kind.local_read?).sort_by(&.span.start_byte)
      reads.map(&.local_slot).should eq([2, 1, 0])
      [{0, 0}, {0, 1}, {1, 2}, {2, 1}].each do |index, slot|
        read = reads[index]
        nodes = tree.nodes
        nodes[read.ref.index.to_i] = AdamasV2::ScalarNode.new(read.ref, read.kind, read.span, nil, slot, read.name, read.children)
        expect_raises(ArgumentError, /match binding/) do
          AdamasV2::ScalarTree.new(tree.revision, tree.arena_id, tree.root, tree.local_count, nodes,
            tree.local_types, tree.local_names, language_profile: tree.language_profile, match_context: tree.match_context)
        end
      end
    end
  end
end

describe "native match payload validation" do
  it "rejects guard and body reads substituted from a sibling or outer slot" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("match-guard-slots") do |project|
      root = File.join(project, "main.adm")
      File.write(root, <<-ADM)
        enum E
          Data(n : Int32)
        end
        n = 1
        match E::Data(42)
        when E::Data(n) if n < 0 then n
        when E::Data(n) if n > 0 then n
        else n
        end
        ADM
      tree = match_refusal_lower(match_refusal_session(project), root).program.not_nil!.main
      reads = tree.nodes.select(&.kind.local_read?).sort_by(&.span.start_byte)
      reads.map(&.local_slot).should eq([1, 1, 2, 2, 0])
      [{0, 2}, {1, 2}, {2, 1}, {3, 0}, {4, 2}].each do |index, slot|
        read = reads[index]
        nodes = tree.nodes
        nodes[read.ref.index.to_i] = AdamasV2::ScalarNode.new(read.ref, read.kind, read.span, nil, slot, read.name, read.children)
        expect_raises(ArgumentError, /match binding/) do
          AdamasV2::ScalarTree.new(tree.revision, tree.arena_id, tree.root, tree.local_count, nodes,
            tree.local_types, tree.local_names, language_profile: tree.language_profile, match_context: tree.match_context)
        end
      end
    end
  end

  it "rechecks nested coverage after adding a member to a field type" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("match-nested-revisions") do |project|
      root = File.join(project, "main.adm")
      session = match_refusal_session(project)
      source = <<-ADM
        enum Packet
          Wrapped(item : Inner)
        end
        enum Inner
          A
          B
        end
        match Packet::Wrapped(Inner::A)
        when Packet::Wrapped(Inner::A) then 1
        when Packet::Wrapped(Inner::B) then 2
        end
        ADM
      File.write(root, source)
      match_refusal_lower(session, root).success?.should be_true
      File.write(root, source.sub("  B\n", "  B\n  C\n"))
      diagnostic = match_refusal_lower(session, root).unavailable.not_nil!.diagnostic
      diagnostic.message.should contain("missing Packet::Wrapped")
    end
  end
end
