require "../spec_helper"

private def parse_case_pattern_discard(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("case-pattern-discard", "mem://case-pattern/discard", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def case_pattern_source_text(source : String, node : AdamasV2::SyntaxNode) : String
  start_byte = node.span.start_byte.to_i32
  end_byte = node.span.end_byte.to_i32
  String.new(source.to_slice[start_byte...end_byte])
end

private def expect_flat_tuple_pattern(source : String, condition : String, slots : Array(String)) : Nil
  result = parse_case_pattern_discard(source)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  result.issue.should be_nil

  tree = result.tree.not_nil!
  patterns = tree.nodes.select { |node| node.kind.to_s == "TuplePattern" }
  patterns.size.should eq(1)
  pattern = patterns.first
  pattern.name.should be_nil
  pattern.value.should be_nil
  pattern.children.size.should eq(slots.size)

  condition_start = source.byte_index(condition).not_nil!.to_i64
  pattern.span.start_byte.should eq(condition_start)
  pattern.span.end_byte.should eq(condition_start + condition.bytesize)
  case_pattern_source_text(source, pattern).should eq(condition)

  pattern.children.each_with_index do |child_ref, index|
    child = tree.resolve(child_ref)
    case_pattern_source_text(source, child).should eq(slots[index])
    if slots[index] == "_"
      child.kind.to_s.should eq("WildcardPattern")
      (child.span.end_byte - child.span.start_byte).should eq(1)
    else
      child.kind.to_s.should_not eq("WildcardPattern")
    end
  end
end

describe "ordinary Case tuple discard patterns" do
  it "preserves direct flat wildcard slots and their source order" do
    expect_flat_tuple_pattern(
      "case {left, right}\nwhen {_, Entry::B}\n  1\nend\n",
      "{_, Entry::B}",
      ["_", "Entry::B"]
    )
    expect_flat_tuple_pattern(
      "case {left, right}\nwhen {Entry::A, _}\n  1\nend\n",
      "{Entry::A, _}",
      ["Entry::A", "_"]
    )
    expect_flat_tuple_pattern(
      "case {left, right}\nwhen {_, _}\n  1\nend\n",
      "{_, _}",
      ["_", "_"]
    )
    expect_flat_tuple_pattern(
      "case {left, right}\nwhen {\n  Entry::A,\n  _}\n  1\nend\n",
      "{\n  Entry::A,\n  _}",
      ["Entry::A", "_"]
    )
    expect_flat_tuple_pattern(
      "case {left, right}\nwhen { #a\n  Entry::A, #b\n  _}\n  1\nend\n",
      "{ #a\n  Entry::A, #b\n  _}",
      ["Entry::A", "_"]
    )
  end

  it "parses a one-element tuple subject with a one-slot wildcard pattern" do
    source = "case {1}\nwhen {_}\n  1\nend\n"

    expect_flat_tuple_pattern(source, "{_}", ["_"])
  end

  it "keeps an interpolated string expression as an ordinary pattern slot" do
    source = "case {label, path}\nwhen {\"\#{label}\", _}\n  1\nend\n"

    expect_flat_tuple_pattern(source, "{\"\#{label}\", _}", ["\"\#{label}\"", "_"])
  end

  it "accepts the resolver-shaped tuple subject and pattern" do
    source = "case {entry.kind, state.as(PinnedLivePathState)}\nwhen {PinnedCrystalProfile::EntryKind::Symlink, _}\n  1\nend\n"

    expect_flat_tuple_pattern(
      source,
      "{PinnedCrystalProfile::EntryKind::Symlink, _}",
      ["PinnedCrystalProfile::EntryKind::Symlink", "_"]
    )
  end

  it "keeps flat tuple alternatives ordered in a method body" do
    source = "def resolve(entry, state)\n  case {entry.kind, state.as(PinnedLivePathState)}\n  when {PinnedCrystalProfile::EntryKind::Symlink, _}, {PinnedCrystalProfile::EntryKind::Regular, _}\n    1\n  end\nend\n"
    result = parse_case_pattern_discard(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    patterns = tree.nodes.select { |node| node.kind.to_s == "TuplePattern" }.sort_by(&.span.start_byte)
    patterns.size.should eq(2)

    [
      "{PinnedCrystalProfile::EntryKind::Symlink, _}",
      "{PinnedCrystalProfile::EntryKind::Regular, _}",
    ].each_with_index do |expected, index|
      pattern = patterns[index]
      case_pattern_source_text(source, pattern).should eq(expected)
      pattern.children.size.should eq(2)
      wildcard = tree.resolve(pattern.children.last)
      wildcard.kind.to_s.should eq("WildcardPattern")
      case_pattern_source_text(source, wildcard).should eq("_")
    end
  end

  it "keeps an ordinary tuple-valued when condition as a tuple literal" do
    source = "case {left, right}\nwhen {Entry::A, Entry::B}\n  1\nend\n"
    result = parse_case_pattern_discard(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.count { |node| node.kind.tuple_literal? }.should eq(2)
    tree.nodes.none? { |node| node.kind.to_s == "TuplePattern" }.should be_true
  end

  it "does not admit wildcard values or tuple forms outside the direct case pattern" do
    unsupported = [
      "case pair\nwhen {Entry::A, _}\n  1\nend\n",
      "case ({left, right})\nwhen {Entry::A, _}\n  1\nend\n",
      "case {left, right}\nwhen ({Entry::A, _})\n  1\nend\n",
      "case { {left, inner}, {right, tail} }\nwhen { {Entry::A, _}, {Entry::B, _} }\n  1\nend\n",
      "case {left, right}\nwhen {Entry::A, _\n}\n  1\nend\n",
      "case {left, right}\nwhen {Entry::A, _,}\n  1\nend\n",
      "case value\nwhen _\n  1\nend\n",
      "value = {Entry::A, _}\n",
      "value = _\n",
      "case {left, right}\nin {Entry::A, _}\n  1\nend\n",
    ]

    unsupported.each do |source|
      result = parse_case_pattern_discard(source)
      result.status.complete?.should be_false, source
      result.tree.should be_nil
    end
  end

  it "rejects tuple patterns with the wrong subject arity" do
    sources = [
      "case {left, right}\nwhen {Entry::A, _, _}\n  1\nend\n",
      "case {left, right}\nwhen {Entry::A, Entry::B, Entry::C}\n  1\nend\n",
    ]

    sources.each do |source|
      result = parse_case_pattern_discard(source)

      result.status.should eq(AdamasV2::ParseStatus::Rejected), source
      result.tree.should be_nil, source
      result.issue.should_not be_nil, source
    end
  end

  it "fails closed on a hash-shaped condition under a tuple subject" do
    source = "case {1, 2}\nwhen {1 => 2}\n  1\nend\n"
    result = parse_case_pattern_discard(source)
    refused = result.status == AdamasV2::ParseStatus::Unsupported ||
              result.status == AdamasV2::ParseStatus::Rejected

    refused.should be_true, "#{result.status}: #{result.issue.try(&.message)}"
    result.tree.should be_nil
    result.issue.should_not be_nil
  end
end
