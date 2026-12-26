require "../spec_helper"

private def no_alloc_parse(source : String, profile = AdamasV2::SourceLanguageProfile::ExperimentalAdamas)
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("no-alloc-syntax", "mem://no-alloc-syntax", "root"),
    source.to_slice,
  )
  AdamasV2::Parser.new(revision, language_profile: profile).parse
end

private def no_alloc_text(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

describe "Experimental Adamas no alloc syntax" do
  it "projects root result restrictions on both callable forms" do
    ["def", "fun"].each do |opener|
      source = "#{opener} read(x : Int32) : Int32 no alloc\n  x\nend"
      result = no_alloc_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      definition = tree.resolve(tree.root)
      signature = tree.resolve(definition.children.first)
      marker = tree.resolve(signature.children.last)
      marker.kind.to_s.should eq("NoAllocRestriction")
      marker.children.should be_empty
      no_alloc_text(tree.revision, marker.span).should eq("no alloc")
    end
  end
end

private def no_alloc_tree(source : String) : AdamasV2::SyntaxTree
  result = no_alloc_parse(source)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  result.tree.not_nil!
end

private def no_alloc_copy(node : AdamasV2::SyntaxNode, *, span = node.span, kind = node.kind,
                          children = node.children, name : String? = nil) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(node.ref, kind, span, name, node.value, children)
end

describe "NoAllocRestriction ownership" do
  it "retains the failure channel before the allocation restriction" do
    source = "# π\ndef read(x : Int32) : Int32 fails ReadError no\talloc # trailing\n  fail => ReadError::Missing\nend"
    tree = no_alloc_tree(source)
    definition = tree.resolve(tree.root)
    definition.kind.method_def?.should be_true
    signature = tree.resolve(definition.children.first)
    failure = tree.resolve(signature.children[-2])
    marker = tree.resolve(signature.children.last)
    failure.kind.failure_restriction?.should be_true
    no_alloc_text(tree.revision, failure.span).should eq("fails ReadError")
    marker.kind.no_alloc_restriction?.should be_true
    marker.children.should be_empty
    no_alloc_text(tree.revision, marker.span).should eq("no\talloc")
    tree.nodes.count(&.kind.failure_return?).should eq(1)
    no_alloc_tree("def read(x : Int32) -> Int32 fails ReadError no alloc\n  x\nend").nodes.count(&.kind.no_alloc_restriction?).should eq(1)
  end

  it "preserves ordinary contextual names and profile boundaries" do
    source = "def no(alloc : Int32) : Int32\n  alloc\nend\nno(1)\nalloc(2)"
    AdamasV2::SourceLanguageProfile.each do |profile|
      result = no_alloc_parse(source, profile)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      result.tree.not_nil!.nodes.none?(&.kind.no_alloc_restriction?).should be_true
    end
    result = no_alloc_parse("def read() : Int32 no alloc\n  1\nend", AdamasV2::SourceLanguageProfile::Crystal)
    result.tree.try(&.nodes.none?(&.kind.no_alloc_restriction?)).should_not eq(false)
    # Crystal may parse these words as ordinary body syntax.
  end

  it "rejects unsupported owners, repeated clauses and reversed ordering" do
    [
      "def read(x : type T) -> T no alloc\n  x\nend",
      "def read(x : Int32 = 1) : Int32 no alloc\n  x\nend",
      "def read() : Int32 no alloc no alloc\n  1\nend",
      "def read() : Int32 fails ReadError no alloc no alloc\n  1\nend",
      "def read() : Int32 no alloc fails ReadError\n  1\nend",
      "def read() : Int32 no alloc forall T\n  1\nend",
      "fun read() : Int32 fails ReadError no alloc\n  1\nend",
    ].each do |source|
      result = no_alloc_parse(source)
      result.status.complete?.should be_false, source
      result.tree.should be_nil
    end
  end

  it "keeps comments and newlines outside the two-word clause" do
    ["no # comment\n alloc", "no\nalloc", "noalloc", "no allocator"].each do |words|
      result = no_alloc_parse("def read() : Int32 #{words}\n  1\nend")
      if tree = result.tree
        tree.nodes.none?(&.kind.no_alloc_restriction?).should be_true, words
      end
    end
    tree = no_alloc_tree("fun read() : Int32 no alloc # comment\n  1\nend")
    tree.resolve(tree.root).kind.function_def?.should be_true
    tree.nodes.count(&.kind.no_alloc_restriction?).should eq(1)
  end

  it "rejects forged marker spans, payload, children, and reordered signature slots" do
    tree = no_alloc_tree("def read() : Int32 fails ReadError no alloc\n  1\nend")
    marker = tree.nodes.find(&.kind.no_alloc_restriction?).not_nil!
    signature = tree.nodes.find(&.kind.method_signature?).not_nil!
    failure = tree.nodes.find(&.kind.failure_restriction?).not_nil!
    forgeries = [
      no_alloc_copy(marker, span: AdamasV2::SourceSpan.new(tree.revision, marker.span.start_byte, marker.span.end_byte - 1)),
      no_alloc_copy(marker, name: "no alloc"),
      no_alloc_copy(marker, children: [failure.ref]),
      no_alloc_copy(signature, children: signature.children[0...-2] + [marker.ref, failure.ref]),
    ]
    forgeries.each do |forgery|
      nodes = tree.nodes
      nodes[forgery.ref.index.to_i] = forgery
      expect_raises(ArgumentError) do
        AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes,
          language_profile: AdamasV2::SourceLanguageProfile::ExperimentalAdamas)
      end
    end
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, tree.nodes,
        language_profile: AdamasV2::SourceLanguageProfile::Crystal)
    end
  end
