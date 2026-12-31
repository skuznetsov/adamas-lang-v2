require "../spec_helper"

private def typed_literal_interpolation_marker : String
  String.build do |io|
    io << '#'
    io << '{'
  end
end

private def typed_literal_interpolation_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("typed-literal-interpolation", "mem://typed-literal-interpolation/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def typed_literal_interpolation_publish_array(source : String, label : String, start_byte : Int64) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("typed-literal-interpolation", "mem://typed-literal-interpolation/#{label}", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "typed-literal-interpolation-#{label}")
  segment_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  path_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  array_ref = AdamasV2::NodeRef.new(arena, 2_i64)
  type_start = start_byte + 6
  finish_byte = start_byte + 10
  segment = AdamasV2::SyntaxNode.new(
    segment_ref,
    AdamasV2::SyntaxNodeKind::PathSegment,
    AdamasV2::SourceSpan.new(revision, type_start, finish_byte),
    "Item",
    nil,
    [] of AdamasV2::NodeRef
  )
  path = AdamasV2::SyntaxNode.new(
    path_ref,
    AdamasV2::SyntaxNodeKind::Path,
    AdamasV2::SourceSpan.new(revision, type_start, finish_byte),
    nil,
    nil,
    [segment_ref]
  )
  array = AdamasV2::SyntaxNode.new(
    array_ref,
    AdamasV2::SyntaxNodeKind::ArrayLiteral,
    AdamasV2::SourceSpan.new(revision, start_byte, finish_byte),
    nil,
    nil,
    [path_ref]
  )
  AdamasV2::SyntaxTree.new(revision, arena, array_ref, [segment, path, array])
end

private def typed_literal_interpolation_source_with_array(label : String, suffix : String = "") : {String, Int64}
  source = String.build do |io|
    io << "prefix \""
    io << typed_literal_interpolation_marker
    io << "[] of Item"
    io << suffix
  end
  {source, source.index("[] of Item").not_nil!.to_i64}
end

private def typed_literal_interpolation_index_bracket_queries(source : String, first : Int64, second : Int64) : {Bool, Bool}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("typed-literal-interpolation", "mem://typed-literal-interpolation/index-query", "root"),
    source.to_slice
  )
  AdamasV2.test_typed_literal_interpolation_index_bracket_queries(revision, first, second)
end

module AdamasV2
  def self.test_typed_literal_interpolation_index_bracket_queries(revision : SourceRevision, first : Int64, second : Int64) : {Bool, Bool}
    index = TypedLiteralSourceIndex.new(revision)
    {index.authored_open_bracket?(first), index.authored_open_bracket?(second)}
  end
end

