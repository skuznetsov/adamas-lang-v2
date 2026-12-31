require "../spec_helper"

private def empty_typed_array_parse(
  source : String,
  label : String,
  language_profile : AdamasV2::SourceLanguageProfile = AdamasV2::SourceLanguageProfile::Crystal,
) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("empty-typed-array-spec", "mem://empty-typed-array/#{label}", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision, language_profile: language_profile).parse}
end

private def empty_typed_array_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def empty_typed_array_nodes(tree : AdamasV2::SyntaxTree) : Array(AdamasV2::SyntaxNode)
  tree.nodes.select { |node| node.kind.to_s == "ArrayLiteral" }
end

private def empty_typed_array_expect_unsupported(source : String, label : String) : Nil
  _revision, result = empty_typed_array_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{label}: status=#{result.status}"
  result.tree.should be_nil
  result.root.should be_nil
  result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
end

private def empty_typed_array_expect_not_complete(source : String, label : String) : Nil
  _revision, result = empty_typed_array_parse(source, label)
  result.status.complete?.should be_false, "#{label}: unexpectedly complete"
  result.tree.should be_nil
  result.root.should be_nil
  result.issue.should_not be_nil
end

describe "empty explicitly typed array atom" do
  it "admits bare empty arrays only in the ExperimentalAdamas expression profile" do
    source = "same([], [1_i32])\n[] of Int32\nitems[0]\n"
    revision, result = empty_typed_array_parse(
      source,
      "contextual-empty-array",
      AdamasV2::SourceLanguageProfile::ExperimentalAdamas
    )
    issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    result.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{result.status}, issue=#{issue}"
    tree = result.tree.not_nil!

    same = tree.nodes.find { |node| node.kind.call? && node.name == "same" }.not_nil!
    same.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    same.children.size.should eq(2)
    inferred_empty = tree.resolve(same.children[0])
    inferred_empty.kind.should eq(AdamasV2::SyntaxNodeKind::ArrayLiteral)
    inferred_empty.children.should be_empty
    empty_typed_array_text(revision, inferred_empty.span).should eq("[]")
    nonempty = tree.resolve(same.children[1])
    nonempty.kind.should eq(AdamasV2::SyntaxNodeKind::NonemptyArrayLiteral)
    nonempty.children.size.should eq(1)

    arrays = tree.nodes.select { |node| node.kind.array_literal? }
    arrays.size.should eq(2)
    typed = arrays.find { |node| !node.children.empty? }.not_nil!
    empty_typed_array_text(revision, typed.span).should eq("[] of Int32")
    typed.children.size.should eq(1)

    index_reads = tree.nodes.select { |node| node.kind.call? && node.call_form == AdamasV2::CallForm::IndexRead }
    index_reads.size.should eq(1)
    items_index = index_reads.first
    items_index.not_nil!.name.should eq("[]")
    empty_typed_array_text(revision, items_index.not_nil!.span).should eq("items[0]")

    _crystal_revision, crystal_result = empty_typed_array_parse(source, "contextual-empty-array-crystal")
    crystal_result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    crystal_result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  end

  it "preserves an Array condition in block unless without else" do
    source = "class EmptyTypedArrayUnlessNoElseProbe\n  def condition : Bool\n    unless [] of Bool\n      false\n    end\n  end\nend\n"
    _revision, result = empty_typed_array_parse(source, "unless-array-no-else")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.count { |node| node.kind.to_s == "ArrayLiteral" }.should eq(1)
    tree.nodes.count(&.kind.unless?).should eq(1)
  end

  it "publishes the measured expression consumer slots with simple Array annotations" do
    source = <<-CRYSTAL
      module EmptyTypedArrayConsumerProbe
        class Holder
          def consume(value : Array) : Int32
            0
          end

          def defaulted(value : Array = [] of Int32) : Array
            value
          end

          def call_argument : Int32
            consume([] of Int32)
          end

          def returned : Array
            return [] of Int32
          end

          def assigned : Array
            values = [] of Int32
            values
          end

          def grouped : Array
            ([] of Int32)
          end

          def condition : Bool
            if [] of Bool
              true
            else
              false
            end
          end

          def unless_condition : Bool
            unless [] of Bool
              false
            else
              true
            end
          end

          def indexed(values : Array) : Int32
            values[0]
          end
        end
      end
      CRYSTAL

    revision, result = empty_typed_array_parse(source, "consumer-slots")
    issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    result.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{result.status}, issue=#{issue}"
    tree = result.tree.not_nil!
    arrays = empty_typed_array_nodes(tree)
    arrays.size.should eq(7)

    actual_types = arrays.map do |array|
      array.span.validate_for!(revision)
      text = empty_typed_array_text(revision, array.span)
      (text == "[] of Int32" || text == "[] of Bool").should be_true, text
      array.children.size.should eq(1)
      type_path = tree.resolve(array.children.first)
      type_path.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      type_path.children.size.should eq(1)
      segment = tree.resolve(type_path.children.first)
      segment.kind.should eq(AdamasV2::SyntaxNodeKind::PathSegment)
      segment.name.not_nil!
    end
    actual_types.sort.should eq(["Bool", "Bool", "Int32", "Int32", "Int32", "Int32", "Int32"])

    index_read = tree.nodes.find do |node|
      node.kind.call? && node.call_form.try(&.index_read?) == true
    end.not_nil!
    index_read.children.size.should eq(2)
    tree.resolve(index_read.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
  end

  it "keeps typed Property initializer and declaration controls in their existing owner" do
    source = <<-CRYSTAL
      class EmptyTypedArrayPropertyProbe
        property initialized_values : Array = [] of Int32
        property uninitialized_values : Array
      end
      CRYSTAL
    revision, result = empty_typed_array_parse(source, "typed-property-controls")
    issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    result.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{result.status}, issue=#{issue}"
    tree = result.tree.not_nil!
    arrays = empty_typed_array_nodes(tree)
    arrays.size.should eq(1)
    array = arrays.first
    empty_typed_array_text(revision, array.span).should eq("[] of Int32")
  end

  it "admits only the measured adjacent-bracket horizontal marker layouts" do
    forms = [
      "[] of Item",
      "[]of Item",
      "[]  of  Item",
      "[]\tof\tItemSuffix",
    ]
    source = "class EmptyTypedArrayLayoutProbe\n"
    forms.each_with_index do |form, index|
      source += "  def value#{index}\n    #{form}\n  end\n"
    end
    source += "end\n"

    revision, result = empty_typed_array_parse(source, "horizontal-layouts")
    issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    result.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{result.status}, issue=#{issue}"
    arrays = empty_typed_array_nodes(result.tree.not_nil!)
    arrays.size.should eq(forms.size)
    arrays.each_with_index do |array, index|
      array.span.validate_for!(revision)
      empty_typed_array_text(revision, array.span).should eq(forms[index])
      array.children.size.should eq(1)
      path = result.tree.not_nil!.resolve(array.children.first)
      path.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      path.children.size.should eq(1)
      result.tree.not_nil!.resolve(path.children.first).name.should eq(index == 3 ? "ItemSuffix" : "Item")
    end
  end

  it "keeps bare-empty arrays outside the explicitly typed array slice" do
    empty_typed_array_expect_unsupported("class Probe\n  def value\n    []\n  end\nend\n", "bare-empty")
  end

  it "publishes a type-headed collection literal with its ordered tuple body" do
    source = "class Probe\n  def value\n    Array(Int32) { 3, 4 }\n  end\nend\n"
    revision, result = empty_typed_array_parse(source, "type-headed-collection")
    issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    result.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{result.status}, issue=#{issue}"
    tree = result.tree.not_nil!
    literal = tree.nodes.find { |node| node.kind.to_s == "CustomCollectionLiteral" }.not_nil!
    literal.span.validate_for!(revision)
    empty_typed_array_text(revision, literal.span).should eq("Array(Int32) { 3, 4 }")
    literal.children.size.should eq(2)
    head = tree.resolve(literal.children[0])
    head.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    body = tree.resolve(literal.children[1])
    body.kind.should eq(AdamasV2::SyntaxNodeKind::TupleLiteral)
    body.children.map { |ref| empty_typed_array_text(revision, tree.resolve(ref).span) }.should eq(["3", "4"] of String)
  end

  it "publishes recursive type children in the existing empty-array source shape" do
    cases = {
      {"[] of Array(Int32)", "GenericType", "Array(Int32)"},
      {"[] of Probe::Item", "Path", "Probe::Item"},
      {"[] of Int32 | String", "UnionType", "Int32 | String"},
      {"[] of Array(Int32)?", "NilableType", "Array(Int32)?"},
      {"[] of (Int32 | String)", "GroupedType", "(Int32 | String)"},
    }
    source = "class RecursiveEmptyTypedArrayProbe\n"
    cases.each_with_index do |(expression, _kind, _type_text), index|
      source += "  def value#{index}\n    #{expression}\n  end\n"
    end
    source += "end\n"

    revision, result = empty_typed_array_parse(source, "recursive-type-children")
    issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    result.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{result.status}, issue=#{issue}"
    tree = result.tree.not_nil!
    arrays = empty_typed_array_nodes(tree)
    arrays.size.should eq(cases.size)

    arrays.each_with_index do |array, index|
      expression, expected_kind, expected_text = cases[index]
      array.span.validate_for!(revision)
      empty_typed_array_text(revision, array.span).should eq(expression)
      array.children.size.should eq(1)
      type_node = tree.resolve(array.children.first)
      type_node.kind.to_s.should eq(expected_kind)
      empty_typed_array_text(revision, type_node.span).should eq(expected_text)

      case expected_kind
      when "GenericType"
        type_node.children.size.should eq(2)
        type_node.children.each { |child| tree.resolve(child).kind.should eq(AdamasV2::SyntaxNodeKind::Path) }
      when "UnionType"
        type_node.children.size.should eq(2)
        type_node.children.each { |child| tree.resolve(child).kind.should eq(AdamasV2::SyntaxNodeKind::Path) }
      when "NilableType"
        type_node.children.size.should eq(1)
        tree.resolve(type_node.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
      when "GroupedType"
        type_node.children.size.should eq(1)
        tree.resolve(type_node.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
      end
    end
  end

  it "keeps direct postfix receivers outside value grammar and admits static-array types after of" do
    sources = {
      {"[] of Int32.size", "direct-call-receiver"},
      {"[] of Int32.nil?", "direct-nil-predicate-receiver"},
      {"[] of Int32.as(Array)", "direct-cast-receiver"},
      {"[] of Int32.as?(Array)", "direct-nilable-cast-receiver"},
    }
    sources.each do |expression, label|
      source = "class Probe\n  def value(values : Array)\n    #{expression}\n  end\nend\n"
      empty_typed_array_expect_not_complete(source, label)
    end

    source = "class Probe\n  def value\n    [] of Int32[0]\n  end\nend\n"
    revision, result = empty_typed_array_parse(source, "static-array-type-suffix")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    array = empty_typed_array_nodes(tree).first
    array.children.size.should eq(1)
    type_node = tree.resolve(array.children.first)
    type_node.kind.should eq(AdamasV2::SyntaxNodeKind::StaticArrayType)
    empty_typed_array_text(revision, array.span).should eq("[] of Int32[0]")
    empty_typed_array_text(revision, type_node.span).should eq("Int32[0]")
    type_node.children.size.should eq(2)
    element = tree.resolve(type_node.children[0])
    element.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    empty_typed_array_text(revision, element.span).should eq("Int32")
    size = tree.resolve(type_node.children[1])
    size.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    empty_typed_array_text(revision, size.span).should eq("0")
  end

  it "preserves the receiver-call block route and admits ordinary typed-array body values" do
    control = <<-CRYSTAL
      class Probe
        def value(values : Array)
          values.consume do
            1
          end
        end
      end
      CRYSTAL
    _revision, control_result = empty_typed_array_parse(control, "receiver-call-block-control")
    control_result.status.should eq(AdamasV2::ParseStatus::Complete)
    control_result.tree.not_nil!.nodes.any?(&.kind.call_with_block?).should be_true

    ["[] of Int32", "([] of Int32)"].each_with_index do |body_expression, index|
      source = <<-CRYSTAL
        class Probe
          def value(values : Array)
            values.consume do
              #{body_expression}
            end
          end
        end
        CRYSTAL
      revision, result = empty_typed_array_parse(source, "receiver-call-block-body-#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      arrays = empty_typed_array_nodes(tree)
      arrays.size.should eq(1)
      empty_typed_array_text(revision, arrays.first.span).should eq("[] of Int32")
    end
  end

  it "admits a typed array in a nominal constant initializer" do
    source = "module Probe\n  VALUE = [] of Int32\nend\n"
    revision, result = empty_typed_array_parse(source, "constant-rhs")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    assignment = tree.nodes.find do |node|
      node.kind.assign? && tree.resolve(node.children.first).kind.path?
    end.not_nil!
    assignment.children.size.should eq(2)
    empty_typed_array_text(revision, assignment.span).should eq("VALUE = [] of Int32")
    empty_typed_array_text(revision, tree.resolve(assignment.children.first).span).should eq("VALUE")

    array = tree.resolve(assignment.children.last)
    array.kind.to_s.should eq("ArrayLiteral")
    array.children.size.should eq(1)
    empty_typed_array_text(revision, array.span).should eq("[] of Int32")
    type_path = tree.resolve(array.children.first)
    type_path.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    type_path.children.size.should eq(1)
    empty_typed_array_text(revision, type_path.span).should eq("Int32")
    tree.resolve(type_path.children.first).name.should eq("Int32")
  end

  it "admits a direct method-body ClassVariable assignment with a typed array" do
    source = "class Probe\n  def value\n    @@values = [] of Int32\n  end\nend\n"
    revision, result = empty_typed_array_parse(source, "method-class-variable-assign-rhs")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    assignment = tree.nodes.find do |node|
      node.kind.assign? && node.children.size == 2 && tree.resolve(node.children.first).kind == AdamasV2::SyntaxNodeKind::ClassVariable
    end.not_nil!
    assignment.children.size.should eq(2)
    empty_typed_array_text(revision, assignment.span).should eq("@@values = [] of Int32")
    target = tree.resolve(assignment.children.first)
    target.name.should eq("@@values")
    empty_typed_array_text(revision, target.span).should eq("@@values")
    array = tree.resolve(assignment.children.last)
    array.kind.to_s.should eq("ArrayLiteral")
    array.children.size.should eq(1)
    empty_typed_array_text(revision, array.span).should eq("[] of Int32")
    type_path = tree.resolve(array.children.first)
    type_path.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    empty_typed_array_text(revision, type_path.span).should eq("Int32")
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "value" }.not_nil!
    body = tree.resolve(method.children.last)
    (body.span.start_byte <= assignment.span.start_byte).should be_true
    (assignment.span.end_byte <= body.span.end_byte).should be_true
  end

  it "admits a grouped typed array in a direct method-body ClassVariable assignment" do
    source = "class Probe\n  def value\n    @@values = ([] of Int32)\n  end\nend\n"
    revision, result = empty_typed_array_parse(source, "grouped-method-class-variable-assign-rhs")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    assignment = tree.nodes.find do |node|
      node.kind.assign? && node.children.size == 2 && tree.resolve(node.children.first).kind == AdamasV2::SyntaxNodeKind::ClassVariable
    end.not_nil!
    empty_typed_array_text(revision, assignment.span).should eq("@@values = ([] of Int32)")

    target = tree.resolve(assignment.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
    empty_typed_array_text(revision, target.span).should eq("@@values")
    grouped = tree.resolve(assignment.children.last)
    grouped.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    empty_typed_array_text(revision, grouped.span).should eq("([] of Int32)")
    grouped.children.size.should eq(1)
    array = tree.resolve(grouped.children.first)
    array.kind.to_s.should eq("ArrayLiteral")
    array.children.size.should eq(1)
    empty_typed_array_text(revision, array.span).should eq("[] of Int32")
    type_path = tree.resolve(array.children.first)
    type_path.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    empty_typed_array_text(revision, type_path.span).should eq("Int32")
  end

  it "keeps simple nominal ClassVariable and untyped Property slots outside the slice" do
    sources = {
      {"class Probe\n  @@values = [] of Int32\nend\n", "class-variable-rhs"},
      {"class Probe\n  @@values = ([] of Int32)\nend\n", "grouped-class-variable-rhs"},
      {"class Probe\n  property values = [] of Int32\nend\n", "untyped-property-rhs"},
    }
    sources.each do |source, label|
      empty_typed_array_expect_unsupported(source, label)
    end
  end

  it "admits typed arrays as nominal and method ClassVariable OpAssign values" do
    sources = {
      {"class Probe\n  @@values += [] of Int32\nend\n", "class-variable-op-assign-rhs", "[] of Int32", false},
      {"class Probe\n  @@values += ([] of Int32)\nend\n", "grouped-class-variable-op-assign-rhs", "[] of Int32", true},
      {"class Probe\n  def value\n    @@values += [] of Int32\n  end\nend\n", "method-class-variable-op-assign-rhs", "[] of Int32", false},
      {"class Probe\n  def value\n    @@values += ([] of Int32)\n  end\nend\n", "grouped-method-class-variable-op-assign-rhs", "[] of Int32", true},
    }
    sources.each do |source, label, expected_array, grouped|
      revision, result = empty_typed_array_parse(source, label)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      result.issue.should be_nil
      tree = result.tree.not_nil!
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
      empty_typed_array_text(revision, value.span).should eq(expected_array)
      operator_span = assignment.name_span.not_nil!
      operator_start = source.index("+=").not_nil!.to_i64
      operator_span.start_byte.should eq(operator_start)
      operator_span.end_byte.should eq(operator_start + 2)
      expected_value = grouped ? "(#{expected_array})" : expected_array
      empty_typed_array_text(revision, assignment.span).should eq("@@values += #{expected_value}")
    end
  end

  it "returns a tree-free outcome for malformed typed-array layouts" do
    sources = {
      {"[] of", "missing-type"},
      {"[]\nof Item", "newline-before-marker"},
      {"[] of\nItem", "newline-after-marker"},
      {"[] # gap\nof Item", "comment-gap"},
      {"[ ] of Item", "spaced-brackets"},
    }
    sources.each do |expression, label|
      source = "class Probe\n  def value\n    #{expression}\n  end\nend\n"
      empty_typed_array_expect_not_complete(source, label)
    end
  end
end
