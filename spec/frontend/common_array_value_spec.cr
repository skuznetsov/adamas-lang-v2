require "../spec_helper"

private def common_array_value_parse(
  source : String,
  label : String,
) : Tuple(AdamasV2::SourceRevision, AdamasV2::ParseResult)
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-array-value-spec", "mem://common-array-value/#{label}", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def common_array_value_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  span.validate_for!(revision)
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def common_array_value_expect_complete(
  source : String,
  label : String,
) : Tuple(AdamasV2::SourceRevision, AdamasV2::SyntaxTree)
  revision, result = common_array_value_parse(source, label)
  issue = result.issue.try do |item|
    range = item.range
    "#{item.code}: #{item.message} at #{range.start_byte}..#{range.end_byte}"
  end || "none"
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: status=#{result.status}, issue=#{issue}"
  result.issue.should be_nil
  {revision, result.tree.not_nil!}
end

private def common_array_value_expect_tree_free(
  source : String,
  label : String,
) : AdamasV2::ParseResult
  _revision, result = common_array_value_parse(source, label)
  result.status.complete?.should be_false, "#{label}: unexpectedly complete"
  result.tree.should be_nil
  result.root.should be_nil
  result.issue.should_not be_nil
  result
end

private def common_array_value_method_body(
  tree : AdamasV2::SyntaxTree,
  name : String,
) : AdamasV2::SyntaxNode
  method = tree.nodes.find { |node| node.kind.method_def? && node.name == name }.not_nil!
  body = tree.resolve(method.children.last)
  body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
  body.children.size.should eq(1)
  tree.resolve(body.children.first)
end

private def common_array_value_methods_source(expressions : Array(Tuple(String, String))) : String
  source = "class CommonArrayValueExpressionProbe\n"
  expressions.each do |name, expression|
    source += "  def #{name}(flag : Bool, values : Array)\n    #{expression}\n  end\n"
  end
  source + "end\n"
end