describe "typed literal source ownership across interpolation" do
  it "keeps the public parser's minimal interpolated-string suffix complete" do
    marker = typed_literal_interpolation_marker
    source = String.build do |io|
      io << "\"expected a "
      io << marker
      io << "description} path\"\n[] of NodeRef\n"
    end
    result = typed_literal_interpolation_parse(source, "minimal-red")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.tree.not_nil!.nodes.count { |node| node.kind.array_literal? }.should eq(1)
  end

  it "counts authored arrays and hashes after an interpolated string" do
    marker = typed_literal_interpolation_marker
    source = String.build do |io|
      io << "class TypedLiteralInterpolationProbe\n"
      io << "  def arrays\n    \"prefix "
      io << marker
      io << "name}\"\n    [] of Item\n  end\n"
      io << "  def hashes\n    \"prefix "
      io << marker
      io << "name}\"\n    {} of String => Item\n  end\n"
      io << "end\n"
    end
    result = typed_literal_interpolation_parse(source, "suffix-array-hash")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.count { |node| node.kind.array_literal? }.should eq(1)
    tree.nodes.count { |node| node.kind.hash_literal? }.should eq(1)
  end

  it "indexes typed arrays and hashes inside simple and nested interpolations" do
    marker = typed_literal_interpolation_marker
    source = String.build do |io|
      io << "class TypedLiteralInterpolationProbe\n  def inside\n"
      io << "    \"array " << marker << "[] of Item}\"\n"
      io << "    \"hash " << marker << "{} of String => Item}\"\n"
      io << "    \"outer " << marker << "\"inner " << marker << "[] of Item}\"}\"\n"
      io << "  end\nend\n"
    end
    result = typed_literal_interpolation_parse(source, "nested-interpolation")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.count { |node| node.kind.array_literal? }.should eq(2)
    tree.nodes.count { |node| node.kind.hash_literal? }.should eq(1)
  end

  it "ignores delimiter spellings in string text while indexing interpolation code" do
    marker = typed_literal_interpolation_marker
    source = String.build do |io|
      io << "class TypedLiteralInterpolationProbe\n  def value\n"
      io << "    \"fake [] {} {[]} " << marker << "[] of Item}\"\n"
      io << "  end\nend\n"
    end
    result = typed_literal_interpolation_parse(source, "text-delimiters")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.count { |node| node.kind.array_literal? }.should eq(1)
    tree.nodes.count { |node| node.kind.hash_literal? }.should eq(0)
  end

  it "does not treat opaque-looking StringText prefixes as scan boundaries" do
    marker = typed_literal_interpolation_marker
    ["%", "\\\\", "<<name", "{{", "#<loc:", ":[]"].each_with_index do |prefix, index|
      source = String.build do |io|
        io << "\"" << prefix << " " << marker << "name}\"\n[] of Item\n"
      end
      result = typed_literal_interpolation_parse(source, "opaque-text-#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      result.tree.not_nil!.nodes.count { |node| node.kind.array_literal? }.should eq(1)
    end
  end

  it "restores outer named-call roles after fresh interpolation roles" do
    marker = typed_literal_interpolation_marker
    source = String.build do |io|
      io << "class TypedLiteralInterpolationProbe\n  def value\n"
      io << "    consume(label: \"prefix " << marker
      io << "inner(items:[] of Item)}\", values:[] of Item)\n"
      io << "  end\nend\n"
    end
    result = typed_literal_interpolation_parse(source, "named-key-isolation")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.tree.not_nil!.nodes.count { |node| node.kind.array_literal? }.should eq(2)
  end

  it "does not publish interpolation brackets before the enclosing literal closes" do
    unclosed, unclosed_start = typed_literal_interpolation_source_with_array("unclosed")
    error = expect_raises(ArgumentError) do
      typed_literal_interpolation_publish_array(unclosed, "unclosed", unclosed_start)
    end
    error.message.should eq("ArrayLiteral requires one scanner-authenticated source bracket pair")

    unsupported, unsupported_start = typed_literal_interpolation_source_with_array("unsupported", "}\\q\"")
    error = expect_raises(ArgumentError) do
      typed_literal_interpolation_publish_array(unsupported, "unsupported", unsupported_start)
    end
    error.message.should eq("ArrayLiteral requires one scanner-authenticated source bracket pair")
  end

  it "does not publish a closed child string before its outer interpolation closes" do
    marker = typed_literal_interpolation_marker
    source = String.build do |io|
      io << "\"outer " << marker
      io << "\"inner " << marker << "[] of Item}\""
    end
    start_byte = source.index("[] of Item").not_nil!.to_i64
    error = expect_raises(ArgumentError) do
      typed_literal_interpolation_publish_array(source, "nested-parent-unclosed", start_byte)
    end
    error.message.should eq("ArrayLiteral requires one scanner-authenticated source bracket pair")
  end

  it "keeps later interpolation provenance available after a negative StringText query" do
    marker = typed_literal_interpolation_marker
    source = String.build do |io|
      io << "\"fake [] of Item " << marker << "[] of Item}\""
    end
    first = source.index("[] of Item").not_nil!.to_i64
    second = source.rindex("[] of Item").not_nil!.to_i64
    fake_result, authored_result = typed_literal_interpolation_index_bracket_queries(source, first, second)
    fake_result.should be_false
    authored_result.should be_true
  end

  it "does not grant array provenance to fake delimiters in StringText" do
    marker = typed_literal_interpolation_marker
    source = String.build do |io|
      io << "\"fake [] of Item " << marker << "value}\""
    end
    fake_start = source.index("[] of Item").not_nil!.to_i64
    error = expect_raises(ArgumentError) do
      typed_literal_interpolation_publish_array(source, "forged-string-text", fake_start)
    end
    error.message.should eq("ArrayLiteral requires one scanner-authenticated source bracket pair")
  end

  it "finds typed literals behind every literal, macro and command" do
    [
      "{{ x }}\nb = [] of Item", "{% if x %}\n{% end %}\nb = [] of Item",
      "a = `ls`\nb = [] of Item", "a = /[{]/\nb = [] of Item", "a = '['\nb = [] of Item",
      "a <<c\nb = [] of Item", "# [\nb = [] of Item", "a ? c : [] of Item",
      "f(k:[] of Item)", "f([] of Item) { [1] }",
    ].each_with_index do |source, index|
      result = typed_literal_interpolation_parse(source, "literal-prefix-#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{source}: #{result.issue.try(&.message)}"
      offset = source.index("[] of").not_nil!
      arrays = result.tree.not_nil!.nodes.select { |node| node.kind.array_literal? && node.span.start_byte == offset }
      arrays.size.should eq(1), source
    end
  end
end
