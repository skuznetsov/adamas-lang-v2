require "../spec_helper"
require "./syntax_tree_mutation_helpers"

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

  it "publishes populated hash suffix types after the ordered brace body" do
    cases = [
      {
        "two ordered entries",
        "{0 => \"%receiver\", 1 => \"%argument\"} of Int32 => String\n",
        "{0 => \"%receiver\", 1 => \"%argument\"}",
        ["0", "\"%receiver\"", "1", "\"%argument\""] of String,
        "Int32",
        "String",
      },
      {
        "adjacent of with trailing comma and recursive value type",
        "{\"x\" => [1],}of String => Array(Int32)\n",
        "{\"x\" => [1],}",
        ["\"x\"", "[1]"] of String,
        "String",
        "Array(Int32)",
      },
      {
        "CRLF trivia after of and fat arrow",
        "{1=>[2]} of # after of\r\n Int32 => # after arrow\r\n Array(Int32)\r\n",
        "{1=>[2]}",
        ["1", "[2]"] of String,
        "Int32",
        "Array(Int32)",
      },
    ]

    cases.each do |label, source, body_source, pair_sources, key_type_source, value_type_source|
      revision, result = nonempty_hash_parse(source, "typed-populated-#{label}")
      tree = nonempty_hash_complete!(result, "typed populated hash: #{label}")
      wrapper_source = source[0...source.rstrip.bytesize]
      wrapper = tree.nodes.find do |node|
        node.kind.to_s == "TypedHashLiteral" && nonempty_hash_text(revision, node.span) == wrapper_source
      end.not_nil!

      wrapper.span.validate_for!(revision)
      wrapper.children.size.should eq(3)
      wrapper.name.should be_nil
      wrapper.value.should be_nil
      wrapper.call_form.should be_nil

      body = tree.resolve(wrapper.children[0])
      body.kind.should eq(AdamasV2::SyntaxNodeKind::NonemptyHashLiteral)
      nonempty_hash_text(revision, body.span).should eq(body_source)
      nonempty_hash_children!(tree, revision, body, pair_sources)

      key_type = tree.resolve(wrapper.children[1])
      value_type = tree.resolve(wrapper.children[2])
      key_type.span.validate_for!(revision)
      value_type.span.validate_for!(revision)
      nonempty_hash_text(revision, key_type.span).should eq(key_type_source)
      nonempty_hash_text(revision, value_type.span).should eq(value_type_source)
      if value_type_source.starts_with?("Array(")
        value_type.kind.to_s.should eq("GenericType")
        value_type.children.size.should eq(2)
        nonempty_hash_text(revision, tree.resolve(value_type.children[1]).span).should eq("Int32")
      else
        key_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
        value_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      end
    end
  end

  it "does not publish a tree for a first-key newline before its arrow or malformed pairs" do
    {
      {"first-arrow-newline", "class HashMalformedProbe\n  def value\n    {1\n      => 2}\n  end\nend\n"},
      {"missing-value", "class HashMalformedProbe\n  def value\n    {1 => }\n  end\nend\n"},
      {"missing-pair-comma", "class HashMalformedProbe\n  def value\n    {1 => 2 3 => 4}\n  end\nend\n"},
      {"newline-before-of-does-not-attach", "{1 => 2}\n of Int32 => String\n"},
      {"newline-before-type-arrow", "{1 => 2} of Int32\n => String\n"},
      {"missing-populated-value-type", "{1 => 2} of Int32 =>\n"},
      {"type-headed-double-suffix", "Hash(Int32, Int32){1 => 2} of Int32 => Int32\n"},
    }.each do |label, source|
      _revision, result = nonempty_hash_parse(source, label)
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), label
      result.tree.should be_nil, label
      result.root.should be_nil, label
      result.issue.should_not be_nil, label
    end
  end
end

