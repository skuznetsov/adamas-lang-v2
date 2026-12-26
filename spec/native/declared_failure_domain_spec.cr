require "../spec_helper"
require "../support/native_instance_bridge"

private def declared_failure_tree(source : String) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("declared-failure-domain", "mem://declared-failure-domain", "root"),
    source.to_slice,
  )
  parsed = AdamasV2::Parser.new(revision, language_profile: AdamasV2::SourceLanguageProfile::ExperimentalAdamas).parse
  parsed.status.complete?.should be_true, parsed.issue.try(&.message)
  parsed.tree.not_nil!
end

private def declared_failure_restriction(tree : AdamasV2::SyntaxTree, index : Int32 = 0) : AdamasV2::NodeRef
  restriction = tree.nodes.select(&.kind.failure_restriction?)[index]
  restriction.children.first
end

private def declared_failure_variant(tree : AdamasV2::SyntaxTree, spelling : String) : AdamasV2::SyntaxNode
  tree.nodes.find! do |node|
    node.kind.path? && node.children.size == 2 &&
      String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i]) == spelling
  end
end

private def with_declared_failure_origins(source : String, &)
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("declared-failure-domain") do |project|
    root = File.join(project, "main.adm")
    File.write(root, source)
    session = AdamasV2::CompileSession.new(
      source_provider: AdamasV2::FileSourceProvider.new(
        project_root: project, workspace_id: "declared-failure-domain", resolution_root_id: "project",
      ),
      unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
      budget: AdamasV2::CompileSessionBudget.new(
        max_units: 4, max_require_edges: 4, max_dependency_depth: 1,
        max_file_bytes: 32_768_i64, max_aggregate_bytes: 32_768_i64, parse_budget: AdamasV2::ParseBudget.new,
      ),
      experimental_adamas: true,
    )
    snapshot = session.run(root_path: root)
    snapshot.readiness.ready_for_semantic_phase?.should be_true, snapshot.diagnostics.first?.try(&.message)
    budget = AdamasV2::ProjectNominalIndexBudget.new(
      max_units: 4, max_nodes: 2048_i64, max_require_edges: 4_i64, max_events: 128_i64,
      max_unit_depth: 1, max_ast_depth: 64, max_total_source_bytes: 32_768_i64,
    )
    origins = AdamasV2::ProjectSourceOrigins.seal(snapshot, budget).as(AdamasV2::ProjectSourceOriginsSealed).origins
    inventory = AdamasV2::ProjectFunctionInventory.build(origins)
    yield origins, inventory, budget
  end
end

