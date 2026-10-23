require "../spec_helper"

private def empty_typed_hash_parse(
  source : String,
  label : String,
) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("empty-typed-hash-spec", "mem://empty-typed-hash/#{label}", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def empty_typed_hash_source_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def empty_typed_hash_expect_complete(
  source : String,
  label : String,
  expected_key : String,
  expected_value : String,
  expected_key_kind : String = "Path",
  expected_value_kind : String = "Path",
) : AdamasV2::SyntaxTree
  revision, result = empty_typed_hash_parse(source, label)
  issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: status=#{result.status}, issue=#{issue}"

  tree = result.tree.not_nil!
  hashes = tree.nodes.select { |node| node.kind.to_s == "HashLiteral" }
  hashes.size.should eq(1), label
  hash = hashes.first
  hash.span.validate_for!(revision)
  empty_typed_hash_source_text(revision, hash.span).should eq("{} of #{expected_key} => #{expected_value}")
  hash.children.size.should eq(2)

  key = tree.resolve(hash.children[0])
  value = tree.resolve(hash.children[1])
  key.kind.to_s.should eq(expected_key_kind)
  value.kind.to_s.should eq(expected_value_kind)
  empty_typed_hash_source_text(revision, key.span).should eq(expected_key)
  empty_typed_hash_source_text(revision, value.span).should eq(expected_value)
  if expected_key_kind == "Path" && !expected_key.includes?("::")
    key.children.size.should eq(1)
    tree.resolve(key.children.first).name.should eq(expected_key)
  end
  if expected_value_kind == "Path" && !expected_value.includes?("::")
    value.children.size.should eq(1)
    tree.resolve(value.children.first).name.should eq(expected_value)
  end
  tree
end

private def empty_typed_hash_expect_unsupported(source : String, label : String) : Nil
  _revision, result = empty_typed_hash_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), label
  result.tree.should be_nil
  result.root.should be_nil
  result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
end

private def empty_typed_hash_expect_not_complete(source : String, label : String) : Nil
  _revision, result = empty_typed_hash_parse(source, label)
  result.status.complete?.should be_false, label
  result.tree.should be_nil
  result.root.should be_nil
  result.issue.should_not be_nil
end

