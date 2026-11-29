require "../spec_helper"

private def parse_responds_to(source : String, profile = AdamasV2::SourceLanguageProfile::Crystal)
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("responds-to", "mem://responds-to", "root"),
    source.to_slice,
  )
  AdamasV2::Parser.new(revision, language_profile: profile).parse
end

private def responds_to_text(source : String, span : AdamasV2::SourceSpan) : String
  source.byte_slice(span.start_byte.to_i32, (span.end_byte - span.start_byte).to_i32)
end

describe "Source-owned responds_to? predicate" do
  it "owns the receiver, selector and exact extent in both source profiles" do
    AdamasV2::SourceLanguageProfile.values.each do |profile|
      ["value.responds_to?(:to_s)", "value.responds_to? :to_s"].each do |predicate_text|
        source = "value = 1\n#{predicate_text}"
        result = parse_responds_to(source, profile)
        result.status.complete?.should be_true, result.issue.try(&.message)
        tree = result.tree.not_nil!
        predicate = tree.nodes.find(&.kind.responds_to_predicate?).not_nil!
        receiver, selector = predicate.children.map { |ref| tree.resolve(ref) }

        receiver.kind.var?.should be_true
        selector.kind.symbol_literal?.should be_true
        selector.value.should eq("to_s")
        responds_to_text(source, receiver.span).should eq("value")
        responds_to_text(source, selector.span).should eq(":to_s")
        responds_to_text(source, predicate.span).should eq(predicate_text)
      end
    end
  end

  it "keeps multiline operands and selector suffixes inside the predicate" do
    predicate_text = "value\r\n  .responds_to?( # selector\r\n    :ready?\r\n  )"
    source = "value = 1\r\n#{predicate_text}.nil?"
    result = parse_responds_to(source)
    result.status.complete?.should be_true, result.issue.try(&.message)
    tree = result.tree.not_nil!
    nil_predicate = tree.nodes.find(&.kind.nil_predicate?).not_nil!
    predicate = tree.resolve(nil_predicate.children.first)
    predicate.kind.responds_to_predicate?.should be_true
    responds_to_text(source, predicate.span).should eq(predicate_text)
    tree.resolve(predicate.children.last).value.should eq("ready?")
  end

  it "binds negation and conjunction before disjunction and leaves ternary separators outside the selector" do
    source = "value = 1\nif !value.responds_to?(:fly) && value.responds_to?(:land) || false\n  1\nend\n" +
             "checked = true ? value.responds_to? :fly : false"
    result = parse_responds_to(source)
    result.status.complete?.should be_true, result.issue.try(&.message)
    tree = result.tree.not_nil!
    conditional = tree.nodes.find(&.kind.if?).not_nil!
    disjunction = tree.resolve(conditional.children.first)
    disjunction.kind.or?.should be_true
    conjunction = tree.resolve(disjunction.children.first)
    conjunction.kind.and?.should be_true
    negation, right = conjunction.children.map { |ref| tree.resolve(ref) }
    negation.kind.not?.should be_true
    tree.resolve(negation.children.first).kind.responds_to_predicate?.should be_true
    right.kind.responds_to_predicate?.should be_true
    ternary = tree.nodes.find(&.kind.ternary?).not_nil!
    tree.resolve(ternary.children[1]).kind.responds_to_predicate?.should be_true
    tree.resolve(ternary.children[2]).value.should eq("false")
  end

  it "refuses unmeasured operands and implicit receivers in both profiles" do
    AdamasV2::SourceLanguageProfile.values.each do |profile|
      [
        "value.responds_to? fly", "value.responds_to? [:fly, :land]", "value.responds_to?(selector)",
        "value.responds_to?(:fly, :land)", "value.responds_to?(:fly,)", "value.responds_to? (:fly)",
        "value.responds_to?:fly", "value.responds_to?\n:fly", "value.responds_to?(:+)",
        "value.responds_to?(:\"fly\")", "value.responds_to?(:летит)", "responds_to?(:fly)",
      ].each do |source|
        result = parse_responds_to(source, profile)
        result.status.complete?.should be_false, source
        result.tree.should be_nil, source
        result.issue.should_not be_nil, source
      end
    end
  end

  it "rejects a predicate assembled from matching bytes inside a string" do
    source = %("value.responds_to?(:fly)")
    revision = parse_responds_to(source).revision
    arena = AdamasV2::SyntaxArenaBuilder.new(revision, AdamasV2::ParseBudget.new)
    receiver = arena.append(AdamasV2::SyntaxNodeKind::Var, AdamasV2::SourceSpan.new(revision, 1, 6), name: "value")
    selector_start = source.byte_index(":fly").not_nil!.to_i64
    selector = arena.append(AdamasV2::SyntaxNodeKind::SymbolLiteral,
      AdamasV2::SourceSpan.new(revision, selector_start, selector_start + 4), value: "fly")
    root = arena.append(AdamasV2::SyntaxNodeKind::RespondsToPredicate,
      AdamasV2::SourceSpan.new(revision, 1, source.bytesize.to_i64 - 1), children: [receiver, selector])

    expect_raises(ArgumentError, "RespondsToPredicate requires the authored receiver and single symbol") do
      arena.finish(root)
    end
  end

  it "rejects retagging the predicate as a receiver method call" do
    source = "value.responds_to?(:fly)"
    tree = parse_responds_to(source).tree.not_nil!
    predicate = tree.resolve(tree.root)
    nodes = tree.nodes
    nodes[predicate.ref.index.to_i32] = AdamasV2::SyntaxNode.new(
      predicate.ref, AdamasV2::SyntaxNodeKind::Call, predicate.span,
      name: "responds_to?", value: nil, children: predicate.children, call_form: AdamasV2::CallForm::ReceiverParenthesized,
      name_span: AdamasV2::SourceSpan.new(tree.revision, 6, 18),
    )

    expect_raises(ArgumentError, "responds_to? requires a dedicated predicate node") do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
    end
  end
end
