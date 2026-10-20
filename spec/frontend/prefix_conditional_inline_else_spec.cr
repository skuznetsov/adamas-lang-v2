require "../spec_helper"

private def prefix_conditional_inline_else_parse_v2(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("prefix-conditional-inline-else-v2", "mem://prefix-conditional-inline-else-v2", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def prefix_conditional_inline_else_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

describe AdamasV2::Parser do
  it "parses a parenthesized expression immediately after an explicit If else" do
    source = "class Probe\n  def run : Int32\n    if true\n      1\n    else(2)\n    end\n  end\nend\n"
    result = prefix_conditional_inline_else_parse_v2(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    control = tree.nodes.find(&.kind.if?).not_nil!
    grouped = tree.resolve(control.children[2])
    grouped.kind.expressions_paren?.should be_true
    grouped.children.size.should eq(1)
    value = tree.resolve(grouped.children.first)
    value.integer_literal.not_nil!.value.should eq(2_i64)
    prefix_conditional_inline_else_text(result, grouped.span).should eq("(2)")
    prefix_conditional_inline_else_text(result, control.end_span.not_nil!).should eq("end")
  end

  it "parses a unary expression immediately after an explicit Unless else" do
    source = "class Probe\n  def run : Int32\n    unless false\n      1\n    else-2\n    end\n  end\nend\n"
    result = prefix_conditional_inline_else_parse_v2(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    control = tree.nodes.find(&.kind.unless?).not_nil!
    body = tree.resolve(control.children[2])
    body.kind.number_literal?.should be_true
    body.value.should eq("-2")
    payload = body.integer_literal.not_nil!
    payload.raw_spelling.should eq("-2")
    payload.value.should eq(-2_i64)
    payload.kind.should eq(AdamasV2::IntegerLiteralKind::Decimal)
    prefix_conditional_inline_else_text(result, body.span).should eq("-2")
    prefix_conditional_inline_else_text(result, control.end_span.not_nil!).should eq("end")
  end

  it "parses a signed literal immediately after an explicit If else" do
    source = "class Probe\n  def run : Int32\n    if false\n      1\n    else-2\n    end\n  end\nend\n"
    result = prefix_conditional_inline_else_parse_v2(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    control = tree.nodes.find(&.kind.if?).not_nil!
    body = tree.resolve(control.children[2])
    body.kind.number_literal?.should be_true
    body.value.should eq("-2")
    payload = body.integer_literal.not_nil!
    payload.raw_spelling.should eq("-2")
    payload.value.should eq(-2_i64)
    payload.kind.should eq(AdamasV2::IntegerLiteralKind::Decimal)
    prefix_conditional_inline_else_text(result, body.span).should eq("-2")
    prefix_conditional_inline_else_text(result, control.end_span.not_nil!).should eq("end")
  end

  it "keeps the ordinary spaced explicit else expression" do
    source = "class Probe\n  def run : Int32\n    if true\n      1\n    else 2\n    end\n  end\nend\n"
    result = prefix_conditional_inline_else_parse_v2(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    control = tree.nodes.find(&.kind.if?).not_nil!
    value = tree.resolve(control.children[2])
    value.integer_literal.not_nil!.value.should eq(2_i64)
    prefix_conditional_inline_else_text(result, value.span).should eq("2")
  end

  it "represents an empty explicit else followed directly by end as Nop" do
    source = "class Probe\n  def run : Int32\n    if true\n      1\n    else end\n  end\nend\n"
    result = prefix_conditional_inline_else_parse_v2(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    control = tree.nodes.find(&.kind.if?).not_nil!
    empty = tree.resolve(control.children[2])
    empty.kind.nop?.should be_true
    empty.children.should be_empty
    empty.span.start_byte.should eq(control.end_span.not_nil!.start_byte)
    empty.span.end_byte.should eq(control.end_span.not_nil!.start_byte)
    prefix_conditional_inline_else_text(result, control.end_span.not_nil!).should eq("end")
  end

  it "lets ordinary expression parsing reject a malformed adjacent token after else" do
    source = "class Probe\n  def run : Int32\n    if true\n      1\n    else) 2\n    end\n  end\nend\n"
    result = prefix_conditional_inline_else_parse_v2(source)
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
    result.tree.should be_nil
  end
end
