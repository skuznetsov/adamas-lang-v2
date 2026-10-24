require "../spec_helper"

private def common_range_expression_parse(source : String, label : String) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-range-expression", "mem://common-range-expression/#{label}", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def common_range_expression_text(source : String, span : AdamasV2::SourceSpan) : String
  source.byte_slice(span.start_byte.to_i32, (span.end_byte - span.start_byte).to_i32)
end

private def expect_common_range_expression(
  tree : AdamasV2::SyntaxTree,
  source : String,
  range_source : String,
  operator : String,
  left_source : String,
  right_source : String,
) : AdamasV2::SyntaxNode
  range = tree.nodes.find do |node|
    node.kind == AdamasV2::SyntaxNodeKind::RangeLiteral &&
      common_range_expression_text(source, node.span) == range_source
  end
  range.should_not be_nil, range_source
  range = range.not_nil!
  range.value.should eq(operator)
  range.children.size.should eq(2)

  [range.children[0], range.children[1]].zip([left_source, right_source]).each do |ref, expected_source|
    endpoint = tree.resolve(ref)
    if expected_source.empty?
      endpoint.kind.should eq(AdamasV2::SyntaxNodeKind::Nop), range_source
    else
      endpoint.kind.should_not eq(AdamasV2::SyntaxNodeKind::Nop), range_source
      common_range_expression_text(source, endpoint.span).should eq(expected_source), range_source
    end
  end
  range
end

module AdamasV2
  # Test-only access to the parser's keyword/label lookahead. Keep construction
  # inside AdamasV2 because ParseSession and ParseToken are private internals.
  def self.common_range_keyword_colon_follows_for_spec?(source : String, keyword_value : String) : Bool
    revision = SourceRevision.capture(
      SourceUnitKey.new("common-range-keyword-colon", "mem://common-range-keyword-colon", "root"),
      source.to_slice
    )
    session = ParseSession.new(revision, ParseBudget.new)
    while item = session.current_item
      if token = item.as?(ParseToken)
        if token.kind.keyword? && token.value == keyword_value
          return session.keyword_colon_space_follows?(token)
        end
      end
      session.consume_item
    end
    false
  end
end