end

describe "NoAllocRestriction on instance methods" do
  it "retains the exact marker after the result of a concrete class method" do
    tree = no_alloc_tree("class Reader\n  def local(value : ::Int32) : ::Int32 no\talloc\n    value\n  end\nend")
    definition = tree.nodes.find(&.kind.method_def?).not_nil!
    signature = tree.resolve(definition.children.first)
    signature.kind.method_signature?.should be_true
    signature.children.size.should eq(3)
    tree.resolve(signature.children[0]).kind.method_parameter?.should be_true
    result = tree.resolve(signature.children[1])
    result.kind.path?.should be_true
    result.path_is_absolute.should be_true
    marker = tree.resolve(signature.children.last)
    marker.kind.no_alloc_restriction?.should be_true
    no_alloc_text(tree.revision, marker.span).should eq("no\talloc")
  end

  it "rejects unsupported instance owners and signatures" do
    [
      "class Reader\n  def self.local(value : ::Int32) : ::Int32 no alloc\n    value\n  end\nend",
      "module Reader\n  def local(value : ::Int32) : ::Int32 no alloc\n    value\n  end\nend",
      "struct Reader\n  def local(value : ::Int32) : ::Int32 no alloc\n    value\n  end\nend",
      "abstract class Reader\n  def local(value : ::Int32) : ::Int32 no alloc\n    value\n  end\nend",
      "abstract class Reader\n  abstract def local(value : ::Int32) : ::Int32 no alloc\nend",
      "class Reader\n  def initialize() : ::Int32 no alloc\n    1\n  end\nend",
      "class Reader\n  def local(value : ::Int32 = 1) : ::Int32 no alloc\n    value\n  end\nend",
      "class Reader\n  def local(value) : ::Int32 no alloc\n    value\n  end\nend",
      "class Reader\n  def local(value : ::Int32) no alloc\n    value\n  end\nend",
      "class Reader\n  def local(*values : ::Int32) : ::Int32 no alloc\n    1\n  end\nend",
      "class Reader\n  def local(external value : ::Int32) : ::Int32 no alloc\n    value\n  end\nend",
      "class Reader\n  def local(value : ::Int32) : ::Int32 no alloc no alloc\n    value\n  end\nend",
      "class Reader\n  def local(value : ::Int32) : ::Int32 no alloc forall T\n    value\n  end\nend",
      "class Reader\n  private def local(value : ::Int32) : ::Int32 no alloc\n    value\n  end\nend",
      "class Reader\n  def local(@value : ::Int32) : ::Int32 no alloc\n    1\n  end\nend",
    ].each do |source|
      result = no_alloc_parse(source)
      result.status.complete?.should be_false, source
      result.tree.should be_nil
    end
  end

  it "rejects an omitted instance marker even when the arena has no orphan nodes" do
    tree = no_alloc_tree("class Reader\n  def local(value : ::Int32) : ::Int32 no alloc\n    value\n  end\nend")
    root, nodes = no_alloc_without_marker(tree)
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, root, nodes,
        language_profile: AdamasV2::SourceLanguageProfile::ExperimentalAdamas)
    end
  end
end

# Remove the marker from the arena and shorten the signature, preserving every
# other reference and metadata field. The source still contains the clause.
private def no_alloc_without_marker(tree : AdamasV2::SyntaxTree) : {AdamasV2::NodeRef, Array(AdamasV2::SyntaxNode)}
  marker = tree.nodes.find(&.kind.no_alloc_restriction?).not_nil!
  signature = tree.nodes.find do |node|
    node.kind.in?(AdamasV2::SyntaxNodeKind::MethodSignature, AdamasV2::SyntaxNodeKind::FunctionSignature) &&
      node.children.last? == marker.ref
  end.not_nil!
  remaining = tree.nodes.reject { |node| node.ref == marker.ref }
  refs = {} of AdamasV2::NodeRef => AdamasV2::NodeRef
  remaining.each_with_index do |node, index|
    refs[node.ref] = AdamasV2::NodeRef.new(tree.arena_id, index.to_i64)
  end
  nodes = remaining.map do |node|
    children = node.children.reject { |ref| ref == marker.ref }.map { |ref| refs[ref] }
    span = if node.ref == signature.ref
             preceding = tree.resolve(signature.children[-2])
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

describe "NoAllocRestriction source custody" do
  it "rejects an omitted marker even when the arena has no orphan nodes" do
    [
      "def read() : Int32 no alloc\n  1\nend",
      "fun read() : Int32 no alloc\n  1\nend",
      "def read() : Int32 fails ReadError no alloc\n  1\nend",
    ].each do |source|
      tree = no_alloc_tree(source)
      root, nodes = no_alloc_without_marker(tree)
      expect_raises(ArgumentError) do
        AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, root, nodes,
          language_profile: AdamasV2::SourceLanguageProfile::ExperimentalAdamas)
      end
    end
  end
end
