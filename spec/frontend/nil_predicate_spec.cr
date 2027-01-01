require "../spec_helper"

private def parse_nil_predicate_probe(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("nil-predicate-probe", "mem://nil-predicate/probe", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def nil_predicate_method_source(body : String) : String
  "class PredicateProbe\n  def check(value : Int32)\n    #{body}\n  end\nend\n"
end

private def nil_predicate_span_text(source : String, span : AdamasV2::SourceSpan) : String
  source.byte_slice(span.start_byte.to_i32, (span.end_byte - span.start_byte).to_i32)
end

describe "receiver nil predicate syntax" do
  it "parses an explicit receiver predicate in a nominal method body" do
    source = nil_predicate_method_source("value.nil?")
    result = parse_nil_predicate_probe(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    predicate = tree.nodes.find(&.kind.nil_predicate?).not_nil!
    predicate.children.size.should eq(1)
    predicate.name.should be_nil
    predicate.value.should be_nil
    predicate.name_span.should be_nil
    predicate.call_form.should be_nil
    predicate.end_span.should be_nil
    receiver = tree.resolve(predicate.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    receiver.name.should eq("value")
    source.byte_slice(predicate.span.start_byte.to_i32, (predicate.span.end_byte - predicate.span.start_byte).to_i32).should eq("value.nil?")
  end

  it "preserves an ordinary receiver method call" do
    source = <<-CRYSTAL
      class PredicateProbe
        def check(value : Int32)
          value.to_s
        end
      end
      CRYSTAL

    result = parse_nil_predicate_probe(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    call = tree.nodes.find { |node| node.kind.call? && node.name == "to_s" }.not_nil!
    call.children.size.should eq(1)
  end

  it "keeps the pin-rejected separated empty parentheses tree-free" do
    source = nil_predicate_method_source("value.nil? ()")
    result = parse_nil_predicate_probe(source)
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.tree.should be_nil
  end

  it "keeps pin-valid separate parentheses after a comment outside the slice" do
    source = nil_predicate_method_source("value.nil? # separate parentheses\n()")
    result = parse_nil_predicate_probe(source)
    result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    result.tree.should be_nil
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  end

  it "rejects a forged predicate span clipped before adjacent empty parentheses" do
    source = nil_predicate_method_source("value.nil?()")
    result = parse_nil_predicate_probe(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    predicate = tree.nodes.find(&.kind.nil_predicate?).not_nil!
    predicate.span.end_byte.should eq(predicate.span.start_byte + "value.nil?()".bytesize)

    clipped = AdamasV2::SyntaxNode.new(
      predicate.ref,
      predicate.kind,
      AdamasV2::SourceSpan.new(tree.revision, predicate.span.start_byte, predicate.span.end_byte - 2),
      predicate.name,
      predicate.value,
      predicate.children,
      predicate.call_form,
      predicate.name_span,
      predicate.path_is_absolute,
      predicate.is_struct,
      predicate.is_abstract,
      predicate.visibility,
      predicate.end_span,
      predicate.integer_literal
    )
    forged_nodes = tree.nodes.map { |node| node.ref == predicate.ref ? clipped : node }

    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, forged_nodes)
    end
  end

  it "owns measured newline and complete-comment trivia around the dot" do
    cases = [
      {"value \n . \n nil?", "value \n . \n nil?"},
      {"value # receiver comment\n . # dot comment\n nil?", "value # receiver comment\n . # dot comment\n nil?"},
      {"value.nil?( # fake ) is comment text\r\n )", "value.nil?( # fake ) is comment text\r\n )"},
    ]

    cases.each_with_index do |(body, expected), index|
      source = nil_predicate_method_source(body)
      result = parse_nil_predicate_probe(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "case #{index}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      tree.nodes.count(&.kind.nil_predicate?).should eq(1)
      predicate = tree.nodes.find(&.kind.nil_predicate?).not_nil!
      source.byte_slice(predicate.span.start_byte.to_i32, (predicate.span.end_byte - predicate.span.start_byte).to_i32).should eq(expected)
    end
  end

  it "chains the predicate with existing receiver calls and boolean expressions" do
    source = nil_predicate_method_source("value.nil?.to_s.nil? && false")
    result = parse_nil_predicate_probe(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.count(&.kind.nil_predicate?).should eq(2)
    tree.nodes.count { |node| node.kind.call? && node.name == "to_s" }.should eq(1)
    tree.nodes.any?(&.kind.and?).should be_true
  end

  it "uses adjacent nil? punctuation as a receiver call before the ternary" do
    source = nil_predicate_method_source("value.nil?? true : false")
    result = parse_nil_predicate_probe(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    tree.nodes.count(&.kind.nil_predicate?).should eq(0)
    predicate_calls = tree.nodes.select { |node| node.kind.call? && node.name == "nil?" }
    predicate_calls.size.should eq(1)
    ternaries = tree.nodes.select(&.kind.ternary?)
    ternaries.size.should eq(1)
    ternary = ternaries.first
    ternary.children.size.should eq(3)

    condition = tree.resolve(ternary.children[0])
    condition.ref.should eq(predicate_calls.first.ref)
    condition.children.size.should eq(1)
    condition.call_form.should eq(AdamasV2::CallForm::Receiver)
    condition.value.should be_nil
    condition.name_span.should_not be_nil
    name_span = condition.name_span.not_nil!
    nil_predicate_span_text(source, name_span).should eq("nil?")
    nil_predicate_span_text(source, condition.span).should eq("value.nil?")
    receiver = tree.resolve(condition.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    receiver.name.should eq("value")
    nil_predicate_span_text(source, receiver.span).should eq("value")
    true_arm = tree.resolve(ternary.children[1])
    false_arm = tree.resolve(ternary.children[2])
    true_arm.kind.bool_literal?.should be_true
    true_arm.value.should eq("true")
    false_arm.kind.bool_literal?.should be_true
    false_arm.value.should eq("false")

    nil_predicate_span_text(source, true_arm.span).should eq("true")
    nil_predicate_span_text(source, false_arm.span).should eq("false")
    nil_predicate_span_text(source, ternary.span).should eq("value.nil?? true : false")
  end

  it "keeps separated nil? punctuation as a dedicated predicate before the ternary" do
    source = nil_predicate_method_source("value.nil? ? true : false")
    result = parse_nil_predicate_probe(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    predicates = tree.nodes.select(&.kind.nil_predicate?)
    predicates.size.should eq(1)
    tree.nodes.count { |node| node.kind.call? && node.name == "nil?" }.should eq(0)
    ternaries = tree.nodes.select(&.kind.ternary?)
    ternaries.size.should eq(1)
    ternary = ternaries.first
    ternary.children.size.should eq(3)

    condition = tree.resolve(ternary.children[0])
    condition.ref.should eq(predicates.first.ref)
    condition.children.size.should eq(1)
    condition.name.should be_nil
    condition.value.should be_nil
    condition.name_span.should be_nil
    condition.call_form.should be_nil
    condition.end_span.should be_nil
    receiver = tree.resolve(condition.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    receiver.name.should eq("value")
    nil_predicate_span_text(source, receiver.span).should eq("value")
    true_arm = tree.resolve(ternary.children[1])
    false_arm = tree.resolve(ternary.children[2])
    true_arm.kind.bool_literal?.should be_true
    true_arm.value.should eq("true")
    false_arm.kind.bool_literal?.should be_true
    false_arm.value.should eq("false")

    nil_predicate_span_text(source, condition.span).should eq("value.nil?")
    nil_predicate_span_text(source, true_arm.span).should eq("true")
    nil_predicate_span_text(source, false_arm.span).should eq("false")
    nil_predicate_span_text(source, ternary.span).should eq("value.nil? ? true : false")
  end

  it "keeps malformed and unsupported suffix boundaries tree-free" do
    {
      {"value.nil?x", AdamasV2::ParseStatus::Rejected},
      {"value.nil?(1)", AdamasV2::ParseStatus::Rejected},
      {"value.nil?(", AdamasV2::ParseStatus::Rejected},
      {"value.nil??", AdamasV2::ParseStatus::Unsupported},
      {"if value; value.nil?end", AdamasV2::ParseStatus::Unsupported},
      {"1.nil?", AdamasV2::ParseStatus::Unsupported},
    }.each_with_index do |(body, status), index|
      result = parse_nil_predicate_probe(nil_predicate_method_source(body))
      result.status.should eq(status), "case #{index}: #{result.issue.try(&.message)}"
      result.tree.should be_nil
      result.issue.should_not be_nil
    end
  end

  it "does not publish a partial predicate across a statement semicolon" do
    result = parse_nil_predicate_probe(nil_predicate_method_source("value; .nil?"))
    result.status.should_not eq(AdamasV2::ParseStatus::Complete)
    result.tree.should be_nil
    result.issue.should_not be_nil
  end

  it "charges the predicate node to the existing node budget without exposing a partial tree" do
    source = nil_predicate_method_source("value.nil?")
    complete = parse_nil_predicate_probe(source)
    complete.status.should eq(AdamasV2::ParseStatus::Complete), complete.issue.try(&.message)
    node_limit = complete.tree.not_nil!.nodes.size - 1
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("nil-predicate-probe", "mem://nil-predicate/budget", "root"),
      source.to_slice
    )
    limited = AdamasV2::Parser.new(revision, AdamasV2::ParseBudget.new(max_nodes: node_limit)).parse
    limited.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    limited.tree.should be_nil
  end
end
