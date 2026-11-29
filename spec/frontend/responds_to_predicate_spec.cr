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

  it "owns the complete all-of list and each symbol in the experimental profile" do
    list_text = "[\r\n  :fly, # flight\r\n  :ready?,\r\n  :fly,\r\n]"
    predicate_text = "value.responds_to?\t#{list_text}"
    source = "value = 1\r\nchecked = true ? #{predicate_text} : false"
    result = parse_responds_to(source, AdamasV2::SourceLanguageProfile::ExperimentalAdamas)
    result.status.complete?.should be_true, result.issue.try(&.message)
    tree = result.tree.not_nil!
    ternary = tree.nodes.find(&.kind.ternary?).not_nil!
    predicate = tree.resolve(ternary.children[1])
    predicate.kind.responds_to_predicate?.should be_true
    receiver, operand = predicate.children.map { |ref| tree.resolve(ref) }
    receiver.kind.var?.should be_true
    operand.kind.nonempty_array_literal?.should be_true
    responds_to_text(source, predicate.span).should eq(predicate_text)
    responds_to_text(source, operand.span).should eq(list_text)
    symbols = operand.children.map { |ref| tree.resolve(ref) }
    symbols.map(&.kind.symbol_literal?).should eq([true, true, true])
    symbols.map(&.value).should eq(["fly", "ready?", "fly"])
    symbols.map { |symbol| responds_to_text(source, symbol.span) }.should eq([":fly", ":ready?", ":fly"])
    tree.resolve(ternary.children[2]).value.should eq("false")

    single = parse_responds_to("value.responds_to? [:fly]", AdamasV2::SourceLanguageProfile::ExperimentalAdamas)
    single.status.complete?.should be_true, single.issue.try(&.message)
    single_tree = single.tree.not_nil!
    single_predicate = single_tree.resolve(single_tree.root)
    single_tree.resolve(single_predicate.children.last).kind.nonempty_array_literal?.should be_true
  end

  it "guards the list profile both in parsing and in the public tree" do
    source = "value.responds_to? [:fly]"
    result = parse_responds_to(source)
    result.status.complete?.should be_false
    result.tree.should be_nil
    tree = parse_responds_to(source, AdamasV2::SourceLanguageProfile::ExperimentalAdamas).tree.not_nil!

    expect_raises(ArgumentError, "responds_to? selector lists require the experimental Adamas source profile") do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, tree.nodes)
    end
  end

  it "refuses empty, computed and malformed lists in the experimental profile" do
    [
      "value.responds_to? []", "value.responds_to? [ # empty\n]",
      "value.responds_to? [:fly, land]", "value.responds_to? [:fly, :+]",
      "value.responds_to? [:fly, :\"land\"]", "value.responds_to? [:fly, :летит]",
      "value.responds_to? [:fly, *methods]", "value.responds_to? [:fly, [:land]]",
      "value.responds_to?([:fly])", "value.responds_to?[:fly]", "value.responds_to?\n[:fly]",
      "value.responds_to? [:fly] of Symbol", "value.responds_to? [:fly, , :land]",
      "value.responds_to? [:fly :land]", "value.responds_to? [:fly",
    ].each do |source|
      result = parse_responds_to(source, AdamasV2::SourceLanguageProfile::ExperimentalAdamas)
      result.status.complete?.should be_false, source
      result.tree.should be_nil, source
      result.issue.should_not be_nil, source
    end
  end

  it "rejects lists with dropped selectors or selectors forged inside comments" do
    {
      {"[:fly, :land]", ["fly"]},
      {"[:fly, # :hidden,\n :land]", ["fly", "hidden", "land"]},
    }.each do |(list, names)|
      source = "value.responds_to? #{list}"
      revision = parse_responds_to(source).revision
      arena = AdamasV2::SyntaxArenaBuilder.new(revision, AdamasV2::ParseBudget.new)
      receiver = arena.append(AdamasV2::SyntaxNodeKind::Var, AdamasV2::SourceSpan.new(revision, 0, 5), name: "value")
      symbols = names.map do |name|
        start = source.byte_index(":#{name}").not_nil!.to_i64
        arena.append(AdamasV2::SyntaxNodeKind::SymbolLiteral,
          AdamasV2::SourceSpan.new(revision, start, start + name.bytesize + 1), value: name)
      end
      finish = source.bytesize.to_i64
      operand = arena.append(AdamasV2::SyntaxNodeKind::NonemptyArrayLiteral,
        AdamasV2::SourceSpan.new(revision, finish - list.bytesize, finish), children: symbols)
      root = arena.append(AdamasV2::SyntaxNodeKind::RespondsToPredicate,
        AdamasV2::SourceSpan.new(revision, 0, finish), children: [receiver, operand])

      expect_raises(ArgumentError, "array elements require source-owned brackets and exact comma/trivia gaps") do
        arena.finish(root, language_profile: AdamasV2::SourceLanguageProfile::ExperimentalAdamas)
      end
    end
  end

  it "refuses unmeasured operands and implicit receivers in both profiles" do
    AdamasV2::SourceLanguageProfile.values.each do |profile|
      [
        "value.responds_to? fly", "value.responds_to?(selector)",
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

    expect_raises(ArgumentError, "RespondsToPredicate requires the authored receiver and selector operand") do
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
