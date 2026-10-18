require "../spec_helper"

private def decimal_u8_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("decimal-u8-spec-#{label}", "mem://decimal-u8/#{label}", "root"),
    source.to_slice
  )
end

private def decimal_u8_parse(source : String, label : String) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = decimal_u8_revision(source, label)
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def decimal_u8_method_literal(
  spelling : String,
) : {AdamasV2::SourceRevision, AdamasV2::ParseResult, AdamasV2::SyntaxTree, AdamasV2::SyntaxNode}
  source = "class Probe\n  def value\n    #{spelling}\n  end\nend\n"
  revision, parsed = decimal_u8_parse(source, "method")
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  tree = parsed.tree.not_nil!
  matches = tree.nodes.select do |node|
    node.kind.number_literal? && node.integer_literal.try(&.raw_spelling) == spelling
  end
  matches.size.should eq(1)
  {revision, parsed, tree, matches.first}
end

private def decimal_u8_number_tree(
  source : String,
  raw : String,
  normalized : String,
  value : Int64,
  start_byte : Int64 = 0_i64,
  kind : AdamasV2::IntegerLiteralKind = AdamasV2::IntegerLiteralKind::DecimalUInt8,
) : AdamasV2::SyntaxTree
  revision = decimal_u8_revision(source, "forged-tree")
  builder = AdamasV2::SyntaxArenaBuilder.new(revision, AdamasV2::ParseBudget.new)
  span = AdamasV2::SourceSpan.new(revision, start_byte, start_byte + raw.bytesize.to_i64)
  payload = AdamasV2::IntegerLiteralPayload.new(raw, value, kind)
  root = builder.append(AdamasV2::SyntaxNodeKind::NumberLiteral, span, value: normalized, integer_literal: payload)
  builder.finish(root)
end

describe "explicit decimal UInt8 literals" do
  it "keeps raw spelling, normalized value, source span, and UInt8 kind for the range endpoints" do
    {
      {"0_u8", 0_i64, "0"},
      {"255_u8", 255_i64, "255"},
      {"2_5_5_u8", 255_i64, "255"},
    }.each do |spelling, expected, normalized|
      revision, _parsed, _tree, literal = decimal_u8_method_literal(spelling)
      payload = literal.integer_literal.not_nil!
      payload.kind.to_s.should eq("DecimalUInt8")
      payload.raw_spelling.should eq(spelling)
      payload.value.should be_a(Int64)
      payload.value.as(Int64).should eq(expected)
      literal.value.should eq(normalized)
      raw_range = AdamasV2::RawByteRange.new(revision, literal.span.start_byte, literal.span.end_byte)
      raw_range.raw_bytes(revision).should eq(spelling.to_slice)
    end
  end

  it "rejects leading zeroes, malformed separators, overflow, and suffix continuations" do
    {
      "01_u8",
      "0_1_u8",
      "1__2_u8",
      "256_u8",
      "1_u8x",
    }.each_with_index do |spelling, index|
      _revision, parsed = decimal_u8_parse(spelling, "invalid-#{index}")
      parsed.status.should_not eq(AdamasV2::ParseStatus::Complete), spelling
      parsed.tree.should be_nil
    end
  end

  it "keeps explicit DecimalUInt8 values outside Int32 scalar lowering" do
    {"0_u8", "255_u8"}.each_with_index do |spelling, index|
      source = "#{spelling}\n"
      revision, parsed = decimal_u8_parse(source, "native-#{index}")
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      tree = parsed.tree.not_nil!
      literal = tree.nodes.find(&.kind.number_literal?).not_nil!
      result = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [literal.ref], literal.span)
      result.tree.should be_nil
      diagnostic = result.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      diagnostic.range.should be_a(AdamasV2::SourceSpan)
      range = diagnostic.range.as(AdamasV2::SourceSpan)
      range.start_byte.should eq(literal.span.start_byte)
      range.end_byte.should eq(literal.span.end_byte)
    end
  end

  it "recognizes the exact decimal UInt8 token in the public lexer" do
    {"0_u8", "255_u8", "2_5_5_u8"}.each do |spelling|
      revision = decimal_u8_revision(spelling, "lexer")
      lexed = AdamasV2::Lexer.new(revision).lex
      lexed.status.should eq(AdamasV2::LexStatus::Complete)
      tokens = lexed.items.select(AdamasV2::LexToken)
      tokens.size.should eq(1)
      token = tokens.first
      token.kind.should eq(AdamasV2::LexTokenKind::IntegerLiteral)
      token.value.should eq(spelling)
      raw_range = AdamasV2::RawByteRange.new(revision, token.span.start_byte, token.span.end_byte)
      raw_range.raw_bytes(revision).should eq(spelling.to_slice)
      lexed.reconstruct(revision).should eq(spelling.to_slice)
    end
  end

  it "authenticates the UInt8 kind, value, and whole numeric token span" do
    decimal_u8_number_tree("0_u8", "0_u8", "0", 0_i64).nodes.first.kind.number_literal?.should be_true
    decimal_u8_number_tree("0_u8.to_s", "0_u8", "0", 0_i64).nodes.first.kind.number_literal?.should be_true

    expect_raises(ArgumentError) do
      decimal_u8_number_tree("0_u8", "0_u8", "1", 1_i64)
    end

    expect_raises(ArgumentError) do
      decimal_u8_number_tree("0_u8", "1_u8", "1", 1_i64)
    end

    expect_raises(ArgumentError) do
      decimal_u8_number_tree("0_u8", "0_u8", "0", 0_i64, kind: AdamasV2::IntegerLiteralKind::Decimal)
    end

    expect_raises(ArgumentError) do
      decimal_u8_number_tree("1.0_u8", "0_u8", "0", 0_i64, 2_i64)
    end

    expect_raises(ArgumentError) do
      decimal_u8_number_tree("0_u8.5", "0_u8", "0", 0_i64)
    end
  end
end