describe "declared failure domains" do
  it "assigns distinct source-owned tags across types and compares finite unions" do
    source = <<-ADM
      enum FrameError : Int32
        Invalid = -2
        Truncated = 0x10_i32
        Empty
      end
      enum ReadError
        Invalid = -2
      end
      def frame() : Int32 fails FrameError
        fail => FrameError::Invalid
      end
      def read() : Int32 fails (ReadError | FrameError)
        fail => ReadError::Invalid
      end
      ADM
    tree = declared_failure_tree(source)
    domains = AdamasV2::DeclaredFailureDomains.new(tree)
    frame = domains.resolve(declared_failure_restriction(tree)).not_nil!
    both = domains.resolve(declared_failure_restriction(tree, 1)).not_nil!
    frame.describe.should eq("FrameError")
    both.describe.should eq("ReadError | FrameError")
    frame.tags.size.should eq(3)
    both.tags.uniq.size.should eq(4)
    both.includes?(frame).should be_true
    frame.includes?(both).should be_false
    a = declared_failure_variant(tree, "FrameError::Invalid")
    b = declared_failure_variant(tree, "ReadError::Invalid")
    frame.tag(tree, a).should_not be_nil
    frame.tag(tree, b).should be_nil
    both.tag(tree, a).should_not eq(both.tag(tree, b))
    tags = both.tags
    tags.clear
    both.tags.size.should eq(4)

    other = declared_failure_tree(source)
    other_domain = AdamasV2::DeclaredFailureDomains.new(other).resolve(declared_failure_restriction(other)).not_nil!
    both.includes?(other_domain).should be_false
    both.tag(other, declared_failure_variant(other, "FrameError::Invalid")).should be_nil
    both.tag(tree, declared_failure_variant(other, "FrameError::Invalid")).should be_nil
  end

  it "refuses unmodeled members, aliases, duplicate identities, and shadowed names" do
    declarations = [
      "enum E\n A = 1\n B = 1\nend",
      "enum E\n A\n A\nend",
      "enum E\n A = 2147483647\n B\nend",
      "enum E\n A = 1 + 1\nend",
      "enum E\n A = Other::A\nend",
      "enum E : UInt32\n A\nend",
      "enum E\n A\n def extra() : Int32\n  1\n end\nend",
      "enum E\nend",
      "enum E\n A\nend\nalias E = Int32",
      "enum E\n A\nend\nclass E\nend",
      "enum E\n A\nend\nenum E\n B\nend",
      "alias E = Int32",
      "module Outer\n enum E\n  A\n end\nend",
      "enum E : Int32\n A\nend\nalias Int32 = Bool",
    ]
    declarations.each do |declaration|
      tree = declared_failure_tree("#{declaration}\ndef read() : Int32 fails E\n  1\nend")
      domains = AdamasV2::DeclaredFailureDomains.new(tree)
      domains.resolve(declared_failure_restriction(tree)).should be_nil, declaration
    end
  end

  it "refuses scalar mixtures, duplicate union arms, aliases, and qualified type paths" do
    ["E | Bool", "E | E", "Alias", "Outer::E", "::E"].each do |restriction|
      tree = declared_failure_tree(<<-ADM)
        enum E
          A
        end
        alias Alias = E
        def read() : Int32 fails #{restriction}
          1
        end
        ADM
      AdamasV2::DeclaredFailureDomains.new(tree).resolve(declared_failure_restriction(tree)).should be_nil, restriction
    end
  end

  it "publishes domains on signatures and admits only their exact declarations" do
    source = <<-ADM
      enum FrameError
        Invalid
      end
      enum ReadError
        Invalid
      end
      enum Unrelated
        Unused
      end
      def frame() : Int32 fails FrameError
        fail => FrameError::Invalid
      end
      def read() : Int32 fails (FrameError | ReadError)
        fail => ReadError::Invalid
      end
      def legacy() : Int32 fails Bool
        fail => false
      end
      ADM
    with_declared_failure_origins(source) do |origins, inventory, budget|
      frame = inventory.candidates_named("frame").first
      read = inventory.candidates_named("read").first
      legacy = inventory.candidates_named("legacy").first
      frame.supported?.should be_true
      frame.fallible?.should be_true
      frame.failure_type.should eq(AdamasV2::ScalarValueType::Int32)
      read.failure_domain.not_nil!.includes?(frame.failure_domain.not_nil!).should be_true
      legacy.failure_domain.should be_nil
      legacy.failure_type.should eq(AdamasV2::ScalarValueType::Bool)
      enums = origins.root_origin.tree.nodes.select(&.kind.enum_def?)
      enums.map { |node| inventory.failure_declaration?(origins.root_origin, node) }.should eq([true, true, false])
    end
  end

  it "admits macro effects only for the exact declared failure enums" do
    source = <<-ADM
      enum LeftError
        Bad = 1
      end
      enum RightError
        Bad = 1
      end
      def read() : Int32 fails LeftError | RightError
        fail => LeftError::Bad
      end
      ADM
    with_declared_failure_origins(source) do |origins, inventory, budget|
      bridge = AdamasV2::ProjectHirNativeSourceBridge.capture(origins, budget).as(AdamasV2::ProjectHirNativeSourceBridge)
      index = AdamasV2::ProjectCallableIndex.from_snapshot(bridge.hir_snapshot)
      effects = AdamasV2::ProjectNativeMacroSourceEffects.capture(origins, bridge, index)
      effects.refusal.should be_nil, effects.refusal_reason
    end
    with_declared_failure_origins(source + "\nenum Other\n  Bad\nend\n") do |origins, inventory, budget|
      bridge = AdamasV2::ProjectHirNativeSourceBridge.capture(origins, budget).as(AdamasV2::ProjectHirNativeSourceBridge)
      index = AdamasV2::ProjectCallableIndex.from_snapshot(bridge.hir_snapshot)
      effects = AdamasV2::ProjectNativeMacroSourceEffects.capture(origins, bridge, index)
      effects.refusal_reason.not_nil!.should contain("enum 'Other'")
    end
  end

  it "refuses reserved native type names as declared failure enums" do
    ["Int32", "Bool", "UInt64", "UInt32", "ByteCount", "ByteOffset", "BorrowedBytes", "FrameStatus", "FrameOutput"].each do |name|
      tree = declared_failure_tree("enum #{name}\n Bad\nend\ndef read() : Int32 fails #{name}\n 1\nend")
      AdamasV2::DeclaredFailureDomains.new(tree).resolve(declared_failure_restriction(tree)).should be_nil, name
    end
  end
end