describe "empty typed arrays as common expression values" do
  it "composes the measured direct and grouped operators with their source-owned operands" do
    expressions = [
      {"plus_left", "[] of Int32 + 1"},
      {"plus_grouped_right", "1 + ([] of Int32)"},
      {"or_left", "[] of Int32 || flag"},
      {"or_right", "flag || [] of Int32"},
      {"and_left", "[] of Bool && flag"},
      {"and_right", "flag && [] of Bool"},
      {"not_direct", "![] of Int32"},
      {"not_grouped", "!([] of Int32)"},
      {"ternary", "true ? [] of Int32 : [] of String"},
      {"ternary_nullable_type", "true ? [] of Int32? : [] of Bool"},
      {"ternary_union_type", "true ? [] of Int32 | String : [] of Bool"},
      {"ternary_generic_type", "true ? [] of Array(Int32) : [] of Bool"},
      {"ternary_grouped_type", "true ? [] of (Int32 | String) : [] of Bool"},
      {"range", "([] of Int32)..([] of String)"},
    ]
    expected_array_sources = {
      "plus_left"             => ["[] of Int32"],
      "plus_grouped_right"    => ["[] of Int32"],
      "or_left"               => ["[] of Int32"],
      "or_right"              => ["[] of Int32"],
      "and_left"              => ["[] of Bool"],
      "and_right"             => ["[] of Bool"],
      "not_direct"            => ["[] of Int32"],
      "not_grouped"           => ["[] of Int32"],
      "ternary"               => ["[] of Int32", "[] of String"],
      "ternary_nullable_type" => ["[] of Int32?", "[] of Bool"],
      "ternary_union_type"    => ["[] of Int32 | String", "[] of Bool"],
      "ternary_generic_type"  => ["[] of Array(Int32)", "[] of Bool"],
      "ternary_grouped_type"  => ["[] of (Int32 | String)", "[] of Bool"],
      "range"                 => ["[] of Int32", "[] of String"],
    }
    expected_element_type_sources = {
      "plus_left"             => ["Int32"],
      "plus_grouped_right"    => ["Int32"],
      "or_left"               => ["Int32"],
      "or_right"              => ["Int32"],
      "and_left"              => ["Bool"],
      "and_right"             => ["Bool"],
      "not_direct"            => ["Int32"],
      "not_grouped"           => ["Int32"],
      "ternary"               => ["Int32", "String"],
      "ternary_nullable_type" => ["Int32?", "Bool"],
      "ternary_union_type"    => ["Int32 | String", "Bool"],
      "ternary_generic_type"  => ["Array(Int32)", "Bool"],
      "ternary_grouped_type"  => ["(Int32 | String)", "Bool"],
      "range"                 => ["Int32", "String"],
    }
    source = common_array_value_methods_source(expressions)
    revision, tree = common_array_value_expect_complete(source, "operator-and-prefix-values")

    expressions.each do |name, expression|
      body = common_array_value_method_body(tree, name)
      common_array_value_text(revision, body.span).should eq(expression)
      arrays = tree.nodes.select do |node|
        node.kind.to_s == "ArrayLiteral" &&
          body.span.start_byte <= node.span.start_byte && node.span.end_byte <= body.span.end_byte
      end.sort_by(&.span.start_byte)
      arrays.each { |array| array.span.validate_for!(revision) }
      arrays.map { |array| common_array_value_text(revision, array.span) }.should eq(expected_array_sources[name])
      element_types = arrays.map do |array|
        element_type = tree.resolve(array.children.first)
        element_type.span.validate_for!(revision)
        common_array_value_text(revision, element_type.span)
      end
      element_types.should eq(expected_element_type_sources[name])
    end

    plus_left = common_array_value_method_body(tree, "plus_left")
    plus_left.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    plus_left.call_form.should eq(AdamasV2::CallForm::Operator)
    plus_left.name.should eq("+")
    tree.resolve(plus_left.children.first).kind.to_s.should eq("ArrayLiteral")

    plus_right = common_array_value_method_body(tree, "plus_grouped_right")
    plus_right.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    plus_right.call_form.should eq(AdamasV2::CallForm::Operator)
    plus_right.name.should eq("+")
    grouped_right = tree.resolve(plus_right.children.last)
    grouped_right.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    tree.resolve(grouped_right.children.first).kind.to_s.should eq("ArrayLiteral")

    {"or_left", "or_right"}.each do |name|
      body = common_array_value_method_body(tree, name)
      body.kind.should eq(AdamasV2::SyntaxNodeKind::Or)
      body.children.size.should eq(2)
    end
    {"and_left", "and_right"}.each do |name|
      body = common_array_value_method_body(tree, name)
      body.kind.should eq(AdamasV2::SyntaxNodeKind::And)
      body.children.size.should eq(2)
    end

    not_direct = common_array_value_method_body(tree, "not_direct")
    not_direct.kind.should eq(AdamasV2::SyntaxNodeKind::Not)
    tree.resolve(not_direct.children.first).kind.to_s.should eq("ArrayLiteral")
    not_grouped = common_array_value_method_body(tree, "not_grouped")
    not_grouped.kind.should eq(AdamasV2::SyntaxNodeKind::Not)
    tree.resolve(not_grouped.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)

    ternary = common_array_value_method_body(tree, "ternary")
    ternary.kind.should eq(AdamasV2::SyntaxNodeKind::Ternary)
    ternary.children.size.should eq(3)
    ternary.span.start_byte.should eq(source.index("true ?").not_nil!.to_i64)
    common_array_value_text(revision, tree.resolve(ternary.children.first).span).should eq("true")
    common_array_value_text(revision, tree.resolve(ternary.children[1]).span).should eq("[] of Int32")
    common_array_value_text(revision, tree.resolve(ternary.children[2]).span).should eq("[] of String")
    {
      {"ternary_nullable_type", AdamasV2::SyntaxNodeKind::NilableType},
      {"ternary_union_type", AdamasV2::SyntaxNodeKind::UnionType},
      {"ternary_generic_type", AdamasV2::SyntaxNodeKind::GenericType},
      {"ternary_grouped_type", AdamasV2::SyntaxNodeKind::GroupedType},
    }.each do |name, type_kind|
      typed_ternary = common_array_value_method_body(tree, name)
      typed_ternary.kind.should eq(AdamasV2::SyntaxNodeKind::Ternary)
      typed_ternary.children.size.should eq(3)
      true_array = tree.resolve(typed_ternary.children[1])
      true_array.kind.to_s.should eq("ArrayLiteral")
      element_type = tree.resolve(true_array.children.first)
      element_type.kind.should eq(type_kind)
      false_array = tree.resolve(typed_ternary.children[2])
      false_array.kind.to_s.should eq("ArrayLiteral")
      common_array_value_text(revision, false_array.span).should eq("[] of Bool")
    end
    grouped_array = tree.resolve(common_array_value_method_body(tree, "ternary_grouped_type").children[1])
    tree.resolve(tree.resolve(grouped_array.children.first).children.first).kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
    range = common_array_value_method_body(tree, "range")
    range.kind.should eq(AdamasV2::SyntaxNodeKind::RangeLiteral)
    range.children.size.should eq(2)
    range.children.each { |ref| tree.resolve(ref).kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen) }
  end

  it "stops only the expression-owned top-level type before logical or" do
    source = <<-CRYSTAL
      class CommonArrayValueTypeBoundaryProbe
        def union_element
          [] of Int32 | String
        end

        def logical_or(flag : Bool)
          [] of Int32 || flag
        end
      end
      CRYSTAL
    revision, tree = common_array_value_expect_complete(source, "top-level-or-vs-type-union")

    union_array = tree.nodes.find do |node|
      node.kind.to_s == "ArrayLiteral" && common_array_value_text(revision, node.span) == "[] of Int32 | String"
    end.not_nil!
    union_type = tree.resolve(union_array.children.first)
    union_type.kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
    common_array_value_text(revision, union_type.span).should eq("Int32 | String")

    logical = common_array_value_method_body(tree, "logical_or")
    logical.kind.should eq(AdamasV2::SyntaxNodeKind::Or)
    tree.resolve(logical.children.first).kind.to_s.should eq("ArrayLiteral")

    common_array_value_expect_tree_free(
      "class Probe\n  def invalid\n    [] of Array(Int32 || String)\n  end\nend\n",
      "nested-type-logical-or"
    )
    common_array_value_expect_tree_free(
      "class Probe\n  def invalid(value : Array(Int32 || String))\n    value\n  end\nend\n",
      "annotation-nested-type-logical-or"
    )
    common_array_value_expect_tree_free(
      "class Probe\n  def invalid(value : Int32 || String)\n    value\n  end\nend\n",
      "annotation-top-level-logical-or"
    )
    common_array_value_expect_tree_free(
      "class Probe\n  def invalid\n    [] of (Int32 || String)\n  end\nend\n",
      "grouped-type-logical-or"
    )
    [
      {"class Probe\n  def invalid\n    true ? [] of Array(Int32 : String) : [] of Bool\n  end\nend\n", "nested-generic-type-colon-in-ternary", AdamasV2::ParseStatus::Rejected},
      {"class Probe\n  def invalid\n    true ? [] of (Int32 : String) : [] of Bool\n  end\nend\n", "nested-grouped-type-colon-in-ternary", AdamasV2::ParseStatus::Unsupported},
    ].each do |source, label, expected_status|
      invalid = common_array_value_expect_tree_free(source, label)
      invalid.status.should eq(expected_status), label
    end
    common_array_value_expect_tree_free(
      "class Probe\n  def invalid\n    [] of Int32 : [] of String\n  end\nend\n",
      "stray-colon-without-ternary"
    )
    common_array_value_expect_tree_free(
      "class Probe\n  def invalid\n    [] of Int32 ||\n  end\nend\n",
      "missing-logical-or-right-operand"
    )
    common_array_value_expect_tree_free(
      "class Probe\n  def invalid\n    [] of Array(Int32\n  end\nend\n",
      "malformed-nested-type-delimiter"
    )
  end

  it "allows grouped typed arrays in postfix roles but rejects a direct value receiver" do
    expressions = [
      {"grouped_call", "([] of Int32).size"},
      {"grouped_nil_predicate", "([] of Int32).nil?"},
      {"grouped_cast", "([] of Int32).as(Array)"},
      {"grouped_nilable_cast", "([] of Int32).as?(Array)"},
      {"grouped_index_receiver", "([] of Int32)[0]"},
      {"index_array_argument", "values[[] of Int32]"},
      {"grouped_index_array_argument", "values[([] of Int32)]"},
    ]
    source = common_array_value_methods_source(expressions)
    revision, tree = common_array_value_expect_complete(source, "grouped-postfix-and-index-arguments")

    grouped_call = common_array_value_method_body(tree, "grouped_call")
    grouped_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    grouped_call.name.should eq("size")
    call_receiver = tree.resolve(grouped_call.children.first)
    call_receiver.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    tree.resolve(call_receiver.children.first).kind.to_s.should eq("ArrayLiteral")

    {"grouped_nil_predicate", "grouped_cast", "grouped_nilable_cast", "grouped_index_receiver"}.each do |name|
      body = common_array_value_method_body(tree, name)
      receiver = tree.resolve(body.children.first)
      receiver.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
      tree.resolve(receiver.children.first).kind.to_s.should eq("ArrayLiteral")
    end
    common_array_value_method_body(tree, "grouped_nil_predicate").kind.to_s.should eq("NilPredicate")

    grouped_cast = common_array_value_method_body(tree, "grouped_cast")
    grouped_cast.kind.to_s.should eq("Cast")
    tree.resolve(grouped_cast.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Path)

    grouped_nilable_cast = common_array_value_method_body(tree, "grouped_nilable_cast")
    grouped_nilable_cast.kind.to_s.should eq("NilableCast")
    tree.resolve(grouped_nilable_cast.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Path)

    grouped_index = common_array_value_method_body(tree, "grouped_index_receiver")
    grouped_index.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    grouped_index.call_form.should eq(AdamasV2::CallForm::IndexRead)
    common_array_value_text(revision, tree.resolve(grouped_index.children.first).span).should eq("([] of Int32)")

    {"index_array_argument", "grouped_index_array_argument"}.each do |name|
      index_read = common_array_value_method_body(tree, name)
      index_read.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      index_read.call_form.should eq(AdamasV2::CallForm::IndexRead)
      index_argument = tree.resolve(index_read.children.last)
      if name == "grouped_index_array_argument"
        index_argument.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
        tree.resolve(index_argument.children.first).kind.to_s.should eq("ArrayLiteral")
      else
        index_argument.kind.to_s.should eq("ArrayLiteral")
      end
    end

    [
      {"[] of Int32.size", "direct-call-receiver"},
      {"[] of Int32.nil?", "direct-nil-predicate-receiver"},
      {"[] of Int32.as(Array)", "direct-cast-receiver"},
      {"[] of Int32.as?(Array)", "direct-nilable-cast-receiver"},
    ].each do |expression, label|
      invalid = "class Probe\n  def value\n    #{expression}\n  end\nend\n"
      common_array_value_expect_tree_free(invalid, label)
    end
    static_array_source = "class Probe\n  def value\n    [] of Int32[0]\n  end\nend\n"
    revision, tree = common_array_value_expect_complete(static_array_source, "type-owned-static-array-suffix")
    array = common_array_value_method_body(tree, "value")
    array.kind.should eq(AdamasV2::SyntaxNodeKind::ArrayLiteral)
    array.children.size.should eq(1)
    common_array_value_text(revision, array.span).should eq("[] of Int32[0]")
    type_node = tree.resolve(array.children.first)
    type_node.kind.should eq(AdamasV2::SyntaxNodeKind::StaticArrayType)
    common_array_value_text(revision, type_node.span).should eq("Int32[0]")
    type_node.children.size.should eq(2)
    type_node.children.each_with_index do |child_ref, index|
      child = tree.resolve(child_ref)
      child.kind.should eq(index == 0 ? AdamasV2::SyntaxNodeKind::Path : AdamasV2::SyntaxNodeKind::NumberLiteral)
      common_array_value_text(revision, child.span).should eq(index == 0 ? "Int32" : "0")
    end

    common_array_value_expect_tree_free(
      "class Probe\n  def value\n    ([] of Int32).as?(Array(Int32))\n  end\nend\n",
      "generic-nilable-cast-target-remains-unsupported"
    )
  end

  it "inherits ordinary values in call-block, Case subject, When, and Case-arm slots" do
    call_block = <<-CRYSTAL
      class CommonArrayValueCallBlockProbe
        def value(values : Array)
          values.consume do
            [] of Int32
          end
        end
      end
      CRYSTAL
    revision, tree = common_array_value_expect_complete(call_block, "call-block-body")
    call_with_block = tree.nodes.find(&.kind.call_with_block?).not_nil!
    block = tree.resolve(call_with_block.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    array = tree.nodes.find { |node| node.kind.to_s == "ArrayLiteral" }.not_nil!
    common_array_value_text(revision, array.span).should eq("[] of Int32")
    (block.span.start_byte <= array.span.start_byte).should be_true
    (array.span.end_byte <= block.span.end_byte).should be_true

    cases = [
      {"case-subject", "[] of Int32", "class Probe\n  def value\n    case [] of Int32\n    when false\n      1\n    else\n      0\n    end\n  end\nend\n"},
      {"assignment-case-subject", "[] of Int32", "class Probe\n  def value\n    case marker = [] of Int32\n    when false\n      1\n    else\n      0\n    end\n  end\nend\n"},
      {"when-header", "[] of Bool", "class Probe\n  def value\n    case false\n    when [] of Bool\n      1\n    else\n      0\n    end\n  end\nend\n"},
      {"case-arm", "[] of Int32", "class Probe\n  def value\n    case false\n    when true\n      [] of Int32\n    else\n      0\n    end\n  end\nend\n"},
    ]
    cases.each do |label, expected_array, source|
      case_revision, case_tree = common_array_value_expect_complete(source, label)
      case_array = case_tree.nodes.find { |node| node.kind.to_s == "ArrayLiteral" }.not_nil!
      case_array.span.validate_for!(case_revision)
      common_array_value_text(case_revision, case_array.span).should eq(expected_array)
      case_tree.nodes.any?(&.kind.case?).should be_true
    end
  end

  it "publishes nonempty typed-array elements before the source-owned final type" do
    source = "class CommonArrayValueExpressionProbe\n  def values\n    [1, 2] of Int32\n  end\nend\n"
    revision, tree = common_array_value_expect_complete(source, "nonempty-typed-array-method-value")
    array = common_array_value_method_body(tree, "values")
    array.kind.should eq(AdamasV2::SyntaxNodeKind::ArrayLiteral)
    array.children.size.should eq(3)
    array.children[0, 2].each_with_index do |child_ref, index|
      child = tree.resolve(child_ref)
      child.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      common_array_value_text(revision, child.span).should eq((index + 1).to_s)
    end
    element_type = tree.resolve(array.children.last)
    element_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    common_array_value_text(revision, element_type.span).should eq("Int32")
    common_array_value_text(revision, array.span).should eq("[1, 2] of Int32")
  end

  it "keeps direct slot-root and bare boundaries intact" do
    sources = [
      {"class Probe\n  def value\n    []\n  end\nend\n", "bare-empty"},
      {"class Probe\n  @@values = [] of Int32\nend\n", "nominal-class-variable-rhs"},
      {"class Probe\n  @@values = ([] of Int32)\nend\n", "grouped-nominal-class-variable-rhs"},
      {"class Probe\n  property values = [] of Int32\nend\n", "untyped-property-rhs"},
    ]
    sources.each do |source, label|
      common_array_value_expect_tree_free(source, label)
    end
  end

  it "publishes type-headed collection values as a custom literal with ordered elements" do
    source = "class Probe\n  def value\n    Array(Int32) { 1, 2 }\n  end\nend\n"
    revision, tree = common_array_value_expect_complete(source, "type-headed-collection")
    literal = tree.nodes.find { |node| node.kind.to_s == "CustomCollectionLiteral" }.not_nil!
    literal.span.validate_for!(revision)
    common_array_value_text(revision, literal.span).should eq("Array(Int32) { 1, 2 }")
    literal.children.size.should eq(2)
    head = tree.resolve(literal.children[0])
    head.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    common_array_value_text(revision, head.span).should eq("Array(Int32)")
    body = tree.resolve(literal.children[1])
    body.kind.should eq(AdamasV2::SyntaxNodeKind::TupleLiteral)
    body.children.map { |ref| common_array_value_text(revision, tree.resolve(ref).span) }.should eq(["1", "2"] of String)
  end

  it "composes typed arrays within existing property and class-variable expression consumers" do
    sources = [
      {"nominal-class-variable", "class Probe\n  @@values = [] of Int32 + 1\nend\n", "[] of Int32"},
      {"property-initializer", "class Probe\n  property values = !([] of Int32)\nend\n", "[] of Int32"},
      {"method-class-variable-op-assign", "class Probe\n  def value\n    @@values += !([] of Int32)\n  end\nend\n", "[] of Int32"},
    ]
    sources.each do |label, source, array_source|
      revision, tree = common_array_value_expect_complete(source, label)
      arrays = tree.nodes.select { |node| node.kind.to_s == "ArrayLiteral" }
      arrays.size.should eq(1), label
      common_array_value_text(revision, arrays.first.span).should eq(array_source)
    end
  end

  it "admits typed arrays as direct and grouped ClassVariable OpAssign values" do
    sources = [
      {"direct", "class Probe\n  def value\n    @@values += [] of Int32\n  end\nend\n", "[] of Int32", false},
      {"grouped", "class Probe\n  def value\n    @@values += ([] of Int32)\n  end\nend\n", "[] of Int32", true},
    ]
    sources.each do |label, source, expected_array, grouped|
      revision, tree = common_array_value_expect_complete(source, "class-variable-op-assign-#{label}")
      assignment = tree.nodes.find(&.kind.op_assign?).not_nil!
      assignment.name.should eq("+")
      assignment.children.size.should eq(2)
      target = tree.resolve(assignment.children.first)
      target.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
      target.name.should eq("@@values")
      value = tree.resolve(assignment.children.last)
      if grouped
        value.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
        value.children.size.should eq(1)
        value = tree.resolve(value.children.first)
      end
      value.kind.to_s.should eq("ArrayLiteral")
      common_array_value_text(revision, value.span).should eq(expected_array)
      expected_value = grouped ? "(#{expected_array})" : expected_array
      common_array_value_text(revision, assignment.span).should eq("@@values += #{expected_value}")
      operator_span = assignment.name_span.not_nil!
      operator_span.validate_for!(revision)
      common_array_value_text(revision, operator_span).should eq("+=")
    end
  end
end
