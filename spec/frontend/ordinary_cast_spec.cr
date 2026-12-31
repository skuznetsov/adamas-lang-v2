require "../spec_helper"

private def ordinary_cast_probe(
  source : String,
  label : String,
  budget : AdamasV2::ParseBudget = AdamasV2::ParseBudget.new,
) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("ordinary-cast-probe", "mem://ordinary-cast/#{label}", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision, budget).parse}
end

private def ordinary_cast_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def ordinary_cast_descends_from?(
  tree : AdamasV2::SyntaxTree,
  root : AdamasV2::NodeRef,
  target : AdamasV2::NodeRef,
) : Bool
  return true if root == target

  tree.resolve(root).children.any? do |child|
    ordinary_cast_descends_from?(tree, child, target)
  end
end

private def ordinary_cast_complete(
  source : String,
  label : String,
) : {AdamasV2::SourceRevision, AdamasV2::SyntaxTree}
  revision, result = ordinary_cast_probe(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  result.issue.should be_nil
  tree = result.tree.not_nil!
  tree.nodes.each { |node| node.span.validate_for!(revision) }
  {revision, tree}
end

private def ordinary_cast_method_source(body : String) : String
  "class CastProbe\n  def value(value : Int32)\n    #{body}\n  end\nend\n"
end

describe "ordinary postfix Cast syntax" do
  it "publishes the receiver and recursive type target as ordered Cast children" do
    source = "42.as(Int32)\n"
    revision, tree = ordinary_cast_complete(source, "root-scalar")
    cast = tree.nodes.find { |node| node.kind.to_s == "Cast" }.not_nil!

    cast.children.size.should eq(2)
    cast.name.should be_nil
    cast.value.should be_nil
    cast.name_span.should be_nil
    cast.call_form.should be_nil
    cast.end_span.should be_nil
    ordinary_cast_text(revision, cast.span).should eq("42.as(Int32)")

    receiver = tree.resolve(cast.children.first)
    receiver.kind.to_s.should eq("NumberLiteral")
    ordinary_cast_text(revision, receiver.span).should eq("42")
    target = tree.resolve(cast.children.last)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    ordinary_cast_text(revision, target.span).should eq("Int32")
    tree.nodes.none? { |node| node.kind.to_s == "NilableCast" }.should be_true
  end

  it "reuses recursive Generic, Union, Grouped, and Nilable target types" do
    cases = [
      {"value.as(Int32 | String)", "UnionType", "Int32 | String"},
      {"value.as((Int32 | String))", "GroupedType", "(Int32 | String)"},
      {"value.as(Array(Int32))", "GenericType", "Array(Int32)"},
      {"value.as(Int32?)", "NilableType", "Int32?"},
    ]

    cases.each_with_index do |(body, target_kind, target_text), index|
      source = ordinary_cast_method_source(body)
      revision, tree = ordinary_cast_complete(source, "target-#{index}")
      cast = tree.nodes.find { |node| node.kind.to_s == "Cast" }.not_nil!
      target = tree.resolve(cast.children.last)
      target.kind.to_s.should eq(target_kind), "case #{index}"
      ordinary_cast_text(revision, target.span).should eq(target_text), "case #{index}"
    end

    source = ordinary_cast_method_source("value.as(Array((Int32 | String))?)")
    revision, tree = ordinary_cast_complete(source, "nested-target")
    cast = tree.nodes.find { |node| node.kind.to_s == "Cast" }.not_nil!
    nullable = tree.resolve(cast.children.last)
    nullable.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    ordinary_cast_text(revision, nullable.span).should eq("Array((Int32 | String))?")
    array = tree.resolve(nullable.children.first)
    array.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    grouped = tree.resolve(array.children.last)
    grouped.kind.to_s.should eq("GroupedType")
    union = tree.resolve(grouped.children.first)
    union.kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
    union.children.map { |ref| ordinary_cast_text(revision, tree.resolve(ref).span) }
      .should eq(["Int32", "String"])
  end

  it "publishes casts in existing receiver-free, receiver, self, and visibility methods" do
    cases = [
      {
        "free-function",
        "def cast_value(value : Int32) : Int32\n  value.as(Int32)\nend\n",
      },
      {
        "receiver-method-generic-target",
        "class CastInstanceOwner\n  def cast_value(value : Array(Int32)) : Array(Int32)\n    value.as(Array(Int32))\n  end\nend\n",
      },
      {
        "self-method-generic-signature",
        "class CastSelfOwner\n  def self.cast_value(value : Array(Int32)) : Array(Int32)\n    value.as(Array(Int32))\n  end\nend\n",
      },
      {
        "private-method",
        "class CastVisibilityOwner\n  private def cast_value(value : Int32) : Int32\n    value.as(Array(Int32))\n  end\nend\n",
      },
    ]

    cases.each do |label, source|
      _, tree = ordinary_cast_complete(source, label)
      tree.nodes.count { |node| node.kind.to_s == "Cast" }.should eq(1), label
    end

    source = "class CastVisibilityOwner\n  private def cast_value(value : Int32) : Int32\n    value.as(Int32)\n  end\nend\n"
    _, tree = ordinary_cast_complete(source, "private-wrapper")
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "cast_value" }.not_nil!
    method.visibility.should be_nil
    wrapper = tree.nodes.find do |node|
      node.kind.visibility_modifier? && node.children == [method.ref]
    end.not_nil!
    wrapper.visibility.to_s.downcase.should eq("private")
    tree.resolve(wrapper.children.first).ref.should eq(method.ref)
  end

  it "composes with the admitted IsA receiver shape" do
    is_a_source = "class KeywordMemberReceiverProbe\n  def self.special_is_a_question(receiver : KeywordMemberReceiverProbe) : Bool\n    receiver.is_a?(Int32).as(Bool)\n  end\nend\n"
    is_a_revision, is_a_tree = ordinary_cast_complete(is_a_source, "cast-over-is-a")
    is_a_cast = is_a_tree.nodes.find { |node| node.kind.to_s == "Cast" }.not_nil!
    is_a_cast.children.size.should eq(2)
    predicate = is_a_tree.resolve(is_a_cast.children.first)
    predicate.kind.is_a_predicate?.should be_true
    ordinary_cast_text(is_a_revision, predicate.span).should eq("receiver.is_a?(Int32)")
    ordinary_cast_text(is_a_revision, is_a_tree.resolve(is_a_cast.children.last).span).should eq("Bool")
    is_a_tree.nodes.any? { |node| node.kind.call? && node.name == "as" }.should be_false
  end

  it "composes with the GenericApplication receiver shape" do
    application_source = "class CastGenericApplicationOwner\n  def cast_value : Array(Int32)\n    Array(Int32).new.as(Array(Int32))\n  end\nend\n"
    application_revision, application_tree = ordinary_cast_complete(application_source, "cast-over-generic-application")
    application_cast = application_tree.nodes.find { |node| node.kind.to_s == "Cast" }.not_nil!
    application_receiver = application_tree.resolve(application_cast.children.first)
    application_receiver.kind.call?.should be_true
    application_receiver.name.should eq("new")
    generic_applications = application_tree.nodes.select { |node| node.kind.to_s == "GenericApplication" }
    generic_applications.size.should eq(1)
    application = generic_applications.first
    ordinary_cast_text(application_revision, application.span).should eq("Array(Int32)")
    ordinary_cast_descends_from?(application_tree, application_cast.children.first, application.ref).should be_true
    application_tree.nodes.any? { |node| node.kind.call? && node.name == "as" }.should be_false
  end

  it "publishes casts in existing control, do-block, brace-block, and Proc expression slots" do
    cases = [
      {
        "method-control",
        "class CastControlOwner\n  def choose(flag : Bool, value : Int32) : Int32\n    if flag\n      value.as(Int32)\n    else\n      value.as(Int32)\n    end\n  end\nend\n",
        2,
      },
      {
        "do-callback",
        "class CastCallbackOwner\n  def map_values(items : Array(Int32))\n    items.map do |item|\n      item.as(Int32)\n    end\n  end\nend\n",
        1,
      },
      {
        "brace-callback",
        "class CastBraceCallbackOwner\n  def map_values(items : Array(Int32))\n    items.map { |item| item.as(Int32) }\n  end\nend\n",
        1,
      },
      {
        "proc-literal",
        "class CastProcOwner\n  def make_cast\n    ->(item : Int32) { item.as(Int32) }\n  end\nend\n",
        1,
      },
    ]

    cases.each do |label, source, expected_casts|
      _, tree = ordinary_cast_complete(source, label)
      tree.nodes.count { |node| node.kind.to_s == "Cast" }.should eq(expected_casts), label
    end
  end

  it "preserves postfix chaining and keeps ordinary Cast distinct from NilableCast" do
    source = ordinary_cast_method_source("value.as(Int32).as?(String?).as(Array(Int32))")
    _, tree = ordinary_cast_complete(source, "postfix-chain")
    tree.nodes.count { |node| node.kind.to_s == "Cast" }.should eq(2)
    tree.nodes.count { |node| node.kind.to_s == "NilableCast" }.should eq(1)

    casts = tree.nodes.select { |node| node.kind.to_s == "Cast" }
    outer = casts.find { |node| tree.resolve(node.children.last).kind.to_s == "GenericType" }.not_nil!
    tree.resolve(outer.children.first).kind.to_s.should eq("NilableCast")
    nilable = tree.resolve(outer.children.first)
    tree.resolve(nilable.children.first).kind.to_s.should eq("Cast")
    tree.resolve(outer.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
  end

  it "rejects malformed target delimiters and a line break before the cast parentheses" do
    {
      "value.as()",
      "value.as(Int32",
      "value.as((Int32 | String)",
    }.each_with_index do |body, index|
      result = ordinary_cast_probe(ordinary_cast_method_source(body), "malformed-#{index}").last
      result.status.should eq(AdamasV2::ParseStatus::Rejected), "case #{index}: #{result.issue.try(&.message)}"
      result.tree.should be_nil
      result.issue.should_not be_nil
    end

    newline = ordinary_cast_probe("value.as\n(Int32)\n", "newline-before-cast-paren").last
    newline.status.should eq(AdamasV2::ParseStatus::Rejected), newline.issue.try(&.message)
    newline.tree.should be_nil
    newline.issue.should_not be_nil
  end

  it "charges the appended Cast node to the normal node budget without publishing a partial tree" do
    source = ordinary_cast_method_source("value.as(Int32)")
    revision, complete = ordinary_cast_probe(source, "budget-complete")
    complete.status.should eq(AdamasV2::ParseStatus::Complete), complete.issue.try(&.message)
    budget = AdamasV2::ParseBudget.new(max_nodes: complete.tree.not_nil!.nodes.size - 1)
    limited = AdamasV2::Parser.new(revision, budget).parse
    limited.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    limited.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::NodeLimit)
    limited.tree.should be_nil
  end

  it "accepts every type form as the target" do
    ["B", "::B", "B?", "B | C", "(B | C)", "B(C)", "{B, C}", "B*", "B[4]", "typeof(1)", "self", "Proc(B)"].each do |target|
      ordinary_cast_complete("a.as(#{target})", "target")
      ordinary_cast_complete("a.as(#{target}).b(k: 1)", "target-receiver")
    end
  end
end