describe "common range expression grammar" do
  it "keeps operator identity, endpoints, and trivia boundaries source-exact" do
    {
      {"1 .. 2", "1 .. 2", "..", "1", "2"},
      {"1\t...\t2", "1\t...\t2", "...", "1", "2"},
      {"(..2)", "..2", "..", "", "2"},
      {"(1..)", "1..", "..", "1", ""},
    }.each_with_index do |row, index|
      source, range_source, operator, left_source, right_source = row
      _, result = common_range_expression_parse(source, "trivia-#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      expect_common_range_expression(tree, source, range_source, operator, left_source, right_source)
    end
  end

  it "keeps comments, newlines, and semicolons as complete-expression boundaries" do
    {
      {"1 # before operator\n..2", "1", "..2", "..2", "..", "", "2"},
      {"1.. # after operator\n2", "1..", "2", "1..", "..", "1", ""},
      {"1\n..2", "1", "..2", "..2", "..", "", "2"},
      {"1..\n2", "1..", "2", "1..", "..", "1", ""},
      {"1; ..2", "1", "..2", "..2", "..", "", "2"},
      {"1..; 2", "1..", "2", "1..", "..", "1", ""},
      {"1..2; 3", "1..2", "3", "1..2", "..", "1", "2"},
    }.each_with_index do |row, index|
      source, first_source, second_source, range_source, operator, left_source, right_source = row
      _, result = common_range_expression_parse(source, "boundary-#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      root = tree.resolve(tree.root)
      root.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
      root.children.size.should eq(2)
      root.children.map { |ref| common_range_expression_text(source, tree.resolve(ref).span) }
        .should eq([first_source, second_source])
      expect_common_range_expression(tree, source, range_source, operator, left_source, right_source)
    end
  end

  it "rejects unbound dot-digit suffixes while preserving valid decimal coverage limits" do
    {
      {".2", 0_i64},
      {"1....2", 4_i64},
    }.each_with_index do |row, index|
      source, dot_start = row
      _, result = common_range_expression_parse(source, "invalid-dot-suffix-#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
      result.tree.should be_nil
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
      issue.range.start_byte.should eq(dot_start)
    end

    decimal_source = "1.25..2.5"
    _, decimal_result = common_range_expression_parse(decimal_source, "valid-decimal-coverage-gap")
    decimal_result.status.should eq(AdamasV2::ParseStatus::Complete), decimal_result.issue.try(&.message)
    decimal_tree = decimal_result.tree.not_nil!
    decimal_range = expect_common_range_expression(
      decimal_tree, decimal_source, "1.25..2.5", "..", "1.25", "2.5"
    )
    decimal_endpoints = decimal_range.children.map { |ref| decimal_tree.resolve(ref) }
    decimal_endpoints.map { |node| node.float_literal.not_nil!.raw_spelling }
      .should eq(["1.25", "2.5"] of String)
    decimal_endpoints.each do |node|
      node.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      node.integer_literal.should be_nil
      node.float_literal.not_nil!.kind.should eq(AdamasV2::FloatLiteralKind::Float64)
    end
  end

  it "keeps ordered endpoints inside calls, indexes, groups, and hash values" do
    {
      {"consume(..2)", "..2", "..", "", "2"},
      {"consume(1..2, 3)", "1..2", "..", "1", "2"},
      {"items[..2]", "..2", "..", "", "2"},
      {"items[1..]", "1..", "..", "1", ""},
      {"(1..2).member", "1..2", "..", "1", "2"},
      {"{\"key\" => ..2}", "..2", "..", "", "2"},
      {"{\"key\" => 1..}", "1..", "..", "1", ""},
      {"children[1...-1]", "1...-1", "...", "1", "-1"},
    }.each_with_index do |row, index|
      source, range_source, operator, left_source, right_source = row
      _, result = common_range_expression_parse(source, "nested-#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      expect_common_range_expression(tree, source, range_source, operator, left_source, right_source)
    end

    call_source = "consume(1..2, 3)"
    _, call_result = common_range_expression_parse(call_source, "ordered-call-arguments")
    call_tree = call_result.tree.not_nil!
    call = call_tree.nodes.find do |node|
      node.kind.call? && node.name == "consume" && node.call_form == AdamasV2::CallForm::ParenthesizedDirect
    end.not_nil!
    call.children.map { |ref| common_range_expression_text(call_source, call_tree.resolve(ref).span) }
      .should eq(["1..2", "3"])

    index_source = "items[1..3]"
    _, index_result = common_range_expression_parse(index_source, "index-parent")
    index_tree = index_result.tree.not_nil!
    index = index_tree.resolve(index_tree.root)
    index.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    index.call_form.should eq(AdamasV2::CallForm::IndexRead)
    index.children.size.should eq(2)
    index_tree.resolve(index.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::RangeLiteral)

    member_source = "(1..2).member"
    _, member_result = common_range_expression_parse(member_source, "member-parent")
    member_tree = member_result.tree.not_nil!
    member = member_tree.resolve(member_tree.root)
    member.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    member.call_form.should eq(AdamasV2::CallForm::Receiver)
    member.children.size.should eq(1)
    receiver = member_tree.resolve(member.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    member_tree.resolve(receiver.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::RangeLiteral)

    hash_source = "{\"key\" => 1..}"
    _, hash_result = common_range_expression_parse(hash_source, "hash-parent")
    hash_tree = hash_result.tree.not_nil!
    hash_tree.resolve(hash_tree.root).kind.should eq(AdamasV2::SyntaxNodeKind::NonemptyHashLiteral)
    expect_common_range_expression(hash_tree, hash_source, "1..", "..", "1", "")
  end

  it "treats ordinary string text and comments as decoys while parsing interpolation code" do
    marker = "#" + "{"
    source = "\"prefix .. ... " + marker + "1..2" + "}" + " suffix\" # .. ...\n"
    _, result = common_range_expression_parse(source, "string-text-decoys")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.resolve(tree.root).kind.should eq(AdamasV2::SyntaxNodeKind::InterpolatedString)
    tree.nodes.count { |node| node.kind == AdamasV2::SyntaxNodeKind::RangeLiteral }.should eq(1)
    expect_common_range_expression(tree, source, "1..2", "..", "1", "2")

    string = tree.nodes.find(&.kind.interpolated_string?).not_nil!
    pieces = string.children.map { |ref| tree.resolve(ref) }
    pieces.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::StringInterpolationText,
      AdamasV2::SyntaxNodeKind::StringInterpolationExpression,
      AdamasV2::SyntaxNodeKind::StringInterpolationText,
    ])
    pieces[0].value.should eq("prefix .. ... ")
    pieces[2].value.should eq(" suffix")
    pieces[1].children.size.should eq(1)
    tree.resolve(pieces[1].children.first).kind.should eq(AdamasV2::SyntaxNodeKind::RangeLiteral)
  end

  it "stops an endless range at a same-line conditional else arm" do
    source = "if flag\n1.. else\n2\nend\n"
    _, result = common_range_expression_parse(source, "same-line-else-terminator")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.any?(&.kind.if?).should be_true
    expect_common_range_expression(tree, source, "1..", "..", "1", "")
  end

  it "stops a Case range condition at a same-line then arm" do
    when_source = "module CommonRangeWhenProbe\n  def run\n    case mode\n    when 1.. then 2\n    else\n      3\n    end\n  end\nend\n"
    _, when_result = common_range_expression_parse(when_source, "case-range-same-line-then-terminator")
    when_result.status.should eq(AdamasV2::ParseStatus::Complete), when_result.issue.try(&.message)
    expect_common_range_expression(when_result.tree.not_nil!, when_source, "1..", "..", "1", "")
  end

  it "keeps spaced keyword labels out of range terminators and publishes no partial tree" do
    AdamasV2.common_range_keyword_colon_follows_for_spec?("else : value", "else").should be_true
    AdamasV2.common_range_keyword_colon_follows_for_spec?("then\n: value", "then").should be_true
    AdamasV2.common_range_keyword_colon_follows_for_spec?("else:value", "else").should be_false
    AdamasV2.common_range_keyword_colon_follows_for_spec?("else # comment\n: value", "else").should be_false

    source = "module CommonRangeColonLabelProbe\n  def run\n    case mode\n    when true\n      1.. else : 2\n    end\n  end\nend\n"
    _, result = common_range_expression_parse(source, "spaced-else-label-not-terminator")
    result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
    result.tree.should be_nil
    issue = result.issue.not_nil!
    issue.range.start_byte.should eq(source.index("else").not_nil!.to_i64)
  end
end
