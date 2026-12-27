require "../spec_helper"

private def no_raise_parse(source : String, profile = AdamasV2::SourceLanguageProfile::ExperimentalAdamas)
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("no-raise-syntax", "mem://no-raise-syntax", "root"),
    source.to_slice,
  )
  AdamasV2::Parser.new(revision, language_profile: profile).parse
end

private def no_raise_tree(source : String) : AdamasV2::SyntaxTree
  result = no_raise_parse(source)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  result.tree.not_nil!
end

private def no_raise_text(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : String
  String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def no_raise_copy(node : AdamasV2::SyntaxNode, *, span = node.span, kind = node.kind, children = node.children,
                          name = node.name) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref, kind, span, name, node.value, children,
    node.call_form, node.name_span, node.path_is_absolute, node.is_struct, node.is_abstract,
    node.visibility, node.end_span, node.integer_literal, node.block_parameters, node.header_span,
    node.multi_assignment_layout, node.external_parameter_name, node.float_literal, node.regex_options,
  )
end

private def no_raise_validate(tree : AdamasV2::SyntaxTree, root : AdamasV2::NodeRef, nodes : Array(AdamasV2::SyntaxNode))
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, root, nodes,
    language_profile: AdamasV2::SourceLanguageProfile::ExperimentalAdamas)
end

# Remove a marker and reindex the complete arena, so rejection must come from
# the source contract rather than an orphan or a dangling reference.
private def no_raise_without(tree : AdamasV2::SyntaxTree, removed : Array(AdamasV2::NodeRef)) : {AdamasV2::NodeRef, Array(AdamasV2::SyntaxNode)}
  signature = tree.nodes.find do |node|
    node.kind.in?(AdamasV2::SyntaxNodeKind::MethodSignature, AdamasV2::SyntaxNodeKind::FunctionSignature) &&
      node.children.any? { |ref| removed.includes?(ref) }
  end.not_nil!
  remaining = tree.nodes.reject { |node| removed.includes?(node.ref) }
  refs = {} of AdamasV2::NodeRef => AdamasV2::NodeRef
  remaining.each_with_index do |node, index|
    refs[node.ref] = AdamasV2::NodeRef.new(tree.arena_id, index.to_i64)
  end
  nodes = remaining.map do |node|
    original_children = node.children.reject { |ref| removed.includes?(ref) }
    children = original_children.map { |ref| refs[ref] }
    span = if node.ref == signature.ref
             preceding = tree.resolve(original_children.last)
             AdamasV2::SourceSpan.new(tree.revision, node.span.start_byte, preceding.span.end_byte)
           else
             node.span
           end
    AdamasV2::SyntaxNode.new(
      refs[node.ref], node.kind, span, node.name, node.value, children,
      node.call_form, node.name_span, node.path_is_absolute, node.is_struct, node.is_abstract,
      node.visibility, node.end_span, node.integer_literal, node.block_parameters, node.header_span,
      node.multi_assignment_layout, node.external_parameter_name, node.float_literal, node.regex_options,
    )
  end
  {refs[tree.root], nodes}
end

