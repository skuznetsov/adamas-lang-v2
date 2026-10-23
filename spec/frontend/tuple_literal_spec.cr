require "../spec_helper"

private def tuple_literal_parse(
  source : String,
  label : String,
) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("tuple-literal-spec", "mem://tuple-literal/#{label}", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def tuple_literal_text(revision : AdamasV2::SourceRevision, node : AdamasV2::SyntaxNode) : String
  String.new(revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def tuple_literal_byte_index(source : String, needle : String, start_byte : Int32 = 0) : Int32?
  haystack = source.to_slice
  pattern = needle.to_slice
  return nil if pattern.empty? || start_byte < 0 || start_byte + pattern.size > haystack.size

  last_start = haystack.size - pattern.size
  (start_byte..last_start).each do |candidate|
    found = true
    pattern.size.times do |offset|
      if haystack[candidate + offset] != pattern[offset]
        found = false
        break
      end
    end
    return candidate if found
  end
  nil
end

private def tuple_literal_nodes(tree : AdamasV2::SyntaxTree) : Array(AdamasV2::SyntaxNode)
  tree.nodes.select { |node| node.kind.to_s == "TupleLiteral" }
end

private def tuple_literal_forged_string_owner_tree(
  source : String,
  label : String,
  tuple_name : String? = nil,
  opening_byte : Int64? = nil,
  reverse_children : Bool = false,
  tuple_end_byte : Int64? = nil,
  wrong_child_revision : Bool = false,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("tuple-literal-forged-owner", "mem://tuple-literal/forged/#{label}", "root"),
    source.to_slice
  )
  child_revision = if wrong_child_revision
                     AdamasV2::SourceRevision.capture(
                       AdamasV2::SourceUnitKey.new("tuple-literal-forged-owner-other", "mem://tuple-literal/forged/#{label}/other", "root"),
                       source.to_slice
                     )
                   else
                     revision
                   end
  opening = opening_byte || source.index("{").not_nil!.to_i64
  arena = AdamasV2::ArenaId.create(revision, "tuple-literal-forged-owner-#{label}")
  span = ->(first : Int64, last : Int64) { AdamasV2::SourceSpan.new(revision, first, last) }
  child_span = ->(first : Int64, last : Int64) { AdamasV2::SourceSpan.new(child_revision, first, last) }

  one_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  one = AdamasV2::SyntaxNode.new(
    one_ref,
    AdamasV2::SyntaxNodeKind::NumberLiteral,
    child_span.call(opening + 1, opening + 2),
    nil,
    "1",
    [] of AdamasV2::NodeRef,
    integer_literal: AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal)
  )

  two_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  two = AdamasV2::SyntaxNode.new(
    two_ref,
    AdamasV2::SyntaxNodeKind::NumberLiteral,
    child_span.call(opening + 3, opening + 4),
    nil,
    "2",
    [] of AdamasV2::NodeRef,
    integer_literal: AdamasV2::IntegerLiteralPayload.new("2", 2_i64, AdamasV2::IntegerLiteralKind::Decimal)
  )

  tuple_ref = AdamasV2::NodeRef.new(arena, 2_i64)
  tuple = AdamasV2::SyntaxNode.new(
    tuple_ref,
    AdamasV2::SyntaxNodeKind.parse("TupleLiteral"),
    span.call(opening, tuple_end_byte || opening + 5),
    tuple_name,
    nil,
    reverse_children ? [two_ref, one_ref] : [one_ref, two_ref]
  )
  AdamasV2::SyntaxTree.new(revision, arena, tuple_ref, [one, two, tuple])
end

private def tuple_literal_forged_empty_tree(source : String, label : String) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("tuple-literal-forged-empty", "mem://tuple-literal/forged/#{label}", "root"),
    source.to_slice
  )
  opening = source.index("{").not_nil!.to_i64
  arena = AdamasV2::ArenaId.create(revision, "tuple-literal-empty-#{label}")
  ref = AdamasV2::NodeRef.new(arena, 0_i64)
  tuple = AdamasV2::SyntaxNode.new(
    ref,
    AdamasV2::SyntaxNodeKind.parse("TupleLiteral"),
    AdamasV2::SourceSpan.new(revision, opening, opening + 2),
    nil,
    nil,
    [] of AdamasV2::NodeRef
  )
  AdamasV2::SyntaxTree.new(revision, arena, ref, [tuple])
