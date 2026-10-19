require "../spec_helper"

private def parse_nilable_cast_probe(
  source : String,
  budget : AdamasV2::ParseBudget = AdamasV2::ParseBudget.new,
) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("nilable-cast-probe", "mem://nilable-cast/probe", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision, budget).parse
end

private def nilable_cast_method_source(body : String) : String
  "class CastProbe\n  def value(value : Int32)\n    #{body}\n  end\nend\n"
end

describe "receiver nilable cast syntax" do
  it "parses the pin-valid parenthesized path target as a NilableCast" do
    source = "class CastProbe\n  def value(value : Int32)\n    value.as?(Int32)\n  end\nend\n"
    result = parse_nilable_cast_probe(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.count { |node| node.kind.to_s == "NilableCast" }.should eq(1)
    cast = tree.nodes.find { |node| node.kind.to_s == "NilableCast" }.not_nil!
    cast.children.size.should eq(2)
    cast.name.should be_nil
    cast.value.should be_nil
    cast.name_span.should be_nil
    cast.call_form.should be_nil
    cast.end_span.should be_nil

    receiver = tree.resolve(cast.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    receiver.name.should eq("value")
    target = tree.resolve(cast.children.last)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    source.byte_slice(cast.span.start_byte.to_i32, (cast.span.end_byte - cast.span.start_byte).to_i32).should eq("value.as?(Int32)")
  end

  it "uses the existing Path and NilableType grammar for targets" do
    {
      {"value.as?(Int32?)", AdamasV2::SyntaxNodeKind::NilableType},
      {"value.as?(Foo::Bar)", AdamasV2::SyntaxNodeKind::Path},
      {"value.as?(::Foo::Bar)", AdamasV2::SyntaxNodeKind::Path},
      {"value.as?(Foo??)", AdamasV2::SyntaxNodeKind::NilableType},
    }.each_with_index do |(body, target_kind), index|
      result = parse_nilable_cast_probe(nilable_cast_method_source(body))
      result.status.should eq(AdamasV2::ParseStatus::Complete), "case #{index}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      cast = tree.nodes.find { |node| node.kind.to_s == "NilableCast" }.not_nil!
      tree.resolve(cast.children.last).kind.should eq(target_kind)
    end
  end

  it "accepts the measured trivia around the receiver dot and cast parentheses" do
    bodies = [
      "value .as?(Int32)",
      "value. as?(Int32)",
      "value\n      .as?(Int32)",
      "value.\n      as?(Int32)",
      "value # receiver comment\n      .as?(Int32)",
      "value. # dot comment\n      as?(Int32)",
      "value.as? (Int32)",
      "value.as?( Int32 )",
      "value.as?(\n      Int32\n    )",
      "value.as?(# type comment\n      Int32 # trailing type comment\n    )",
    ]

    bodies.each_with_index do |body, index|
      source = nilable_cast_method_source(body)
      result = parse_nilable_cast_probe(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "case #{index}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      cast = tree.nodes.find { |node| node.kind.to_s == "NilableCast" }.not_nil!
      source.byte_slice(cast.span.start_byte.to_i32, (cast.span.end_byte - cast.span.start_byte).to_i32).should eq(body)
      tree.resolve(cast.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    end
  end

  it "preserves postfix chaining, ordinary calls, and nil predicates" do
    result = parse_nilable_cast_probe(nilable_cast_method_source("value.as?(Int32).to_s.as?(String?).nil?"))
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.count { |node| node.kind.to_s == "NilableCast" }.should eq(2)
    tree.nodes.count { |node| node.kind.call? && node.name == "to_s" }.should eq(1)
    tree.nodes.count(&.kind.nil_predicate?).should eq(1)

    ordinary = parse_nilable_cast_probe(nilable_cast_method_source("value.convert(value)"))
    ordinary.status.should eq(AdamasV2::ParseStatus::Complete), ordinary.issue.try(&.message)
    ordinary.tree.not_nil!.nodes.count { |node| node.kind.call? && node.name == "convert" }.should eq(1)
    ordinary.tree.not_nil!.nodes.count { |node| node.kind.to_s == "NilableCast" }.should eq(0)
  end

  it "keeps malformed forms Rejected and pin-valid unimplemented forms Unsupported" do
    {
      {"value.as?", AdamasV2::ParseStatus::Rejected},
      {"value.as?()", AdamasV2::ParseStatus::Rejected},
      {"value.as?(42)", AdamasV2::ParseStatus::Rejected},
      {"value.as?(Int32", AdamasV2::ParseStatus::Rejected},
      {"value.as?(Int32, String)", AdamasV2::ParseStatus::Rejected},
      {"value.as?\n      (Int32)", AdamasV2::ParseStatus::Rejected},
      {"value.as? # operator comment\n      (Int32)", AdamasV2::ParseStatus::Rejected},
      {"value.as? String", AdamasV2::ParseStatus::Unsupported},
      {"value.as?(Array(Int32))", AdamasV2::ParseStatus::Unsupported},
      {"value.as?((Int32))", AdamasV2::ParseStatus::Unsupported},
    }.each_with_index do |(body, status), index|
      result = parse_nilable_cast_probe(nilable_cast_method_source(body))
      result.status.should eq(status), "case #{index}: #{result.issue.try(&.message)}"
      result.tree.should be_nil
      result.issue.should_not be_nil
    end
  end

  it "keeps ordinary as on the distinct Cast lane" do
    source = nilable_cast_method_source("value.as(Int32)")
    result = parse_nilable_cast_probe(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    ordinary = tree.nodes.find { |node| node.kind.to_s == "Cast" }.not_nil!
    ordinary.children.size.should eq(2)
    tree.resolve(ordinary.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    tree.resolve(ordinary.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    tree.nodes.none? { |node| node.kind.to_s == "NilableCast" }.should be_true
  end

  it "leaves nonmatching method slots and invalid UTF-8 precedence intact" do
    nonmatch = parse_nilable_cast_probe(nilable_cast_method_source("value.as?x"))
    nonmatch.status.should eq(AdamasV2::ParseStatus::Rejected)
    nonmatch.tree.should be_nil
    nonmatch.issue.not_nil!.message.should eq("expected a method name after '.'")

    invalid = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("nilable-cast-invalid-utf8", "mem://nilable-cast/invalid-utf8", "root"),
      Bytes['v'.ord.to_u8, 'a'.ord.to_u8, 'l'.ord.to_u8, 'u'.ord.to_u8, 'e'.ord.to_u8, '.'.ord.to_u8, 'a'.ord.to_u8, 's'.ord.to_u8, '?'.ord.to_u8, '('.ord.to_u8, 0xff_u8]
    )
    invalid_result = AdamasV2::Parser.new(invalid).parse
    invalid_result.status.should eq(AdamasV2::ParseStatus::Rejected)
    invalid_result.tree.should be_nil
    invalid_result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::InvalidEncoding)
  end

  it "charges the published cast node to existing node budgets without publishing partial trees" do
    source = nilable_cast_method_source("value.as?(Int32)")
    complete = parse_nilable_cast_probe(source)
    complete.status.should eq(AdamasV2::ParseStatus::Complete), complete.issue.try(&.message)
    node_limit = complete.tree.not_nil!.nodes.size - 1
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("nilable-cast-probe", "mem://nilable-cast/budget", "root"),
      source.to_slice
    )

    limited = AdamasV2::Parser.new(revision, AdamasV2::ParseBudget.new(max_nodes: node_limit)).parse
    limited.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    limited.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::NodeLimit)
    limited.tree.should be_nil
  end

  it "rejects forged cast spans and target-child kinds" do
    source = nilable_cast_method_source("value.as?(Int32)")
    result = parse_nilable_cast_probe(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    cast = tree.nodes.find { |node| node.kind.to_s == "NilableCast" }.not_nil!

    clipped = AdamasV2::SyntaxNode.new(
      cast.ref, cast.kind,
      AdamasV2::SourceSpan.new(tree.revision, cast.span.start_byte, cast.span.end_byte - 1),
      cast.name, cast.value, cast.children, cast.call_form, cast.name_span,
      cast.path_is_absolute, cast.is_struct, cast.is_abstract, cast.visibility,
      cast.end_span, cast.integer_literal
    )
    clipped_nodes = tree.nodes.map { |node| node.ref == cast.ref ? clipped : node }
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, clipped_nodes)
    end

    wrong_children = [cast.children.first, cast.children.first]
    wrong_kind = AdamasV2::SyntaxNode.new(
      cast.ref, cast.kind, cast.span, cast.name, cast.value, wrong_children,
      cast.call_form, cast.name_span, cast.path_is_absolute, cast.is_struct,
      cast.is_abstract, cast.visibility, cast.end_span, cast.integer_literal
    )
    wrong_kind_nodes = tree.nodes.map { |node| node.ref == cast.ref ? wrong_kind : node }
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, wrong_kind_nodes)
    end
  end
end
