require "../spec_helper"

module BareDecimalLiteralSpecSupport
  def self.revision(source : String) : AdamasV2::SourceRevision
    AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("spec", "bare-decimal-literal", "spec-root"),
      source.to_slice
    )
  end

  def self.parse(source : String) : AdamasV2::ParseResult
    AdamasV2::Parser.new(revision(source)).parse
  end

  def self.number_nodes(tree : AdamasV2::SyntaxTree) : Array(AdamasV2::SyntaxNode)
    tree.nodes.select(&.kind.number_literal?)
  end

  def self.integer_tokens(source : String) : Array(AdamasV2::LexToken)
    lexed = AdamasV2::Lexer.new(revision(source)).lex
    tokens = [] of AdamasV2::LexToken
    lexed.items.each do |item|
      tokens << item if item.is_a?(AdamasV2::LexToken)
    end
    tokens.select(&.kind.integer_literal?)
  end

  def self.number_tree(
    source : String,
    raw : String,
    normalized : String,
    value : Int64,
    start_byte : Int64 = 0_i64,
  ) : AdamasV2::SyntaxTree
    revision = revision(source)
    builder = AdamasV2::SyntaxArenaBuilder.new(revision, AdamasV2::ParseBudget.new)
    span = AdamasV2::SourceSpan.new(revision, start_byte, start_byte + raw.bytesize.to_i64)
    payload = AdamasV2::IntegerLiteralPayload.new(raw, value, AdamasV2::IntegerLiteralKind::Decimal)
    root = builder.append(AdamasV2::SyntaxNodeKind::NumberLiteral, span, value: normalized, integer_literal: payload)
    builder.finish(root)
  end
end

