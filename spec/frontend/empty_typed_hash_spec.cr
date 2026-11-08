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

  it "composes an empty typed hash as the fallback of a bound logical-or" do
    empty_typed_hash_expect_complete(
      "class Probe\n  def empty\n    {} of Int32 => Set(String)\n  end\nend\n",
      "logical-or-empty-hash-control",
      "Int32",
      "Set(String)",
      "Path",
      "GenericType"
    )

    source = "class Probe\n  def value(parameter_names_by_method : Hash(Int32, Set(String)))\n    parameter_names_by_method || {} of Int32 => Set(String)\n  end\nend\n"
    revision, result = empty_typed_hash_parse(source, "bound-logical-or-empty-hash")
    issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    result.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{result.status}, issue=#{issue}"

    tree = result.tree.not_nil!
    logical = tree.nodes.find(&.kind.or?).not_nil!
    logical.children.size.should eq(2)
    logical.span.validate_for!(revision)
    empty_typed_hash_source_text(revision, logical.span).should eq("parameter_names_by_method || {} of Int32 => Set(String)")

    left = tree.resolve(logical.children[0])
    left.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    left.name.should eq("parameter_names_by_method")
    empty_typed_hash_source_text(revision, left.span).should eq("parameter_names_by_method")

    right = tree.resolve(logical.children[1])
    right.kind.to_s.should eq("HashLiteral")
    empty_typed_hash_source_text(revision, right.span).should eq("{} of Int32 => Set(String)")

    call_source = "class Probe\n  def value(parameter_names_by_method : Hash(Int32, Set(String)))\n    consume(parameter_names_by_method || {} of Int32 => Set(String))\n  end\nend\n"
    call_revision, call_result = empty_typed_hash_parse(call_source, "logical-or-empty-hash-call-argument")
    call_issue = call_result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    call_result.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{call_result.status}, issue=#{call_issue}"
    call_tree = call_result.tree.not_nil!
    consume = call_tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    consume.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    consume.children.size.should eq(1)
    argument_or = call_tree.resolve(consume.children.first)
    argument_or.kind.or?.should be_true
    argument_or.children.size.should eq(2)
    argument_local = call_tree.resolve(argument_or.children.first)
    argument_local.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    argument_local.name.should eq("parameter_names_by_method")
    argument_hash = call_tree.resolve(argument_or.children.last)
    argument_hash.kind.to_s.should eq("HashLiteral")
    empty_typed_hash_source_text(call_revision, argument_hash.span).should eq("{} of Int32 => Set(String)")
  end

  it "preserves grouping and precedence in nested logical fallback composition" do
    grouped_source = "class Probe\n  def value(parameter_names_by_method : Hash(Int32, Set(String))?)\n    parameter_names_by_method || ({} of Int32 => Set(String))\n  end\nend\n"
    grouped_revision, grouped_result = empty_typed_hash_parse(grouped_source, "grouped-logical-or-empty-hash")
    grouped_issue = grouped_result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    grouped_result.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{grouped_result.status}, issue=#{grouped_issue}"
    grouped_tree = grouped_result.tree.not_nil!
    grouped_or = grouped_tree.nodes.find(&.kind.or?).not_nil!
    grouped_or.children.size.should eq(2)
    empty_typed_hash_source_text(grouped_revision, grouped_or.span).should eq("parameter_names_by_method || ({} of Int32 => Set(String))")
    grouped_left = grouped_tree.resolve(grouped_or.children.first)
    grouped_left.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    grouped_left.name.should eq("parameter_names_by_method")
    grouped_right = grouped_tree.resolve(grouped_or.children.last)
    grouped_right.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    grouped_right.children.size.should eq(1)
    grouped_hash = grouped_tree.resolve(grouped_right.children.first)
    grouped_hash.kind.to_s.should eq("HashLiteral")
    empty_typed_hash_source_text(grouped_revision, grouped_hash.span).should eq("{} of Int32 => Set(String)")

    and_source = "class Probe\n  def value(enabled : Bool, parameter_names_by_method : Hash(Int32, Set(String))?)\n    enabled && (parameter_names_by_method || {} of Int32 => Set(String))\n  end\nend\n"
    and_revision, and_result = empty_typed_hash_parse(and_source, "and-grouped-logical-or-empty-hash")
    and_issue = and_result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    and_result.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{and_result.status}, issue=#{and_issue}"
    and_tree = and_result.tree.not_nil!
    conjunction = and_tree.nodes.find { |node| node.kind.to_s == "And" }.not_nil!
    conjunction.children.size.should eq(2)
    empty_typed_hash_source_text(and_revision, conjunction.span).should eq("enabled && (parameter_names_by_method || {} of Int32 => Set(String))")
    enabled = and_tree.resolve(conjunction.children.first)
    enabled.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    enabled.name.should eq("enabled")
    grouped_or = and_tree.resolve(conjunction.children.last)
    grouped_or.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    grouped_or.children.size.should eq(1)
    logical_or = and_tree.resolve(grouped_or.children.first)
    logical_or.kind.or?.should be_true
    logical_or.children.size.should eq(2)
    bound_local = and_tree.resolve(logical_or.children.first)
    bound_local.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    bound_local.name.should eq("parameter_names_by_method")
    fallback = and_tree.resolve(logical_or.children.last)
    fallback.kind.to_s.should eq("HashLiteral")
    empty_typed_hash_source_text(and_revision, fallback.span).should eq("{} of Int32 => Set(String)")
  end

  it "keeps an unbound identifier on the implicit-call side of a hash fallback" do
    source = "class Probe\n  def value\n    missing_parameter_names || {} of Int32 => Set(String)\n  end\nend\n"
    _revision, result = empty_typed_hash_parse(source, "unbound-logical-or-empty-hash")
    issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    result.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{result.status}, issue=#{issue}"
    tree = result.tree.not_nil!
    logical = tree.nodes.find(&.kind.or?).not_nil!
    missing = tree.resolve(logical.children.first)
    missing.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    missing.call_form.should eq(AdamasV2::CallForm::Implicit)
    missing.name.should eq("missing_parameter_names")
    missing.children.should be_empty
    tree.resolve(logical.children.last).kind.to_s.should eq("HashLiteral")
  end

  it "composes a grouped instance-variable fallback into an each block" do
    source = "class Probe\n  def fallback\n    (@parameter_names_by_method || {} of Int32 => Set(String)).each do |method_index, names|\n      method_index\n    end\n  end\nend\n"
    revision, result = empty_typed_hash_parse(source, "grouped-ivar-fallback-each")
    issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    result.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{result.status}, issue=#{issue}"
    tree = result.tree.not_nil!
    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    wrapper.children.size.should eq(2)
    each_call = tree.resolve(wrapper.children.first)
    each_call.kind.call?.should be_true
    each_call.name.should eq("each")
    each_call.children.size.should eq(1)
    receiver_group = tree.resolve(each_call.children.first)
    receiver_group.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    receiver_group.children.size.should eq(1)
    fallback = tree.resolve(receiver_group.children.first)
    fallback.kind.or?.should be_true
    fallback.children.size.should eq(2)
    ivar = tree.resolve(fallback.children.first)
    ivar.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
    ivar.name.should eq("@parameter_names_by_method")
    hash = tree.resolve(fallback.children.last)
    hash.kind.to_s.should eq("HashLiteral")
    empty_typed_hash_source_text(revision, hash.span).should eq("{} of Int32 => Set(String)")
    block = tree.resolve(wrapper.children.last)
    block.kind.block?.should be_true
    block.block_parameters.map(&.name).should eq(["method_index", "names"])
    block.children.size.should eq(1)
    body_local = tree.resolve(block.children.first)
    body_local.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    body_local.name.should eq("method_index")
  end

  it "preserves scalar lowering refusal after operator composition is admitted" do
    scalar_source = "1 + 2\n"
    scalar_revision, scalar_parse = empty_typed_hash_parse(scalar_source, "scalar-add-control")
    scalar_parse.status.should eq(AdamasV2::ParseStatus::Complete)
    scalar_tree = scalar_parse.tree.not_nil!
    AdamasV2::ScalarLowerer.new(scalar_revision).lower(scalar_tree).success?.should be_true

    source = "1 + ({} of Int32 => String)\n"
    revision, result = empty_typed_hash_parse(source, "scalar-add-hash-refusal")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    lowered = AdamasV2::ScalarLowerer.new(revision).lower(tree)
    lowered.success?.should be_false
    lowered.tree.should be_nil
    lowered.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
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

  it "keeps inferred hashes, named tuples, and splats outside the typed-empty slice" do
    sources = {
      {"class Probe\n  def value\n    {}\n  end\nend\n", "inferred-empty"},
      {"class Probe\n  def value\n    {answer: 1}\n  end\nend\n", "named-tuple"},
      {"class Probe\n  def value\n    {**items} of Int32 => String\n  end\nend\n", "hash-splat"},
    }

    sources.each do |source, label|
      empty_typed_hash_expect_not_complete(source, label)
    end

    source = "class Probe\n  def value\n    {1 => 2} of Int32 => Int32\n  end\nend\n"
    revision, result = empty_typed_hash_parse(source, "populated-typed-hash")
    issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    result.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{result.status}, issue=#{issue}"

    tree = result.tree.not_nil!
    wrapper = tree.nodes.find do |node|
      node.kind.to_s == "TypedHashLiteral" && empty_typed_hash_source_text(revision, node.span) == "{1 => 2} of Int32 => Int32"
    end.not_nil!
    wrapper.span.validate_for!(revision)
    wrapper.children.size.should eq(3)

    body = tree.resolve(wrapper.children[0])
    body.kind.should eq(AdamasV2::SyntaxNodeKind::NonemptyHashLiteral)
    empty_typed_hash_source_text(revision, body.span).should eq("{1 => 2}")
    body.children.size.should eq(2)
    empty_typed_hash_source_text(revision, tree.resolve(body.children[0]).span).should eq("1")
    empty_typed_hash_source_text(revision, tree.resolve(body.children[1]).span).should eq("2")

    key_type = tree.resolve(wrapper.children[1])
    value_type = tree.resolve(wrapper.children[2])
    key_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    value_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    empty_typed_hash_source_text(revision, key_type.span).should eq("Int32")
    empty_typed_hash_source_text(revision, value_type.span).should eq("Int32")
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

  it "keeps a source-owned template conditional distinct from an empty typed hash" do
    source = "class Probe\n  def value\n    {% if flag %}1{% end %}\n  end\nend\n"
    revision, result = empty_typed_hash_parse(source, "template-if-source")
    issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    result.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{result.status}, issue=#{issue}"

    tree = result.tree.not_nil!
    conditionals = tree.nodes.select { |node| node.kind.to_s == "MacroTemplateIf" }
    conditionals.size.should eq(1)
    conditional = conditionals.first
    opener = "{% if flag %}"
    close = "{% end %}"
    start_byte = source.byte_index(opener).not_nil!.to_i64
    close_start = source.byte_index(close, start_byte.to_i).not_nil!.to_i64
    close_end = close_start + close.bytesize.to_i64
    conditional.span.start_byte.should eq(start_byte)
    conditional.span.end_byte.should eq(close_end)
    empty_typed_hash_source_text(revision, conditional.span).should eq("#{opener}1#{close}")
    conditional.end_span.not_nil!.start_byte.should eq(close_end - 2_i64)
    conditional.end_span.not_nil!.end_byte.should eq(close_end)
    conditional.children.size.should eq(2)

    condition = tree.resolve(conditional.children[0])
    condition.kind.to_s.should eq("Var")
    condition.name.should eq("flag")
    empty_typed_hash_source_text(revision, condition.span).should eq("flag")
    body = tree.resolve(conditional.children[1])
    body.kind.to_s.should eq("MacroTemplateBody")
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

  it "composes empty typed hashes on either side of binary addition" do
    {
      {"hash-left", "({} of Int32 => String) + 1", 0},
      {"hash-right", "1 + ({} of Int32 => String)", 1},
    }.each do |label, expression, hash_child_index|
      source = "class Probe\n  def value\n    #{expression}\n  end\nend\n"
      tree = empty_typed_hash_expect_complete(
        source,
        label,
        "Int32",
        "String"
      )
      addition = tree.nodes.find do |node|
        node.kind.call? && node.call_form == AdamasV2::CallForm::Operator && node.name == "+"
      end.not_nil!
      addition.children.size.should eq(2)
      empty_typed_hash_source_text(tree.revision, addition.span).should eq(expression)
      operator_span = addition.name_span.not_nil!
      operator_start = source.index("+").not_nil!.to_i64
      operator_span.start_byte.should eq(operator_start)
      operator_span.end_byte.should eq(operator_start + 1)
      String.new(tree.revision.bytes[operator_span.start_byte.to_i...operator_span.end_byte.to_i]).should eq("+")

      grouped_hash = tree.resolve(addition.children[hash_child_index])
      grouped_hash.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
      grouped_hash.children.size.should eq(1)
      hash = tree.resolve(grouped_hash.children.first)
      hash.kind.to_s.should eq("HashLiteral")
      empty_typed_hash_source_text(tree.revision, hash.span).should eq("{} of Int32 => String")
      other = tree.resolve(addition.children[1 - hash_child_index])
      other.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      other.value.should eq("1")
    end
  end

  it "composes a grouped empty typed hash under prefix not" do
    expression = "!({} of Int32 => String)"
    source = "class Probe\n  def value\n    #{expression}\n  end\nend\n"
    tree = empty_typed_hash_expect_complete(source, "prefix-not-hash", "Int32", "String")
    negation = tree.nodes.find { |node| node.kind == AdamasV2::SyntaxNodeKind::Not }.not_nil!
    negation.children.size.should eq(1)
    String.new(tree.revision.bytes[negation.span.start_byte.to_i...negation.span.end_byte.to_i]).should eq(expression)
    grouped_hash = tree.resolve(negation.children.first)
    grouped_hash.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    grouped_hash.children.size.should eq(1)
    hash = tree.resolve(grouped_hash.children.first)
    hash.kind.to_s.should eq("HashLiteral")
    empty_typed_hash_source_text(tree.revision, hash.span).should eq("{} of Int32 => String")
  end

  it "continues to refuse empty typed hash receiver and index composition" do
    sources = {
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

  it "keeps a missing logical fallback unpublished" do
    empty_typed_hash_expect_not_complete(
      "class Probe\n  def value\n    true ||\n  end\nend\n",
      "missing-logical-fallback"
    )
  end
end