describe "type-headed collection literals" do
  it "keeps a generic Map head separate from its brace hash body" do
    source = "Map(String, Int32){\"key\" => 1}\n"
    revision, result = nonempty_hash_parse(source, "type-headed-map-red")
    tree = nonempty_hash_complete!(result, "type-headed Map literal")
    literal = tree.nodes.find { |node| node.kind.to_s == "CustomCollectionLiteral" }.not_nil!

    literal.children.size.should eq(2)
    head = tree.resolve(literal.children[0])
    body = tree.resolve(literal.children[1])
    head.kind.to_s.should eq("GenericType")
    nonempty_hash_text(revision, head.span).should eq("Map(String, Int32)")
    body.kind.should eq(AdamasV2::SyntaxNodeKind::NonemptyHashLiteral)
    nonempty_hash_text(revision, literal.span).should eq("Map(String, Int32){\"key\" => 1}")
    nonempty_hash_text(revision, body.span).should eq("{\"key\" => 1}")
    nonempty_hash_children!(tree, revision, body, ["\"key\"", "1"] of String)
  end

  it "composes qualified and nested generic heads with ordered brace hash pairs" do
    source = "::Map(String, Int32){1 => \"one\",}\nCrystal::Map(String, Array(Int32)) {\"a\" => [1, 2], \"b\" => [3, 4]}\n"
    revision, result = nonempty_hash_parse(source, "type-headed-map-composition")
    tree = nonempty_hash_complete!(result, "type-headed Map composition")

    cases = [
      {"::Map(String, Int32){1 => \"one\",}", "::Map(String, Int32)", ["1", "\"one\""] of String},
      {"Crystal::Map(String, Array(Int32)) {\"a\" => [1, 2], \"b\" => [3, 4]}", "Crystal::Map(String, Array(Int32))", ["\"a\"", "[1, 2]", "\"b\"", "[3, 4]"] of String},
    ]
    cases.each do |literal_source, head_source, element_sources|
      literal = tree.nodes.find do |node|
        node.kind.to_s == "CustomCollectionLiteral" && nonempty_hash_text(revision, node.span) == literal_source
      end.not_nil!
      literal.children.size.should eq(2)
      literal.span.validate_for!(revision)
      nonempty_hash_text(revision, literal.span).should eq(literal_source)

      head = tree.resolve(literal.children[0])
      head.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
      nonempty_hash_text(revision, head.span).should eq(head_source)
      head_base = tree.resolve(head.children.first)
      head_base.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      head_base.path_is_absolute.should eq(head_source.starts_with?("::"))
      body = tree.resolve(literal.children[1])
      body.kind.should eq(AdamasV2::SyntaxNodeKind::NonemptyHashLiteral)
      nonempty_hash_text(revision, body.span).should eq(literal_source[literal_source.index('{').not_nil!..])
      nonempty_hash_children!(tree, revision, body, element_sources)
    end
  end

  it "keeps ordinary hashes and calls outside the type-headed literal wrapper" do
    source = "{1 => 2}\nbuild {3}\n"
    revision, result = nonempty_hash_parse(source, "type-headed-map-controls")
    tree = nonempty_hash_complete!(result, "type-headed Map controls")

    tree.nodes.count { |node| node.kind.to_s == "CustomCollectionLiteral" }.should eq(0)
    ordinary = nonempty_hash_node!(tree, revision, "{1 => 2}")
    nonempty_hash_children!(tree, revision, ordinary, ["1", "2"] of String)
    call_block = tree.nodes.find do |node|
      node.kind.call_with_block? && nonempty_hash_text(revision, node.span) == "build {3}"
    end.not_nil!
    call_block.children.size.should be >= 2
  end

  it "rejects empty, named-tuple, mixed, and typed-of custom hash forms without a tree" do
    {
      {"empty", "Map{}\n"},
      {"named-tuple", "Foo{key: 1}\n"},
      {"mixed", "Map{\"key\" => 1, 2}\n"},
      {"typed-of", "Map{\"key\" => 1} of String\n"},
      {"missing-close", "Map{\"key\" => 1\n"},
    }.each do |label, source|
      _revision, result = nonempty_hash_parse(source, "type-headed-map-rejected-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Rejected), label
      result.tree.should be_nil, label
      result.root.should be_nil, label
      result.issue.should_not be_nil, label
    end
  end

  it "authenticates custom literal child order and exact outer span" do
    source = "Map(String, Int32){\"a\" => 1, \"b\" => 2}\n"
    revision, result = nonempty_hash_parse(source, "type-headed-map-layout")
    tree = nonempty_hash_complete!(result, "type-headed Map layout")
    literal = tree.nodes.find { |node| node.kind.to_s == "CustomCollectionLiteral" }.not_nil!
    head = tree.resolve(literal.children[0])
    body = tree.resolve(literal.children[1])

    SyntaxTreeMutationHelpers.rebase_reachable(tree, "custom-map-identity") { |node| node }
    wrong_order = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "custom-map-order") do |node|
        node.ref == literal.ref ? nonempty_hash_copy(node, children: [body.ref, head.ref]) : node
      end
    end
    wrong_order.message.not_nil!.should_not be_empty

    wrong_pairs = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "custom-map-pair-order") do |node|
        if node.ref == body.ref
          nonempty_hash_copy(node, children: body.children.reverse)
        else
          node
        end
      end
    end
    wrong_pairs.message.not_nil!.should_not be_empty

    clipped = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "custom-map-span") do |node|
        node.ref == literal.ref ? nonempty_hash_copy(node, span: head.span) : node
      end
    end
    clipped.message.not_nil!.should_not be_empty
  end
end

private def nonempty_hash_copy(
  node : AdamasV2::SyntaxNode,
  span : AdamasV2::SourceSpan = node.span,
  children : Array(AdamasV2::NodeRef) = node.children,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    span,
    node.name,
    node.value,
    children,
    node.call_form,
    node.name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    node.end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span,
    node.multi_assignment_layout,
    external_parameter_name: node.external_parameter_name,
    float_literal: node.float_literal
  )
end
