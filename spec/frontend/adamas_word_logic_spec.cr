require "../spec_helper"

private def parse_adamas_word_logic(source : String, profile = AdamasV2::SourceLanguageProfile::ExperimentalAdamas)
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("word-logic", "mem://word-logic", "root"),
    source.to_slice,
  )
  AdamasV2::Parser.new(revision, language_profile: profile).parse
end

private def word_logic_tree(source : String, profile = AdamasV2::SourceLanguageProfile::ExperimentalAdamas)
  result = parse_adamas_word_logic(source, profile)
  result.status.complete?.should be_true, result.issue.try(&.message)
  result.tree.not_nil!
end

private def word_logic_text(source : String, node : AdamasV2::SyntaxNode) : String
  source.byte_slice(node.span.start_byte.to_i32, (node.span.end_byte - node.span.start_byte).to_i32)
end

describe "Experimental Adamas word logic" do
  it "mixes spellings with two left-associative tiers and keeps the exact operand extents" do
    source = "true or true and false && true || false"
    tree = word_logic_tree(source)
    root = tree.resolve(tree.root)
    root.kind.or?.should be_true
    word_or = tree.resolve(root.children.first)
    word_or.kind.or?.should be_true
    stronger = tree.resolve(word_or.children.last)
    stronger.kind.and?.should be_true
    word_and = tree.resolve(stronger.children.first)
    word_and.kind.and?.should be_true
    word_logic_text(source, root).should eq(source)
    word_logic_text(source, word_or).should eq("true or true and false && true")
    word_logic_text(source, word_and).should eq("true and false")
    word_logic_text(source, tree.resolve(word_and.children.last)).should eq("false")
  end

  it "binds membership and selector lists before conjunction in an if condition" do
    source = "value = 1\nif value in [1, 3] and value.responds_to? [:fly, :land] or false\n  true\nend"
    tree = word_logic_tree(source)
    conditional = tree.nodes.find(&.kind.if?).not_nil!
    disjunction = tree.resolve(conditional.children.first)
    disjunction.kind.or?.should be_true
    conjunction = tree.resolve(disjunction.children.first)
    conjunction.kind.and?.should be_true
    membership, predicate = conjunction.children.map { |ref| tree.resolve(ref) }
    membership.kind.membership?.should be_true
    word_logic_text(source, membership).should eq("value in [1, 3]")
    predicate.kind.responds_to_predicate?.should be_true
    word_logic_text(source, predicate).should eq("value.responds_to? [:fly, :land]")
  end

  it "continues to the right across LF, CRLF, comments, and horizontal gaps" do
    ["true\tand\tfalse", "true and\n  false", "true and\r\n  false",
     "true and # continue\r\n\r\n  false"].each do |source|
      tree = word_logic_tree(source)
      root = tree.resolve(tree.root)
      root.kind.and?.should be_true, source
      word_logic_text(source, root).should eq(source)
      word_logic_text(source, tree.resolve(root.children.last)).should eq("false")
    end

    source = "true\nand(false)"
    tree = word_logic_tree(source)
    expressions = tree.resolve(tree.root)
    expressions.kind.expressions?.should be_true
    tree.resolve(expressions.children.last).name.should eq("and")
  end

  it "gives infix words priority over implicit and receiver command arguments only in their operator position" do
    source = "ready? and value.available? or done?"
    tree = word_logic_tree(source)
    root = tree.resolve(tree.root)
    root.kind.or?.should be_true
    conjunction = tree.resolve(root.children.first)
    conjunction.kind.and?.should be_true
    ready, available = conjunction.children.map { |ref| tree.resolve(ref) }
    ready.name.should eq("ready?")
    ready.children.should be_empty
    available.name.should eq("available?")
    available.children.size.should eq(1)
    tree.resolve(root.children.last).name.should eq("done?")

    AdamasV2::SourceLanguageProfile.values.each do |profile|
      tree = word_logic_tree("ready and(false)\nready orbit\nvalue.and(true) || value.or(false)", profile)
      command, prefix_control, symbolic = tree.resolve(tree.root).children.map { |ref| tree.resolve(ref) }
      command.name.should eq("ready")
      tree.resolve(command.children.first).name.should eq("and")
      prefix_control.name.should eq("ready")
      tree.resolve(prefix_control.children.first).name.should eq("orbit")
      symbolic.kind.or?.should be_true
      symbolic.children.map { |ref| tree.resolve(ref).name }.should eq(["and", "or"])
    end
  end

  it "keeps local name and definition roles in the experimental profile" do
    source = "def and(enabled : Bool) : Bool\n  enabled\nend\nand = true\nor = false\nand and or"
    tree = word_logic_tree(source)
    tree.nodes.find(&.kind.function_def?).not_nil!.name.should eq("and")
    conjunction = tree.resolve(tree.resolve(tree.root).children.last)
    conjunction.kind.and?.should be_true
    locals = conjunction.children.map { |ref| tree.resolve(ref) }
    locals.map(&.kind.var?).should eq([true, true])
    locals.map(&.name).should eq(["and", "or"])
  end

  it "keeps infix words out of the Crystal profile and refuses a relabeled tree" do
    ["true and false", "false or true"].each do |source|
      result = parse_adamas_word_logic(source, AdamasV2::SourceLanguageProfile::Crystal)
      result.status.complete?.should be_false
      result.tree.should be_nil
      tree = word_logic_tree(source)
      expect_raises(ArgumentError) do
        AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, tree.nodes)
      end
    end

    crystal = word_logic_tree("ready and available", AdamasV2::SourceLanguageProfile::Crystal)
    tree_root = crystal.resolve(crystal.root)
    tree_root.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    tree_root.name.should eq("ready")
    crystal.resolve(tree_root.children.first).name.should eq("and")
  end

  it "diagnoses a missing right operand after a separated word" do
    ["true and \n", "true or # missing\n; false"].each do |source|
      result = parse_adamas_word_logic(source)
      result.status.rejected?.should be_true, result.issue.try(&.message)
      result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression)
      result.tree.should be_nil
    end
  end

  it "authenticates negation and prefix control after a word operator" do
    {
      {"true and !false", AdamasV2::SyntaxNodeKind::Not},
      {"false or if ready?\n  true\nelse\n  false\nend", AdamasV2::SyntaxNodeKind::If},
      {"false or while ready?\n  false\nend", AdamasV2::SyntaxNodeKind::While},
    }.each do |source, expected|
      tree = word_logic_tree(source)
      root = tree.resolve(tree.root)
      (root.kind.and? || root.kind.or?).should be_true, source
      tree.resolve(root.children.last).kind.should eq(expected), source
    end
  end

  it "refuses forged operators from hidden, adjacent, or mismatched words" do
    [%("true and false"), "# true and false", "true\nand false",
     "true andfalse", "true or false"].each do |source|
      revision = parse_adamas_word_logic(source).revision
      arena = AdamasV2::SyntaxArenaBuilder.new(revision, AdamasV2::ParseBudget.new)
      left_start = source.byte_index("true").not_nil!.to_i64
      right_start = source.byte_index("false").not_nil!.to_i64
      left = arena.append(AdamasV2::SyntaxNodeKind::BoolLiteral,
        AdamasV2::SourceSpan.new(revision, left_start, left_start + 4), value: "true")
      right = arena.append(AdamasV2::SyntaxNodeKind::BoolLiteral,
        AdamasV2::SourceSpan.new(revision, right_start, right_start + 5), value: "false")
      root = arena.append(AdamasV2::SyntaxNodeKind::And,
        AdamasV2::SourceSpan.new(revision, left_start, right_start + 5), children: [left, right])

      expect_raises(ArgumentError, /And requires/) do
        arena.finish(root, language_profile: AdamasV2::SourceLanguageProfile::ExperimentalAdamas)
      end
    end
  end
end