describe "bare decimal integer literals" do
  it "parses grouped digits and keeps raw spelling, normalized value, payload, and span aligned" do
    source = "20_000"
    result = BareDecimalLiteralSpecSupport.parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    numbers = BareDecimalLiteralSpecSupport.number_nodes(tree)
    numbers.size.should eq(1)

    node = numbers.first
    payload = node.integer_literal.not_nil!
    node.value.should eq("20000")
    node.span.start_byte.should eq(0_i64)
    node.span.end_byte.should eq(source.bytesize.to_i64)
    payload.raw_spelling.should eq(source)
    payload.value.should eq(20_000_i64)
    payload.kind.should eq(AdamasV2::IntegerLiteralKind::Decimal)
  end

  it "preserves authored positive signs and grouping in the source-owned payload" do
    source = "+20_000"
    result = BareDecimalLiteralSpecSupport.parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete)
    node = BareDecimalLiteralSpecSupport.number_nodes(result.tree.not_nil!).first
    payload = node.integer_literal.not_nil!
    node.value.should eq("+20000")
    node.span.start_byte.should eq(0_i64)
    node.span.end_byte.should eq(source.bytesize.to_i64)
    payload.raw_spelling.should eq(source)
    payload.value.should eq(20_000_i64)
  end

  it "preserves the existing explicitly signed one control" do
    result = BareDecimalLiteralSpecSupport.parse("+1")

    result.status.should eq(AdamasV2::ParseStatus::Complete)
    node = BareDecimalLiteralSpecSupport.number_nodes(result.tree.not_nil!).first
    node.value.should eq("+1")
    node.integer_literal.not_nil!.raw_spelling.should eq("+1")
  end

  it "preserves positive and negative zero spellings" do
    [{"+0", "+0"}, {"-0", "-0"}].each do |item|
      source = item[0]
      normalized = item[1]
      result = BareDecimalLiteralSpecSupport.parse(source)

      result.status.should eq(AdamasV2::ParseStatus::Complete)
      node = BareDecimalLiteralSpecSupport.number_nodes(result.tree.not_nil!).first
      node.value.should eq(normalized)
      node.integer_literal.not_nil!.value.should eq(0_i64)
      node.integer_literal.not_nil!.raw_spelling.should eq(source)
    end
  end

  it "keeps bare integer operands source-authentic under unary not" do
    [
      {"!1", "1", 1_i64},
      {"!20_000", "20000", 20_000_i64},
    ].each do |item|
      source = item[0]
      normalized = item[1]
      expected = item[2]
      result = BareDecimalLiteralSpecSupport.parse(source)

      result.status.should eq(AdamasV2::ParseStatus::Complete)
      tree = result.tree.not_nil!
      tree.nodes.any?(&.kind.not?).should be_true
      node = BareDecimalLiteralSpecSupport.number_nodes(tree).first
      node.value.should eq(normalized)
      node.integer_literal.not_nil!.value.should eq(expected)
      node.span.start_byte.should eq(1_i64)
      node.integer_literal.not_nil!.raw_spelling.should eq(source.byte_slice(1, source.bytesize - 1))
    end
  end

  it "keeps grouped integer operands source-authentic under method unary not" do
    source = "class Probe\n  def sample\n    !20_000\n  end\nend\n"
    result = BareDecimalLiteralSpecSupport.parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    method.name.should eq("sample")
    tree.nodes.any?(&.kind.not?).should be_true
    node = BareDecimalLiteralSpecSupport.number_nodes(tree).first
    node.value.should eq("20000")
    node.integer_literal.not_nil!.value.should eq(20_000_i64)
    node.integer_literal.not_nil!.raw_spelling.should eq("20_000")
    node.span.start_byte.should eq(source.index("20_000").not_nil!.to_i64)
  end

  it "preserves the sign of a grouped negative literal" do
    source = "-20_000"
    result = BareDecimalLiteralSpecSupport.parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete)
    node = BareDecimalLiteralSpecSupport.number_nodes(result.tree.not_nil!).first
    node.value.should eq("-20000")
    node.integer_literal.not_nil!.value.should eq(-20_000_i64)
    node.integer_literal.not_nil!.raw_spelling.should eq(source)
    node.span.end_byte.should eq(source.bytesize.to_i64)
  end

  it "authenticates signed grouped literals nested after unary signs" do
    [
      {"-+2_000", "+2_000", "+2000", 2_000_i64},
      {"+-2_000", "-2_000", "-2000", -2_000_i64},
    ].each do |item|
      source = item[0]
      raw = item[1]
      normalized = item[2]
      expected = item[3]
      result = BareDecimalLiteralSpecSupport.parse(source)

      result.status.should eq(AdamasV2::ParseStatus::Complete)
      node = BareDecimalLiteralSpecSupport.number_nodes(result.tree.not_nil!).first
      node.value.should eq(normalized)
      node.span.start_byte.should eq(1_i64)
      node.span.end_byte.should eq(7_i64)
      payload = node.integer_literal.not_nil!
      payload.raw_spelling.should eq(raw)
      payload.value.should eq(expected)

      expect_raises(ArgumentError) do
        BareDecimalLiteralSpecSupport.number_tree(source, "2_000", "2000", 2_000_i64, 2_i64)
      end
    end
  end

  it "keeps a grouped numeral whole before a valid member suffix" do
    source = "1_000.to_s"
    tokens = BareDecimalLiteralSpecSupport.integer_tokens(source)

    tokens.size.should eq(1)
    tokens.first.value.should eq("1_000")
    tokens.first.span.start_byte.should eq(0_i64)
    tokens.first.span.end_byte.should eq(5_i64)
  end

  it "keeps a valid instance-variable member suffix outside a bare integer token" do
    ["2.@value", "2.to_s.@value"].each do |source|
      result = BareDecimalLiteralSpecSupport.parse(source)

      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      read = tree.nodes.find { |node| node.kind == AdamasV2::SyntaxNodeKind::ReadInstanceVar }.not_nil!
      read.name.should eq("@value")
      read.span.end_byte.should eq(source.bytesize.to_i64)
      receiver = tree.resolve(read.children.first)
      if source == "2.@value"
        receiver.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
        receiver.span.start_byte.should eq(0_i64)
        receiver.span.end_byte.should eq(1_i64)
      else
        receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
        receiver.name.should eq("to_s")
      end
    end
  end

  it "authenticates the numeric boundary against the current instance-variable start rule" do
    [
      {"2.@value", true},
      {"2.@Upper", true},
      {"2.@_value", false},
      {"2.@", false},
      {"2.@1", false},
      {"2.@@value", false},
    ].each do |item|
      source = item[0]
      expected = item[1]
      if expected
        tree = BareDecimalLiteralSpecSupport.number_tree(source, "2", "2", 2_i64)
        tree.nodes.first.value.should eq("2")
      else
        expect_raises(ArgumentError, "NumberLiteral nodes require exactly one typed source-matching integer or float payload and no children/name") do
          BareDecimalLiteralSpecSupport.number_tree(source, "2", "2", 2_i64)
        end
      end
    end
  end

  it "keeps malformed numeric instance-variable suffixes opaque" do
    ["2.@", "2.@1", "2.@@value"].each do |source|
      result = BareDecimalLiteralSpecSupport.parse(source)

      result.status.should eq(AdamasV2::ParseStatus::Unsupported)
      result.tree.should be_nil
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
      issue.range.start_byte.should eq(0_i64)
      issue.range.end_byte.should eq(source.bytesize.to_i64)
    end
  end

  it "preserves the current unsupported member spelling without treating it as malformed source" do
    result = BareDecimalLiteralSpecSupport.parse("2.@_value")

    result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    result.tree.should be_nil
  end

  it "reads an instance variable with an uppercase name after an integer" do
    result = BareDecimalLiteralSpecSupport.parse("2.@Upper")

    result.status.should eq(AdamasV2::ParseStatus::Complete)
    read = result.tree.not_nil!.nodes.find(&.kind.read_instance_var?).not_nil!
    read.name.should eq("@Upper")
  end

  it "authenticates integer endpoints while admitting common range parsing" do
    source = "1..2"
    parser_result = BareDecimalLiteralSpecSupport.parse(source)
    parser_result.status.should eq(AdamasV2::ParseStatus::Complete), parser_result.issue.try(&.message)
    tree = parser_result.tree.not_nil!
    range = tree.nodes.find(&.kind.range_literal?).not_nil!
    range.value.should eq("..")
    range.children.map { |ref| tree.resolve(ref).value }.should eq(["1", "2"])

    tree = BareDecimalLiteralSpecSupport.number_tree(source, "1", "1", 1_i64)
    tree.nodes.size.should eq(1)
    tree.nodes.first.kind.number_literal?.should be_true

    trailing_tree = BareDecimalLiteralSpecSupport.number_tree(source, "2", "2", 2_i64, 3_i64)
    trailing_tree.nodes.size.should eq(1)
    trailing_tree.nodes.first.kind.number_literal?.should be_true
  end

  it "keeps `!=` as an operator boundary after a bare integer" do
    source = "1!=2"
    result = BareDecimalLiteralSpecSupport.parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete)
    BareDecimalLiteralSpecSupport.number_nodes(result.tree.not_nil!).map { |node| node.value.not_nil! }.should eq(["1", "2"])
    tree = BareDecimalLiteralSpecSupport.number_tree(source, "1", "1", 1_i64)
    tree.nodes.size.should eq(1)
  end

  it "parses grouped values across the I32-to-I64 boundary" do
    [
      {"2_147_483_647", 2_147_483_647_i64},
      {"2_147_483_648", 2_147_483_648_i64},
      {"-2_147_483_648", -2_147_483_648_i64},
      {"-2_147_483_649", -2_147_483_649_i64},
    ].each do |item|
      source = item[0]
      expected = item[1]
      result = BareDecimalLiteralSpecSupport.parse(source)

      result.status.should eq(AdamasV2::ParseStatus::Complete)
      numbers = BareDecimalLiteralSpecSupport.number_nodes(result.tree.not_nil!)
      numbers.size.should eq(1)
      numbers.first.integer_literal.not_nil!.value.should eq(expected)
      numbers.first.integer_literal.not_nil!.raw_spelling.should eq(source)
    end
  end

  it "admits the Int64 endpoints without truncating their payloads" do
    [
      {"9_223_372_036_854_775_807", Int64::MAX},
      {"-9_223_372_036_854_775_808", Int64::MIN},
    ].each do |item|
      source = item[0]
      expected = item[1]
      result = BareDecimalLiteralSpecSupport.parse(source)

      result.status.should eq(AdamasV2::ParseStatus::Complete)
      node = BareDecimalLiteralSpecSupport.number_nodes(result.tree.not_nil!).first
      node.integer_literal.not_nil!.value.should eq(expected)
      node.integer_literal.not_nil!.raw_spelling.should eq(source)
    end
  end

  it "reports positive 2^63 as outside the candidate Int64 checkpoint" do
    # Crystal infers this unsuffixed value as UInt64; this checkpoint admits
    # only signed Int64 bare decimals and must refuse it as unsupported syntax.
    result = BareDecimalLiteralSpecSupport.parse("9_223_372_036_854_775_808")

    result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::IntegerOutOfRange)
  end

  it "rejects a value below Int64 minimum without wrapping" do
    result = BareDecimalLiteralSpecSupport.parse("-9_223_372_036_854_775_809")

    result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::IntegerOutOfRange)
  end

  it "keeps subtraction signs distinct from a signed grouped RHS" do
    positive = BareDecimalLiteralSpecSupport.parse("1-2")
    positive.status.should eq(AdamasV2::ParseStatus::Complete)
    positive_nodes = positive.tree.not_nil!.nodes
    positive_numbers = BareDecimalLiteralSpecSupport.number_nodes(positive.tree.not_nil!)
    positive_numbers.map { |node| node.value.not_nil! }.should eq(["1", "2"])
    positive_nodes.any? { |node| node.kind.call? && node.call_form == AdamasV2::CallForm::Operator }.should be_true

    signed_rhs = BareDecimalLiteralSpecSupport.parse("1 - -2_000")
    signed_rhs.status.should eq(AdamasV2::ParseStatus::Complete)
    rhs = BareDecimalLiteralSpecSupport.number_nodes(signed_rhs.tree.not_nil!).last
    rhs.value.should eq("-2000")
    rhs.integer_literal.not_nil!.raw_spelling.should eq("-2_000")
    rhs.integer_literal.not_nil!.value.should eq(-2_000_i64)
  end

  it "parses grouped literals through the nominal method expression arithmetic route" do
    source = "class Probe\n  def sample\n    20_000 - -2_000\n  end\nend\n"
    result = BareDecimalLiteralSpecSupport.parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    method.name.should eq("sample")
    numbers = BareDecimalLiteralSpecSupport.number_nodes(tree)
    numbers.map { |node| node.value.not_nil! }.should eq(["20000", "-2000"])
    numbers.map { |node| node.integer_literal.not_nil!.value }.should eq([20_000_i64, -2_000_i64])
    numbers.map { |node| node.integer_literal.not_nil!.raw_spelling }.should eq(["20_000", "-2_000"])
  end

  it "does not complete malformed grouping, leading-zero forms, or suffixed/continued integers" do
    float_source = "12_345.5\n12_345e2\n"
    float_result = BareDecimalLiteralSpecSupport.parse(float_source)
    float_result.status.should eq(AdamasV2::ParseStatus::Complete), float_result.issue.try(&.message)
    float_nodes = BareDecimalLiteralSpecSupport.number_nodes(float_result.tree.not_nil!)
      .select { |node| node.float_literal }
    float_nodes.size.should eq(2)
    float_nodes.map { |node| node.float_literal.not_nil!.raw_spelling }
      .should eq(["12_345.5", "12_345e2"] of String)
    float_nodes.map { |node| node.float_literal.not_nil!.kind }
      .should eq([AdamasV2::FloatLiteralKind::Float64, AdamasV2::FloatLiteralKind::Float64] of AdamasV2::FloatLiteralKind)
    float_nodes.each do |node|
      node.integer_literal.should be_nil
      String.new(float_result.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
        .should eq(node.float_literal.not_nil!.raw_spelling)
    end

    [
      "1__0",
      "1_",
      "01",
      "0_0",
      "1_000_i64x",
      "1_000foo",
      "1_000π",
    ].each do |item|
      source = item
      parsed = BareDecimalLiteralSpecSupport.parse(source)
      parsed.status.should_not eq(AdamasV2::ParseStatus::Complete)
    end
  end

  it "preserves the legacy contiguous leading-zero span and authenticates grouped zero errors" do
    [
      {"01_0", "01"},
      {"0_0", "0_0"},
    ].each do |item|
      source = item[0]
      expected_raw = item[1]
      revision = BareDecimalLiteralSpecSupport.revision(source)
      lexed = AdamasV2::Lexer.new(revision).lex

      lexed.status.should eq(AdamasV2::LexStatus::LexicalError)
      error = lexed.items.select(AdamasV2::LexError).first
      error.raw_bytes(revision).should eq(expected_raw.to_slice)
      error.span.start_byte.should eq(0_i64)
      error.span.end_byte.should eq(expected_raw.bytesize.to_i64)
      error.diagnostic.offending_range.start_byte.should eq(0_i64)
      error.diagnostic.offending_range.end_byte.should eq(1_i64)
      lexed.reconstruct(revision).should eq(source.to_slice)
    end
  end

  it "rejects a source-authentic NumberLiteral span that covers only a float prefix" do
    expect_raises(ArgumentError) do
      BareDecimalLiteralSpecSupport.number_tree("12345.5", "12345", "12345", 12_345_i64)
    end
  end

  it "rejects a grouped NumberLiteral span that covers only a float prefix after grouping is admitted" do
    expect_raises(ArgumentError) do
      BareDecimalLiteralSpecSupport.number_tree("12_345.5", "12_345", "12345", 12_345_i64)
    end
  end

  it "does not treat a Unicode codepoint at or below the scanner threshold as a member suffix" do
    expect_raises(ArgumentError) do
      BareDecimalLiteralSpecSupport.number_tree("1.\u{80}", "1", "1", 1_i64)
    end
  end

  it "rejects an integer-shaped suffix slice taken from the fractional part of a float" do
    expect_raises(ArgumentError) do
      BareDecimalLiteralSpecSupport.number_tree("1.12_345", "12_345", "12345", 12_345_i64, 2_i64)
    end
  end

  it "rejects a literal span that omits a unary sign after a control keyword" do
    [
      {"return +1", "1", "1", 1_i64, 8_i64},
      {"break +1", "1", "1", 1_i64, 7_i64},
      {"next -1", "1", "1", 1_i64, 6_i64},
      {"if +1", "1", "1", 1_i64, 4_i64},
      {"return -20_000", "20_000", "20000", 20_000_i64, 8_i64},
    ].each do |item|
      expect_raises(ArgumentError) do
        BareDecimalLiteralSpecSupport.number_tree(item[0], item[1], item[2], item[3], item[4])
      end
    end
  end

  it "accepts an unsigned numeric operand after an adjacent transfer operator" do
    [
      {"return+1", "1", "1", 1_i64, 7_i64},
      {"break+1", "1", "1", 1_i64, 6_i64},
      {"next-1", "1", "1", 1_i64, 5_i64},
    ].each do |item|
      tree = BareDecimalLiteralSpecSupport.number_tree(item[0], item[1], item[2], item[3], item[4])
      tree.nodes.size.should eq(1)
      tree.nodes.first.kind.number_literal?.should be_true
    end
  end

  it "allows a source-authentic literal following ordinary identifier arithmetic" do
    tree = BareDecimalLiteralSpecSupport.number_tree("x+2", "2", "2", 2_i64, 2_i64)
    tree.nodes.size.should eq(1)
    tree.nodes.first.kind.number_literal?.should be_true
  end

  it "rejects signed literal spans adjacent to expression-ending tokens" do
    [
      {"value-2", 5_i64},
      {"true-2", 4_i64},
      {"end-2", 3_i64},
    ].each do |item|
      expect_raises(ArgumentError) do
        BareDecimalLiteralSpecSupport.number_tree(item[0], "-2", "-2", -2_i64, item[1])
      end
    end
  end

  it "rejects an exponent prefix forged as a source-authentic integer token" do
    expect_raises(ArgumentError) do
      BareDecimalLiteralSpecSupport.number_tree("12345e2", "12345", "12345", 12_345_i64)
    end
  end

  it "rejects a suffix prefix forged as a source-authentic integer token" do
    expect_raises(ArgumentError) do
      BareDecimalLiteralSpecSupport.number_tree("12345_i64", "12345", "12345", 12_345_i64)
    end
  end

  it "rejects identifier and Unicode continuation prefixes forged as source-authentic integer tokens" do
    ["12345foo", "12345π", "12345😀"].each do |source|
      expect_raises(ArgumentError) do
        BareDecimalLiteralSpecSupport.number_tree(source, "12345", "12345", 12_345_i64)
      end
    end

    expect_raises(ArgumentError) do
      BareDecimalLiteralSpecSupport.number_tree("😀12345", "12345", "12345", 12_345_i64, 4_i64)
    end
  end

  it "rejects a raw spelling that disagrees with the authenticated source bytes" do
    expect_raises(ArgumentError) do
      BareDecimalLiteralSpecSupport.number_tree("12345", "54321", "54321", 54_321_i64)
    end
  end

  it "rejects a payload value that disagrees with its raw spelling and normalized node value" do
    expect_raises(ArgumentError) do
      BareDecimalLiteralSpecSupport.number_tree("12345", "12345", "12345", 12_346_i64)
    end
  end
end