describe "Experimental Adamas no raise syntax" do
  it "retains ordered, exact source clauses on root functions and C exports" do
    ["def", "fun"].each do |opener|
      ["no raise", "no alloc no\traise"].each do |effects|
        tree = no_raise_tree("# π\n#{opener} read(x : Int32) : Int32 #{effects} # comment\n  x\nend")
        definition = tree.resolve(tree.root)
        definition.kind.function_def?.should be_true
        signature = tree.resolve(definition.children.first)
        marker = tree.resolve(signature.children.last)
        marker.kind.no_raise_restriction?.should be_true
        marker.children.should be_empty
        no_raise_text(tree, marker).should eq(effects.ends_with?("no raise") ? "no raise" : "no\traise")
        tree.nodes.count(&.kind.no_alloc_restriction?).should eq(effects.starts_with?("no alloc") ? 1 : 0)
      end
    end
  end

  it "retains typed failure before both effects and admits public class instance methods" do
    tree = no_raise_tree("def read(x : Int32) -> Int32 fails ReadError no alloc no raise\n  fail => ReadError::Missing\nend")
    signature = tree.resolve(tree.resolve(tree.root).children.first)
    signature.children[-3..].map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::FailureRestriction,
      AdamasV2::SyntaxNodeKind::NoAllocRestriction,
      AdamasV2::SyntaxNodeKind::NoRaiseRestriction,
    ])
    tree.nodes.count(&.kind.failure_return?).should eq(1)
    instance = no_raise_tree("class Reader\n  def local(x : ::Int32) : ::Int32 no alloc no raise\n    x\n  end\nend")
    instance.nodes.count(&.kind.no_raise_restriction?).should eq(1)
    instance.nodes.count(&.kind.no_alloc_restriction?).should eq(1)
    no_raise_tree("def read : Int32 no raise\n  1\nend").nodes.count(&.kind.no_raise_restriction?).should eq(1)
    no_raise_tree("def read() : Int32 fails ReadError no raise\n  fail => ReadError::Missing\nend")
      .nodes.count(&.kind.no_raise_restriction?).should eq(1)
    no_raise_tree("class Reader\n  def local(x : ::Int32) : ::Int32 no raise\n    x\n  end\nend")
      .nodes.count(&.kind.no_raise_restriction?).should eq(1)
  end

  it "leaves ordinary contextual names and Crystal syntax alone" do
    source = "def no(raise : Int32) : Int32\n  raise\nend\nno(1)"
    AdamasV2::SourceLanguageProfile.each do |profile|
      result = no_raise_parse(source, profile)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      result.tree.not_nil!.nodes.none?(&.kind.no_raise_restriction?).should be_true
    end
    result = no_raise_parse("def read() : Int32 no raise\n  1\nend", AdamasV2::SourceLanguageProfile::Crystal)
    result.tree.try(&.nodes.none?(&.kind.no_raise_restriction?)).should_not eq(false)
  end

  it "rejects ordering, duplicate clauses and unsupported owners" do
    [
      "def read() : Int32 no raise no raise\n  1\nend",
      "def read() : Int32 no raise no alloc\n  1\nend",
      "def read() : Int32 no raise fails ReadError\n  1\nend",
      "def read() : Int32 no alloc no raise no alloc\n  1\nend",
      "def read() : Int32 fails ReadError no raise no raise\n  1\nend",
      "def read() : Int32 no raise forall T\n  1\nend",
      "def read() : Int32 forall T no raise\n  1\nend",
      "def read(x : type T) -> T no raise\n  x\nend",
      "def read(x : Int32 = 1) : Int32 no raise\n  x\nend",
      "fun read() : Int32 fails ReadError no raise\n  1\nend",
      "class Reader\n  def self.local(x : ::Int32) : ::Int32 no raise\n    x\n  end\nend",
      "module Reader\n  def local(x : ::Int32) : ::Int32 no raise\n    x\n  end\nend",
      "abstract class Reader\n  def local(x : ::Int32) : ::Int32 no raise\n    x\n  end\nend",
      "class Reader\n  def initialize() : ::Int32 no raise\n    1\n  end\nend",
      "class Reader\n  private def local(x : ::Int32) : ::Int32 no raise\n    x\n  end\nend",
      "class Reader\n  def local(x : ::Int32 = 1) : ::Int32 no raise\n    x\n  end\nend",
    ].each do |source|
      result = no_raise_parse(source)
      result.status.complete?.should be_false, source
      result.tree.should be_nil
    end
  end

  it "does not interpret trivia or longer words as effect tokens" do
    ["no # comment\n raise", "no\nraise", "noraise", "no raiser"].each do |words|
      result = no_raise_parse("def read() : Int32 #{words}\n  1\nend")
      result.tree.try(&.nodes.none?(&.kind.no_raise_restriction?)).should_not eq(false), words
    end
  end
end

describe "NoRaiseRestriction source custody" do
  it "rejects forged spans, payload, child roles, and order" do
    tree = no_raise_tree("def read() : Int32 fails ReadError no alloc no raise\n  1\nend")
    marker = tree.nodes.find(&.kind.no_raise_restriction?).not_nil!
    alloc = tree.nodes.find(&.kind.no_alloc_restriction?).not_nil!
    signature = tree.nodes.find(&.kind.method_signature?).not_nil!
    [
      no_raise_copy(marker, span: AdamasV2::SourceSpan.new(tree.revision, marker.span.start_byte, marker.span.end_byte - 1)),
      no_raise_copy(marker, name: "no raise"),
      no_raise_copy(marker, kind: AdamasV2::SyntaxNodeKind::NoAllocRestriction),
      no_raise_copy(marker, children: [alloc.ref]),
      no_raise_copy(signature, children: signature.children[0...-2] + [marker.ref, alloc.ref]),
    ].each do |forgery|
      nodes = tree.nodes
      nodes[forgery.ref.index.to_i] = forgery
      expect_raises(ArgumentError) { no_raise_validate(tree, tree.root, nodes) }
    end
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, tree.nodes,
        language_profile: AdamasV2::SourceLanguageProfile::Crystal)
    end
  end

  it "rejects erased restrictions even after reindexing the arena" do
    [
      "def read() : Int32 no raise\n  1\nend",
      "fun read() : Int32 no alloc no raise\n  1\nend",
      "def read() : Int32 fails ReadError no alloc no raise\n  1\nend",
      "class Reader\n  def local(x : ::Int32) : ::Int32 no alloc no raise\n    x\n  end\nend",
    ].each do |source|
      tree = no_raise_tree(source)
      marker = tree.nodes.find(&.kind.no_raise_restriction?).not_nil!
      removals = [[marker.ref]]
      if alloc = tree.nodes.find(&.kind.no_alloc_restriction?)
        removals << [alloc.ref] << [alloc.ref, marker.ref]
      end
      removals.each do |removed|
        root, nodes = no_raise_without(tree, removed)
        expect_raises(ArgumentError) { no_raise_validate(tree, root, nodes) }
      end
    end
  end
end