describe "empty explicitly typed hash atom" do
  it "admits a standalone method-body literal with ordinary one-segment paths" do
    empty_typed_hash_expect_complete(
      "class Probe\n  def value\n    {} of Int32 => String\n  end\nend\n",
      "standalone-method-body",
      "Int32",
      "String"
    )
  end

  it "admits a renamed pair of simple path types" do
    empty_typed_hash_expect_complete(
      "class Probe\n  def value\n    {} of KeyToken => ValueToken\n  end\nend\n",
      "renamed-path-types",
      "KeyToken",
      "ValueToken"
    )
  end

  it "preserves the existing same-line single-expression parentheses slot" do
    empty_typed_hash_expect_complete(
      "class Probe\n  def value\n    ({} of Int32 => String)\n  end\nend\n",
      "parenthesized-expression",
      "Int32",
      "String"
    )
  end

  it "admits an ordinary call argument" do
    empty_typed_hash_expect_complete(
      "class Probe\n  def value\n    consume({} of Int32 => String)\n  end\nend\n",
      "ordinary-call-argument",
      "Int32",
      "String"
    )
  end

  it "admits a return value" do
    empty_typed_hash_expect_complete(
      "class Probe\n  def value\n    return {} of Int32 => String\n  end\nend\n",
      "return-value",
      "Int32",
      "String"
    )
  end

  it "admits an existing control condition slot" do
    empty_typed_hash_expect_complete(
      "class Probe\n  def value\n    if {} of Int32 => String\n      1\n    else\n      0\n    end\n  end\nend\n",
      "if-condition",
      "Int32",
      "String"
    )
  end

  it "admits the existing unless condition slot" do
    empty_typed_hash_expect_complete(
      "class Probe\n  def value\n    unless {} of Int32 => String\n      0\n    end\n  end\nend\n",
      "unless-condition",
      "Int32",
      "String"
    )
  end

  it "admits the local assignment in the snapshot owner witness" do
    source = File.read("#{__DIR__}/fixtures/parser_source_span_full_file/empty_typed_hash_snapshot_owner.cr")
    empty_typed_hash_expect_complete(
      source,
      "snapshot-owner-fixture",
      "Int64",
      "NominalSlotView"
    )
  end

  it "admits the instance-variable assignment in the inventory owner witness" do
    source = File.read("#{__DIR__}/fixtures/parser_source_span_full_file/empty_typed_hash_inventory_owner.cr")
    empty_typed_hash_expect_complete(
      source,
      "inventory-owner-fixture",
      "NodeRef",
      "NominalCapturedPath"
    )
  end

  it "admits a typed parameter default" do
    empty_typed_hash_expect_complete(
      "class Probe\n  def initialize(values : Hash = {} of Int32 => String)\n  end\nend\n",
      "typed-parameter-default",
      "Int32",
      "String"
    )
  end

  it "admits a typed Property initializer" do
    empty_typed_hash_expect_complete(
      "class Probe\n  property values : Hash = {} of Int32 => String\nend\n",
      "typed-property-initializer",
      "Int32",
      "String"
    )
  end

  it "admits an existing WhenHeader condition" do
    empty_typed_hash_expect_complete(
      "class Probe\n  def value\n    case false\n    when {} of Int32 => String\n      1\n    else\n      0\n    end\n  end\nend\n",
      "when-header-condition",
      "Int32",
      "String"
    )
  end

  it "matches all pinned horizontal brace and marker layouts" do
    source = File.read("#{__DIR__}/fixtures/parser_source_span_full_file/empty_typed_hash_horizontal_layout.cr")
    revision, result = empty_typed_hash_parse(source, "horizontal-layouts")
    issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    result.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{result.status}, issue=#{issue}"

    expected = [
      "{} of Key => Value",
      "{ } of Key => Value",
      "{}  of  Key  =>  Value",
      "{} of Key=>Value",
      "{}of Key => Value",
      "{\t}\tof\tKey\t=>\tValue",
    ]
    tree = result.tree.not_nil!
    hashes = tree.nodes.select { |node| node.kind.to_s == "HashLiteral" }
    hashes.size.should eq(expected.size)
    hashes.each_with_index do |hash, index|
      hash.span.validate_for!(revision)
      empty_typed_hash_source_text(revision, hash.span).should eq(expected[index])
      hash.children.size.should eq(2)
      key = tree.resolve(hash.children[0])
      value = tree.resolve(hash.children[1])
      key.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      value.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      key.children.size.should eq(1)
      value.children.size.should eq(1)
      tree.resolve(key.children.first).name.should eq("Key")
      tree.resolve(value.children.first).name.should eq("Value")
    end
  end

  it "keeps inferred hashes, nonempty hashes, named tuples, control macros, and splats outside the slice" do
    sources = {
      {"class Probe\n  def value\n    {}\n  end\nend\n", "inferred-empty"},
      {"class Probe\n  def value\n    {1 => 2} of Int32 => Int32\n  end\nend\n", "nonempty"},
      {"class Probe\n  def value\n    {answer: 1}\n  end\nend\n", "named-tuple"},
      {"class Probe\n  def value\n    {% if flag %}1{% end %}\n  end\nend\n", "macro-control"},
      {"class Probe\n  def value\n    {**items} of Int32 => String\n  end\nend\n", "hash-splat"},
    }

    sources.each do |source, label|
      empty_typed_hash_expect_not_complete(source, label)
    end
  end

  it "keeps an output macro distinct from an empty typed hash literal" do
    source = "class Probe\n  def value\n    {{1}}\n  end\nend\n"
    revision, result = empty_typed_hash_parse(source, "output-macro-expression")
    issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    result.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{result.status}, issue=#{issue}"

    tree = result.tree.not_nil!
    macros = tree.nodes.select { |node| node.kind.to_s == "MacroOutputExpression" }
    macros.size.should eq(1)
    macro_node = macros.first
    macro_node.span.start_byte.should eq(28_i64)
    macro_node.span.end_byte.should eq(33_i64)
    empty_typed_hash_source_text(revision, macro_node.span).should eq("{{1}}")
    macro_node.children.size.should eq(1)

    body = tree.resolve(macro_node.children.first)
    body.kind.to_s.should eq("NumberLiteral")
    body.span.start_byte.should eq(30_i64)
    body.span.end_byte.should eq(31_i64)
    empty_typed_hash_source_text(revision, body.span).should eq("1")
    tree.nodes.count { |node| node.kind.to_s == "HashLiteral" }.should eq(0)
  end

  it "publishes recursive key and value type children in source order" do
    cases = {
      {"Array(Int32)", "String", "GenericType", "Path"},
      {"Int32", "Hash(String, Symbol)", "Path", "GenericType"},
      {"Probe::Key", "Probe::Value", "Path", "Path"},
      {"Int32 | String", "String?", "UnionType", "NilableType"},
      {"(Int32 | String)", "Array(String?)?", "GroupedType", "NilableType"},
    }

    cases.each_with_index do |(key_text, value_text, key_kind, value_kind), index|
      source = "class RecursiveEmptyTypedHashProbe\n  def value#{index}\n    {} of #{key_text} => #{value_text}\n  end\nend\n"
      tree = empty_typed_hash_expect_complete(
        source,
        "recursive-key-value-#{index}",
        key_text,
        value_text,
        key_kind,
        value_kind
      )
      hash = tree.nodes.find { |node| node.kind.to_s == "HashLiteral" }.not_nil!
      key = tree.resolve(hash.children[0])
      value = tree.resolve(hash.children[1])

      case key_kind
      when "GenericType"
        key.children.size.should eq(2)
        key.children.each { |child| tree.resolve(child).kind.should eq(AdamasV2::SyntaxNodeKind::Path) }
      when "UnionType"
        key.children.size.should eq(2)
        key.children.each { |child| tree.resolve(child).kind.should eq(AdamasV2::SyntaxNodeKind::Path) }
      when "GroupedType"
        key.children.size.should eq(1)
        tree.resolve(key.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
      end

      case value_kind
      when "GenericType"
        value.children.size.should eq(3)
        value.children.each { |child| tree.resolve(child).kind.should eq(AdamasV2::SyntaxNodeKind::Path) }
      when "NilableType"
        value.children.size.should eq(1)
        inner = tree.resolve(value.children.first)
        inner.kind.to_s.should eq(value_text == "String?" ? "Path" : "GenericType")
        if value_text == "Array(String?)?"
          inner.children.size.should eq(2)
          tree.resolve(inner.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
        end
      end
    end
  end

  it "does not authorize operators, prefix, receiver, or index composition" do
    sources = {
      {"({} of Int32 => String) + 1", "hash-left-operator"},
      {"1 + ({} of Int32 => String)", "hash-right-operator"},
      {"!({} of Int32 => String)", "prefix-composition"},
      {"({} of Int32 => String).to_s", "receiver-composition"},
      {"({} of Int32 => String).nil?", "nil-predicate-composition"},
      {"({} of Int32 => String).as?(Int32)", "nilable-cast-composition"},
      {"({} of Int32 => String)[0]", "index-composition"},
    }

    sources.each do |expression, label|
      source = "class Probe\n  def value\n    #{expression}\n  end\nend\n"
      empty_typed_hash_expect_unsupported(source, label)
    end
  end

  it "refuses hash values as index expressions while preserving ordinary indices" do
    ordinary_source = "class Probe\n  def access(items : Array(Int32), value : Int32) : Int32\n    items[0]\n  end\nend\n"
    _revision, ordinary_result = empty_typed_hash_parse(ordinary_source, "ordinary-index-control")
    issue = ordinary_result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    ordinary_result.status.should eq(AdamasV2::ParseStatus::Complete), "ordinary-index-control: #{issue}"

    ordinary_tree = ordinary_result.tree.not_nil!
    index_read = ordinary_tree.nodes.find do |node|
      node.kind.call? && node.call_form.try(&.index_read?) == true
    end.not_nil!
    index_read.children.size.should eq(2)
    ordinary_tree.resolve(index_read.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)

    sources = {
      {"items[{} of Int32 => String]", "direct-index-value"},
      {"items[({} of Int32 => String)]", "grouped-index-value"},
      {"items[{} of Int32 => String]?", "direct-safe-index-value"},
      {"items[({} of Int32 => String)]?", "grouped-safe-index-value"},
      {"items[{} of Int32 => String] = value", "direct-index-write-value"},
      {"items[({} of Int32 => String)] = value", "grouped-index-write-value"},
    }

    sources.each do |expression, label|
      source = "class Probe\n  def access(items : Array(Int32), value : Int32) : Int32\n    #{expression}\n  end\nend\n"
      empty_typed_hash_expect_unsupported(source, label)
    end
  end

  it "admits a nominal constant typed hash with source-owned key and value types" do
    empty_typed_hash_expect_complete(
      "module Probe\n  VALUE = {} of Int32 => String\nend\n",
      "nominal-constant-rhs",
      "Int32",
      "String"
    )
  end

  it "refuses untyped nominal Property and simple class-variable initializer slots" do
    sources = {
      {"class Probe\n  property values = {} of Int32 => String\nend\n", "untyped-property-rhs"},
      {"class Probe\n  @@cache = {} of Int32 => String\nend\n", "class-variable-assign-rhs"},
    }

    sources.each do |source, label|
      empty_typed_hash_expect_unsupported(source, label)
    end
  end

  it "admits an empty typed hash as a grouped ClassVariable OpAssign value" do
    source = "class Probe\n  @@cache += ({} of Int32 => String)\nend\n"
    tree = empty_typed_hash_expect_complete(
      source,
      "class-variable-op-assign-rhs",
      "Int32",
      "String"
    )
    assignment = tree.nodes.find(&.kind.op_assign?).not_nil!
    assignment.name.should eq("+")
    assignment.children.size.should eq(2)
    target = tree.resolve(assignment.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
    target.name.should eq("@@cache")
    value = tree.resolve(assignment.children.last)
    value.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    value.children.size.should eq(1)
    hash = tree.resolve(value.children.first)
    hash.kind.to_s.should eq("HashLiteral")
    operator_span = assignment.name_span.not_nil!
    operator_span.start_byte.should eq(source.index("+=").not_nil!.to_i64)
    operator_span.end_byte.should eq(operator_span.start_byte + 2)
  end

  it "refuses direct, grouped, and assignment-wrapped Case subjects and hash arm statements" do
    sources = {
      {"class Probe\n  def value\n    case {} of Int32 => String\n    when false\n      1\n    end\n  end\nend\n", "direct-case-subject"},
      {"class Probe\n  def value\n    case ({} of Int32 => String)\n    when false\n      1\n    end\n  end\nend\n", "grouped-case-subject"},
      {"class Probe\n  def value\n    case cached = {} of Int32 => String\n    when false\n      1\n    end\n  end\nend\n", "assigned-case-subject"},
      {"class Probe\n  def value\n    case false\n    when true\n      {} of Int32 => String\n    else\n      0\n    end\n  end\nend\n", "case-arm-expression"},
    }

    sources.each do |source, label|
      empty_typed_hash_expect_unsupported(source, label)
    end
  end

  it "returns typed tree-free outcomes for malformed typed-hash spellings" do
    sources = {
      {"class Probe\n  def value\n    { of Int32 => String\n  end\nend\n", "missing-close"},
      {"class Probe\n  def value\n    {} Int32 => String\n  end\nend\n", "missing-of"},
      {"class Probe\n  def value\n    {} of Int32 String\n  end\nend\n", "missing-arrow"},
      {"class Probe\n  def value\n    {} of Int32 =>\n  end\nend\n", "missing-value-type"},
    }

    sources.each do |source, label|
      empty_typed_hash_expect_not_complete(source, label)
    end
  end
end
