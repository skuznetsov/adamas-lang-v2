require "../spec_helper"

private def nonempty_hash_parse(
  source : String,
  label : String,
) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("nonempty-hash-expression", "mem://nonempty-hash-expression/#{label}", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def nonempty_hash_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def nonempty_hash_complete!(
  result : AdamasV2::ParseResult,
  label : String,
) : AdamasV2::SyntaxTree
  issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{issue}"
  result.issue.should be_nil
  result.root.should_not be_nil
  result.tree.not_nil!
end

private def nonempty_hash_node!(
  tree : AdamasV2::SyntaxTree,
  revision : AdamasV2::SourceRevision,
  spelling : String,
) : AdamasV2::SyntaxNode
  matches = tree.nodes.select do |node|
    node.kind == AdamasV2::SyntaxNodeKind::NonemptyHashLiteral && nonempty_hash_text(revision, node.span) == spelling
  end
  matches.size.should eq(1), "expected one NonemptyHashLiteral spanning #{spelling.inspect}"
  matches.first
end

private def nonempty_hash_children!(
  tree : AdamasV2::SyntaxTree,
  revision : AdamasV2::SourceRevision,
  hash : AdamasV2::SyntaxNode,
  spellings : Array(String),
) : Nil
  hash.kind.should eq(AdamasV2::SyntaxNodeKind::NonemptyHashLiteral)
  hash.span.validate_for!(revision)
  hash.name.should be_nil
  hash.value.should be_nil
  hash.call_form.should be_nil
  hash.children.size.should eq(spellings.size)
  hash.children.size.should be >= 2
  hash.children.size.even?.should be_true
  hash.children.each_with_index do |child_ref, index|
    child = tree.resolve(child_ref)
    child.span.validate_for!(revision)
    nonempty_hash_text(revision, child.span).should eq(spellings[index])
  end
end

describe "ordinary nonempty hash expressions" do
  it "publishes exact alternating key/value expressions and nested calls" do
    source = "class NonemptyHashExpressionProbe\n  def value\n    {\"key=>,}\" => \"value,=>\", compute(3, 4) => {5 => 6}}\n  end\nend\n"
    revision, result = nonempty_hash_parse(source, "ordered-pairs-and-nesting")
    tree = nonempty_hash_complete!(result, "ordered pairs and nesting")
    spelling = "{\"key=>,}\" => \"value,=>\", compute(3, 4) => {5 => 6}}"
    hash = nonempty_hash_node!(tree, revision, spelling)
    nonempty_hash_children!(tree, revision, hash, ["\"key=>,}\"", "\"value,=>\"", "compute(3, 4)", "{5 => 6}"] of String)

    key = tree.resolve(hash.children[2])
    key.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    key.name.should eq("compute")
    key.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)

    nested = tree.resolve(hash.children[3])
    nested.kind.should eq(AdamasV2::SyntaxNodeKind::NonemptyHashLiteral)
    nonempty_hash_children!(tree, revision, nested, ["5", "6"] of String)
  end

  it "accepts pinned newline and comment positions around pair arrows" do
    source = "class NonemptyHashTriviaProbe\n  def value\n    {\n      1 => # newline after the first arrow is allowed\n        2,\n      3 # later keys may cross a newline before their arrow\n        => 4,\n    }\n  end\nend\n"
    revision, result = nonempty_hash_parse(source, "pair-arrow-newlines")
    tree = nonempty_hash_complete!(result, "pair arrow newline/comment positions")
    hash = nonempty_hash_node!(tree, revision, "{\n      1 => # newline after the first arrow is allowed\n        2,\n      3 # later keys may cross a newline before their arrow\n        => 4,\n    }")
    nonempty_hash_children!(tree, revision, hash, ["1", "2", "3", "4"] of String)
  end

  it "uses a nonempty hash as a named argument value" do
    source = "class NonemptyHashNamedArgumentProbe\n  def run\n    collect(items: {7 => 8, 9 => 10})\n  end\nend\n"
    revision, result = nonempty_hash_parse(source, "named-argument-value")
    tree = nonempty_hash_complete!(result, "named argument value")
    hash = nonempty_hash_node!(tree, revision, "{7 => 8, 9 => 10}")
    nonempty_hash_children!(tree, revision, hash, ["7", "8", "9", "10"] of String)

    named = tree.nodes.find do |node|
      node.kind.to_s == "NamedArgument" && node.name == "items"
    end.not_nil!
    named.children.should eq([hash.ref])
  end

  it "keeps tuple and typed-empty-hash dispatch distinct" do
    source = "class NonemptyHashDispatchProbe\n  def values\n    tuple = {1, 2}\n    typed = {} of Int32 => String\n    map = {3 => 4}\n  end\nend\n"
    revision, result = nonempty_hash_parse(source, "brace-dispatch-controls")
    tree = nonempty_hash_complete!(result, "brace dispatch controls")

    tuple = tree.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::TupleLiteral && nonempty_hash_text(revision, node.span) == "{1, 2}"
    end.not_nil!
    tuple.children.size.should eq(2)

    typed_empty = tree.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::HashLiteral && nonempty_hash_text(revision, node.span) == "{} of Int32 => String"
    end.not_nil!
    typed_empty.children.size.should eq(2)
    tree.resolve(typed_empty.children[0]).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    tree.resolve(typed_empty.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::Path)

    ordinary = nonempty_hash_node!(tree, revision, "{3 => 4}")
    nonempty_hash_children!(tree, revision, ordinary, ["3", "4"] of String)
  end

  it "does not publish a tree for a first-key newline before its arrow or malformed pairs" do
    {
      {"first-arrow-newline", "class HashMalformedProbe\n  def value\n    {1\n      => 2}\n  end\nend\n"},
      {"missing-value", "class HashMalformedProbe\n  def value\n    {1 => }\n  end\nend\n"},
      {"missing-pair-comma", "class HashMalformedProbe\n  def value\n    {1 => 2 3 => 4}\n  end\nend\n"},
    }.each do |label, source|
      _revision, result = nonempty_hash_parse(source, label)
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), label
      result.tree.should be_nil, label
      result.root.should be_nil, label
      result.issue.should_not be_nil, label
    end
  end
end