end

private def tuple_literal_forged_hash_child_owner_tree : AdamasV2::SyntaxTree
  source = "{ {} of Int32 => Int32, 2 }"
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("tuple-literal-forged-hash-child", "mem://tuple-literal/forged/hash-child", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "tuple-literal-forged-hash-child")
  span = ->(first : Int32, last : Int32) {
    AdamasV2::SourceSpan.new(revision, first.to_i64, last.to_i64)
  }

  key_start = source.index("Int32").not_nil!
  value_start = source.index("Int32", key_start + 1).not_nil!
  inner_opening = source.index("{", 1).not_nil!
  value = source.rindex("2").not_nil!
  outer_close = source.rindex("}").not_nil!

  key_segment_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  key_segment = AdamasV2::SyntaxNode.new(
    key_segment_ref,
    AdamasV2::SyntaxNodeKind::PathSegment,
    span.call(key_start, key_start + 5),
    "Int32",
    nil,
    [] of AdamasV2::NodeRef
  )
  key_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  key = AdamasV2::SyntaxNode.new(
    key_ref,
    AdamasV2::SyntaxNodeKind::Path,
    span.call(key_start, key_start + 5),
    nil,
    nil,
    [key_segment_ref]
  )

  value_segment_ref = AdamasV2::NodeRef.new(arena, 2_i64)
  value_segment = AdamasV2::SyntaxNode.new(
    value_segment_ref,
    AdamasV2::SyntaxNodeKind::PathSegment,
    span.call(value_start, value_start + 5),
    "Int32",
    nil,
    [] of AdamasV2::NodeRef
  )
  value_ref = AdamasV2::NodeRef.new(arena, 3_i64)
  value_path = AdamasV2::SyntaxNode.new(
    value_ref,
    AdamasV2::SyntaxNodeKind::Path,
    span.call(value_start, value_start + 5),
    nil,
    nil,
    [value_segment_ref]
  )

  hash_ref = AdamasV2::NodeRef.new(arena, 4_i64)
  hash = AdamasV2::SyntaxNode.new(
    hash_ref,
    AdamasV2::SyntaxNodeKind::HashLiteral,
    span.call(inner_opening, value_start + 5),
    nil,
    nil,
    [key_ref, value_ref]
  )

  number_ref = AdamasV2::NodeRef.new(arena, 5_i64)
  number = AdamasV2::SyntaxNode.new(
    number_ref,
    AdamasV2::SyntaxNodeKind::NumberLiteral,
    span.call(value, value + 1),
    nil,
    "2",
    [] of AdamasV2::NodeRef,
    integer_literal: AdamasV2::IntegerLiteralPayload.new("2", 2_i64, AdamasV2::IntegerLiteralKind::Decimal)
  )
  tuple_ref = AdamasV2::NodeRef.new(arena, 6_i64)
  tuple = AdamasV2::SyntaxNode.new(
    tuple_ref,
    AdamasV2::SyntaxNodeKind.parse("TupleLiteral"),
    span.call(0, outer_close + 1),
    nil,
    nil,
    [hash_ref, number_ref]
  )

  AdamasV2::SyntaxTree.new(
    revision,
    arena,
    tuple_ref,
    [key_segment, key, value_segment, value_path, hash, number, tuple]
  )
end

private def tuple_literal_expect_tree_free_refusal(source : String, label : String) : Nil
  _revision, result = tuple_literal_parse(source, label)
  result.status.complete?.should be_false, label
  result.tree.should be_nil
  result.root.should be_nil
  result.issue.should_not be_nil
end

