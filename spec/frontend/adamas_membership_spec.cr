require "../spec_helper"

private def parse_adamas_membership(source : String, profile = AdamasV2::SourceLanguageProfile::ExperimentalAdamas)
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("adamas-membership", "mem://adamas-membership", "root"),
    source.to_slice,
  )
  AdamasV2::Parser.new(revision, language_profile: profile).parse
end

private def adamas_membership_text(source, span)
  source.byte_slice(span.start_byte.to_i32, (span.end_byte - span.start_byte).to_i32)
end

describe "Adamas scalar membership syntax" do
  it "keeps the left call and its parenthesized half-open range source-owned" do
    source = "if f() in (1...10)\n  42\nelse\n  0\nend\n"
    parsed = parse_adamas_membership(source)
    parsed.status.complete?.should be_true, parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    condition = tree.resolve(tree.resolve(tree.root).children.first)
    condition.kind.membership?.should be_true
    adamas_membership_text(source, condition.span).should eq("f() in (1...10)")
    left, rhs = condition.children.map { |ref| tree.resolve(ref) }
    left.kind.call?.should be_true
    adamas_membership_text(source, left.span).should eq("f()")
    rhs.kind.expressions_paren?.should be_true
    range = tree.resolve(rhs.children.first)
    range.kind.range_literal?.should be_true
    range.value.should eq("...")
    expect_raises(ArgumentError, "Membership requires the experimental Adamas source profile") do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, tree.nodes)
    end

    crystal = parse_adamas_membership(source, AdamasV2::SourceLanguageProfile::Crystal)
    crystal.status.complete?.should be_false
    crystal.tree.should be_nil
    adamas_membership_text(source, crystal.issue.not_nil!.range).should eq("in")
  end

  it "binds arithmetic inside membership and membership inside symbolic logic" do
    source = "true || 1 + 2 in [1, 3, 5] && 2 == 2"
    parsed = parse_adamas_membership(source)
    parsed.status.complete?.should be_true, parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    outer = tree.resolve(tree.root)
    outer.kind.or?.should be_true
    conjunction = tree.resolve(outer.children.last)
    conjunction.kind.and?.should be_true
    membership, equality = conjunction.children.map { |ref| tree.resolve(ref) }
    membership.kind.membership?.should be_true
    equality.name.should eq("==")
    sum, list = membership.children.map { |ref| tree.resolve(ref) }
    sum.name.should eq("+")
    list.kind.nonempty_array_literal?.should be_true
    list.children.map { |ref| tree.resolve(ref).integer_literal.not_nil!.value }.should eq([1_i64, 3_i64, 5_i64])
  end

  it "preserves the case keyword boundary in both profiles" do
    [
      "value = 1.as(Int32 | String)\ncase value\nin Int32\n  7\nin String\n  8\nend\n",
      "case 1 in [1]\nwhen true\n  7\nend\n",
      "case x = 1 in [1]\nwhen true\n  7\nend\n",
    ].each do |source|
      crystal = parse_adamas_membership(source, AdamasV2::SourceLanguageProfile::Crystal)
      adamas = parse_adamas_membership(source)
      crystal.status.unsupported?.should be_true, source
      adamas.status.should eq(crystal.status), source
      issue = adamas.issue.not_nil!
      issue.message.should eq(crystal.issue.not_nil!.message), source
      issue.code.should eq(crystal.issue.not_nil!.code), source
      adamas_membership_text(source, issue.range).should eq("in"), source
      adamas.tree.should be_nil
    end

    source = "case 3\nwhen 3 in [1, 3], false\n  7\nend\n"
    parsed = parse_adamas_membership(source)
    parsed.status.complete?.should be_true, parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    arm = tree.resolve(tree.resolve(tree.root).children[1])
    header = tree.resolve(arm.children.first)
    header.children.map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::Membership, AdamasV2::SyntaxNodeKind::BoolLiteral,
    ])
  end

  it "refuses rhs forms outside the constant signed Int32 slice" do
    [
      "1...10", "1", "()", "(1..10)", "(...10)", "(1...)", "(1...2...3)",
      "(x...10)", "(1...2_i64)", "[]", "[ ]", "[1] of Int32", "[1, a]", "[1, true]", "[1.5]",
      "[1_u8]", "[2147483648]", "[1,,3]", "[1, 3", "(1...10", "[1] in [1]", "[1] == true",
    ].each do |rhs|
      source = "1 in #{rhs}"
      parsed = parse_adamas_membership(source)
      parsed.status.complete?.should be_false, source
      parsed.tree.should be_nil
      parsed.issue.should_not be_nil, source
    end
  end

  it "does not treat a newline as part of the operator corridor" do
    ["1\nin [1]", "1 in\n[1]"].each do |source|
      parsed = parse_adamas_membership(source)
      parsed.status.complete?.should be_false, source
      parsed.tree.should be_nil
    end
  end
end