describe "ordinary tuple literal syntax" do
  it "parses a compact module, constant, class, and method fixture with ordered nested elements" do
    source = File.read("#{__DIR__}/fixtures/tuple_literal/ordinary.cr")
    revision, result = tuple_literal_parse(source, "representative-fixture")
    issue = result.issue.try { |item| "#{item.code}: #{item.message} @#{item.range.start_byte}...#{item.range.end_byte}" } || "none"
    result.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{result.status}, issue=#{issue}"

    tree = result.tree.not_nil!
    tuples = tuple_literal_nodes(tree)
    tuples.size.should eq(9)
    tuple_texts = tuples.map { |node| tuple_literal_text(revision, node) }
    tuple_texts.should contain("{1, 2}")
    tuple_texts.should contain("{1, {2, 3}}")
    tuple_texts.should contain("{2, 3}")
    tuple_texts.should contain("{1}")
    tuple_texts.any? do |text|
      text.starts_with?("{\n") && text.includes?("2,\n") && text.ends_with?("}")
    end.should be_true

    singleton_trailing_source = "class TrailingSingleton\n  def value\n    {1,}\n  end\nend\n"
    singleton_revision, singleton_result = tuple_literal_parse(singleton_trailing_source, "singleton-trailing-comma")
    singleton_result.status.should eq(AdamasV2::ParseStatus::Complete)
    singleton_tuples = tuple_literal_nodes(singleton_result.tree.not_nil!)
    singleton_tuples.size.should eq(1)
    singleton_tuple = singleton_tuples.first
    tuple_literal_text(singleton_revision, singleton_tuple).should eq("{1,}")
    singleton_tuple.children.size.should eq(1)

    ordinary_method = tree.nodes.find { |node| node.kind.method_def? && node.name == "ordinary" }.not_nil!
    ordinary = tuples.find do |node|
      node.span.start_byte >= ordinary_method.span.start_byte &&
        node.span.end_byte <= ordinary_method.span.end_byte
    end.not_nil!
    tuple_literal_text(revision, ordinary)[0].should eq('{')
    tuple_literal_text(revision, ordinary)[-1].should eq('}')
    ordinary.children.map { |ref| tuple_literal_text(revision, tree.resolve(ref)) }.should eq(["1", "2"])

    nested_method = tree.nodes.find { |node| node.kind.method_def? && node.name == "nested" }.not_nil!
    nested = tuples.find do |node|
      tuple_literal_text(revision, node) == "{1, {2, 3}}" &&
        node.span.start_byte >= nested_method.span.start_byte && node.span.end_byte <= nested_method.span.end_byte
    end.not_nil!
    nested.children.map { |ref| tuple_literal_text(revision, tree.resolve(ref)) }.should eq(["1", "{2, 3}"])

    trivia_method = tree.nodes.find { |node| node.kind.method_def? && node.name == "trivia_prefix" }.not_nil!
    trivia_tuple = tuples.find { |node| node.span.start_byte > trivia_method.span.start_byte && node.span.end_byte <= trivia_method.span.end_byte }.not_nil!
    tuple_literal_text(revision, trivia_tuple).should eq("{7, 8}")

    char_method = tree.nodes.find { |node| node.kind.method_def? && node.name == "char_prefix" }.not_nil!
    char_nodes = tree.nodes.select do |node|
      node.kind.to_s == "CharLiteral" && node.span.start_byte >= char_method.span.start_byte && node.span.end_byte <= char_method.span.end_byte
    end.sort_by(&.span.start_byte)
    char_nodes.size.should eq(2)
    char_nodes.each do |char_node|
      char_node.span.end_byte.should be < tuples.find { |node| node.span.start_byte > char_node.span.end_byte }.not_nil!.span.start_byte
    end

    pair_assignment = tree.nodes.find do |node|
      node.kind.assign? && tuple_literal_text(revision, tree.resolve(node.children.first)) == "PAIR"
    end.not_nil!
    tree.resolve(pair_assignment.children.last).kind.to_s.should eq("TupleLiteral")
  end

  it "keeps typed empty hashes and attached call blocks on their existing owners" do
    source = "class Probe\n  def typed_hash_control\n    {} of Int32 => Int32\n  end\n\n  def block_control\n    consume do\n      11\n    end\n  end\nend\n"
    revision, result = tuple_literal_parse(source, "existing-brace-owners")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    hashes = tree.nodes.select { |node| node.kind.to_s == "HashLiteral" }
    hashes.size.should eq(1)
    tuple_literal_text(revision, hashes.first).should eq("{} of Int32 => Int32")
    tree.nodes.count(&.kind.call_with_block?).should eq(1)
    tuple_literal_nodes(tree).should be_empty
  end

  it "admits a typed hash as a tuple element" do
    nested_hash_source = "class Probe\n  def value\n    { {} of Int32 => Int32, 2}\n  end\nend\n"
    _nested_revision, nested_result = tuple_literal_parse(nested_hash_source, "typed-hash-tuple-child")
    nested_result.status.should eq(AdamasV2::ParseStatus::Complete), nested_result.issue.try(&.message)
    nested_tree = nested_result.tree.not_nil!
    nested_tuple = tuple_literal_nodes(nested_tree).first
    nested_tuple.children.size.should eq(2)
    nested_tree.resolve(nested_tuple.children.first).kind.to_s.should eq("HashLiteral")

    forged = tuple_literal_forged_hash_child_owner_tree
    forged_root = forged.resolve(forged.root)
    forged_root.kind.to_s.should eq("TupleLiteral")
    forged.resolve(forged_root.children.first).kind.to_s.should eq("HashLiteral")
  end

  it "preserves a later tuple after a typed-hash and character prefix" do
    prefix_source = "class Probe\n  def value\n    {} of Int32 => Int32\n    '\\n'\n    {3, 4}\n  end\nend\n"
    _prefix_revision, prefix_result = tuple_literal_parse(prefix_source, "typed-hash-before-char-and-tuple")
    prefix_result.status.should eq(AdamasV2::ParseStatus::Complete), prefix_result.issue.try(&.message)
    prefix_tree = prefix_result.tree.not_nil!
    prefix_tree.nodes.any? { |node| node.kind.to_s == "HashLiteral" }.should be_true
    tuple_literal_nodes(prefix_tree).map { |node| tuple_literal_text(_prefix_revision, node) }.should eq(["{3, 4}"])
  end

  it "distinguishes contiguous macro braces from spaced nested tuples" do
    nested_source = "class Probe\n  def value\n    { {1} }\n  end\nend\n"
    _revision, nested_result = tuple_literal_parse(nested_source, "spaced-nested-tuple")
    nested_result.status.should eq(AdamasV2::ParseStatus::Complete), nested_result.issue.try(&.message)
    nested = tuple_literal_nodes(nested_result.tree.not_nil!)
    nested.size.should eq(2)
    outer = nested.max_by(&.span.end_byte).not_nil!
    nested_result.tree.not_nil!.resolve(outer.children.first).kind.to_s.should eq("TupleLiteral")

    macro_source = "class Probe\n  def value\n    {{1}}\n  end\nend\n"
    macro_start = tuple_literal_byte_index(macro_source, "{{1}}").not_nil!.to_i64
    revision, macro_result = tuple_literal_parse(macro_source, "contiguous-macro-braces")
    macro_result.status.should eq(AdamasV2::ParseStatus::Complete), macro_result.issue.try(&.message)
    macro_tree = macro_result.tree.not_nil!
    macro_wrapper = macro_tree.nodes.find(&.kind.macro_output_expression?).not_nil!
    macro_wrapper.span.start_byte.should eq(macro_start)
    macro_wrapper.span.end_byte.should eq(macro_start + "{{1}}".bytesize.to_i64)
    tuple_literal_text(revision, macro_wrapper).should eq("{{1}}")
    macro_tree.nodes.any?(&.kind.tuple_literal?).should be_false
    macro_number = macro_tree.resolve(macro_wrapper.children.first)
    macro_number.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    macro_number.value.should eq("1")
    macro_number.span.start_byte.should eq(macro_start + 2)
    macro_number.span.end_byte.should eq(macro_start + 3)
    tuple_literal_text(revision, macro_number).should eq("1")
  end

  it "admits an attached call block as a tuple element" do
    source = "class Probe\n  def value\n    {consume { 11 }, 2}\n  end\nend\n"
    revision, result = tuple_literal_parse(source, "tuple-call-block-element")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tuple = tree.nodes.find(&.kind.tuple_literal?).not_nil!
    tuple.children.size.should eq(2)
    first = tree.resolve(tuple.children[0])
    first.kind.call_with_block?.should be_true
    first.children.size.should eq(2)
    call = tree.resolve(first.children[0])
    call.kind.call?.should be_true
    call.name.should eq("consume")
    block = tree.resolve(first.children[1])
    block.kind.block?.should be_true
    block.children.size.should eq(1)
    block_value = tree.resolve(block.children[0])
    block_value.kind.number_literal?.should be_true
    tuple_literal_text(revision, block_value).should eq("11")
    second = tree.resolve(tuple.children[1])
    second.kind.number_literal?.should be_true
    tuple_literal_text(revision, second).should eq("2")
  end

  it "preserves existing expression prefixes before a tuple" do
    cases = [
      {"typed-local", "class Probe\n  def value\n    typed : Int32 = 2\n    {3, 4}\n  end\nend\n"},
      {"floor-division", "class Probe\n  def value\n    quotient = 8 // 2\n    {3, 4}\n  end\nend\n"},
      {"ternary", "class Probe\n  def value\n    selected = true ? 1 : 2\n    {3, 4}\n  end\nend\n"},
      {"exclusive-index-range", "module Probe\n  def self.read(bytes : Bytes, lower : Int32, upper : Int32) : Bytes\n    bytes[lower...upper]\n    {3, 4}\n  end\nend\n"},
      {"binary-shift", "class Probe\n  def value\n    shifted = 1 << 2\n    {3, 4}\n  end\nend\n"},
    ]
    cases.each do |label, source|
      revision, result = begin
        tuple_literal_parse(source, "prefix-#{label}")
      rescue error : ArgumentError
        raise ArgumentError.new("#{label}: #{error.message}")
      end
      issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{issue}"
      tuples = tuple_literal_nodes(result.tree.not_nil!)
      tuples.size.should eq(1), label
      tuple_literal_text(revision, tuples.first).should eq("{3, 4}"), label
    end
  end

  it "admits nested tuples and calls in a nominal constant initializer" do
    source = "module Probe\n  PAIR = {1, {2, forbidden(3)}}\nend\n"
    revision, result = tuple_literal_parse(source, "nested-disallowed-constant-descendant")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    assignment = tree.nodes.find do |node|
      node.kind.assign? && tree.resolve(node.children.first).kind.path?
    end.not_nil!
    assignment.children.size.should eq(2)
    tuple_literal_text(revision, tree.resolve(assignment.children.first)).should eq("PAIR")

    outer = tree.resolve(assignment.children.last)
    outer.kind.to_s.should eq("TupleLiteral")
    outer.children.size.should eq(2)
    tuple_literal_text(revision, outer).should eq("{1, {2, forbidden(3)}}")
    first = tree.resolve(outer.children.first)
    first.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    first.value.should eq("1")
    tuple_literal_text(revision, first).should eq("1")

    inner = tree.resolve(outer.children.last)
    inner.kind.to_s.should eq("TupleLiteral")
    inner.children.size.should eq(2)
    tuple_literal_text(revision, inner).should eq("{2, forbidden(3)}")
    second = tree.resolve(inner.children.first)
    second.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    second.value.should eq("2")
    tuple_literal_text(revision, second).should eq("2")

    call = tree.resolve(inner.children.last)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("forbidden")
    call.children.size.should eq(1)
    tuple_literal_text(revision, call).should eq("forbidden(3)")
    argument = tree.resolve(call.children.first)
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    argument.value.should eq("3")
    tuple_literal_text(revision, argument).should eq("3")
  end

  it "dispatches ordinary fat-arrow braces to NonemptyHashLiteral, not TupleLiteral" do
    source = "class Probe\n  def value\n    {\"x\" => 1}\n  end\nend\n"
    revision, result = tuple_literal_parse(source, "ordinary-hash-dispatch")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    hashes = tree.nodes.select { |node| node.kind.to_s == "NonemptyHashLiteral" }
    hashes.size.should eq(1)
    tuple_literal_nodes(tree).should be_empty

    hash = hashes.first
    hash_start = tuple_literal_byte_index(source, "{\"x\" => 1}").not_nil!.to_i64
    hash.span.start_byte.should eq(hash_start)
    hash.span.end_byte.should eq(hash_start + "{\"x\" => 1}".bytesize.to_i64)
    hash.children.size.should eq(2)

    key = tree.resolve(hash.children[0])
    key.kind.should eq(AdamasV2::SyntaxNodeKind::StringLiteral)
    tuple_literal_text(revision, key).should eq("\"x\"")
    key.span.start_byte.should eq(tuple_literal_byte_index(source, "\"x\"").not_nil!.to_i64)
    key.span.end_byte.should eq(key.span.start_byte + "\"x\"".bytesize.to_i64)

    value = tree.resolve(hash.children[1])
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    value.value.should eq("1")
    tuple_literal_text(revision, value).should eq("1")
    value.span.start_byte.should eq(tuple_literal_byte_index(source, "=> 1").not_nil!.to_i64 + 3)
    value.span.end_byte.should eq(value.span.start_byte + 1)
  end

  it "refuses named-tuple, splat, and newline-before-comma forms without a partial tree" do
    sources = [
      {"named-tuple", "class Probe\n  def value\n    {label: 1}\n  end\nend\n"},
      {"splat", "class Probe\n  def value\n    {*1}\n  end\nend\n"},
      {"newline-before-comma", "class Probe\n  def value\n    {1\n    , 2}\n  end\nend\n"},
      {"newline-before-later-comma", "class Probe\n  def value\n    {1, 2\n    , 3}\n  end\nend\n"},
      {"newline-before-comma-crlf", "class Probe\r\n  def value\r\n    {1\r\n    , 2}\r\n  end\r\nend\r\n"},
      {"heredoc-body-tuple", "class Probe\n  def value\n    <<-TXT\n{1,2}\nTXT\n  end\nend\n"},
      {"plain-shift-heredoc-spelling", "class Probe\n  def value\n    <<TXT\n{1,2}\nTXT\n  end\nend\n"},
    ]
    sources.each do |label, source|
      tuple_literal_expect_tree_free_refusal(source, label)
    end
  end

  it "preserves CRLF tuple element separators and rejects CRLF before a comma" do
    source = "class Probe\r\n  def value\r\n    {\r\n      1,\r\n      2,\r\n    }\r\n  end\r\nend\r\n"
    revision, result = begin
      tuple_literal_parse(source, "crlf-control")
    rescue error : ArgumentError
      raise ArgumentError.new("crlf-control: #{error.message}")
    end
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tuple = tuple_literal_nodes(result.tree.not_nil!).first
    tuple_literal_text(revision, tuple).should eq("{\r\n      1,\r\n      2,\r\n    }")
    tuple.children.map { |ref| tuple_literal_text(revision, result.tree.not_nil!.resolve(ref)) }.should eq(["1", "2"])

    tuple_literal_expect_tree_free_refusal("class Probe\r\n  def value\r\n    {1, 2\r\n    , 3}\r\n  end\r\nend\r\n", "crlf-before-comma")
  end

  it "rejects tuple-shaped trees that borrow braces from a quoted string or comment" do
    kind = AdamasV2::SyntaxNodeKind.parse?("TupleLiteral")
    kind.try(&.to_s).should eq("TupleLiteral")

    if kind
      standalone = tuple_literal_forged_string_owner_tree("{1,2}", "standalone-valid-control")
      standalone_root = standalone.resolve(standalone.root)
      standalone_root.kind.to_s.should eq("TupleLiteral")
      standalone_root.children.size.should eq(2)

      expect_raises(ArgumentError) do
        tuple_literal_forged_string_owner_tree("\"{1,2}\"", "quoted-string")
      end
      expect_raises(ArgumentError) do
        tuple_literal_forged_string_owner_tree("# {1,2}\n", "line-comment")
      end
      expect_raises(ArgumentError) do
        tuple_literal_forged_string_owner_tree("%q({1,2})", "percent-string")
      end
      expect_raises(ArgumentError) do
        tuple_literal_forged_string_owner_tree("`echo {1,2}`", "backtick")
      end
      expect_raises(ArgumentError) do
        tuple_literal_forged_string_owner_tree("/a{1,2}/", "regex")
      end
      expect_raises(ArgumentError) do
        tuple_literal_forged_string_owner_tree("puts /{1,2}/", "regex-after-call")
      end
      expect_raises(ArgumentError) do
        tuple_literal_forged_string_owner_tree("value\n/{1,2}/", "regex-after-newline")
      end
      expect_raises(ArgumentError) do
        tuple_literal_forged_string_owner_tree("value\n%q({1,2})", "percent-string-after-newline")
      end
      expect_raises(ArgumentError) do
        tuple_literal_forged_string_owner_tree("puts %q({1,2})", "percent-string-after-call")
      end
      expect_raises(ArgumentError) do
        tuple_literal_forged_string_owner_tree("<<-TXT\n{1,2}\nTXT\n", "heredoc-dash")
      end
      expect_raises(ArgumentError) do
        tuple_literal_forged_string_owner_tree("{{{1,2}}}", "macro-body-inner-tuple", nil, 2_i64)
      end
      expect_raises(ArgumentError) do
        tuple_literal_forged_string_owner_tree("{{ {1,2} }}", "spaced-macro-body-inner-tuple", nil, 3_i64)
      end
      expect_raises(ArgumentError) do
        tuple_literal_forged_string_owner_tree("{{ {1,2}", "unterminated-macro-body-inner-tuple", nil, 3_i64)
      end
      expect_raises(ArgumentError) do
        tuple_literal_forged_string_owner_tree("{1 2}", "missing-comma")
      end
      expect_raises(ArgumentError) do
        tuple_literal_forged_string_owner_tree("{1,2}", "unexpected-name", "forged")
      end
      reordered = expect_raises(ArgumentError) do
        tuple_literal_forged_string_owner_tree("{1,2}", "reordered", nil, nil, reverse_children: true)
      end
      reordered.message.should eq("syntax child spans must be ordered and non-overlapping")
      out_of_span = expect_raises(ArgumentError) do
        tuple_literal_forged_string_owner_tree("{1,2}", "out-of-span", nil, nil, tuple_end_byte: 4_i64)
      end
      out_of_span.message.should eq("TupleLiteral children must be nonempty, source ordered, and contained by its braces")
      wrong_revision = expect_raises(ArgumentError) do
        tuple_literal_forged_string_owner_tree("{1,2}", "wrong-revision", nil, nil, wrong_child_revision: true)
      end
      wrong_revision.message.should eq("source span belongs to a different source revision")
      forged_outer_span = expect_raises(ArgumentError) do
        tuple_literal_forged_string_owner_tree("{1,2}x", "forged-outer-span", nil, nil, tuple_end_byte: 6_i64)
      end
      forged_outer_span.message.not_nil!.should contain("TupleLiteral requires source-owned braces and exact comma/trivia gaps")
      expect_raises(ArgumentError) do
        tuple_literal_forged_empty_tree("{}", "empty")
      end
    end
  end

  it "advances past the real LexerKeywords tuple before reporting later unsupported syntax" do
    source = File.read("src/adamas_v2/frontend/lex_scan_candidate.cr")
    marker = "KEYWORDS = {"
    marker_start = tuple_literal_byte_index(source, marker).not_nil!
    opening_byte = marker_start + marker.bytesize - 1
    close_marker = tuple_literal_byte_index(source, "\n    }", opening_byte).not_nil!
    closing_byte_exclusive = close_marker + "\n    }".bytesize
    source_bytes = source.to_slice
    String.new(source_bytes[marker_start...opening_byte + 1]).should eq(marker)
    source_bytes[opening_byte].should eq(0x7b_u8)
    String.new(source_bytes[close_marker...closing_byte_exclusive]).should eq("\n    }")
    source_bytes[closing_byte_exclusive - 1].should eq(0x7d_u8)

    revision, result = tuple_literal_parse(source, "real-lexer-keywords-progress")
    if result.status.complete?
      result.tree.should_not be_nil
    else
      result.status.should eq(AdamasV2::ParseStatus::Unsupported)
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
      issue.range.start_byte.should be >= closing_byte_exclusive,
        "issue=#{issue.range.start_byte}...#{issue.range.end_byte}, tuple_close_exclusive=#{closing_byte_exclusive}"
      span = issue.range.as(AdamasV2::SourceSpan)
      # The parser's later unsupported frontier can move as lexer policy evolves;
      # the contract here is progress beyond the already-valid tuple.
      span.end_byte.should be > span.start_byte
      span.end_byte.should be <= revision.byte_size
    end
  end

  it "keeps parsed tuples outside the current native scalar lowering slice" do
    source = File.read("#{__DIR__}/fixtures/tuple_literal/ordinary.cr")
    revision, result = tuple_literal_parse(source, "native-fail-closed")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tuple = tuple_literal_nodes(tree).first
    lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [tuple.ref], tuple.span)
    lowering.tree.should be_nil
    diagnostic = lowering.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.message.should eq("syntax node is outside the scalar slice")
  end
end
