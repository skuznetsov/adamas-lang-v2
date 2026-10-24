require "../spec_helper"

private def float_literal_parse(source : String, label : String) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("float-literal", "mem://float-literal/#{label}", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def float_literal_source(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

describe "shared float literal grammar" do
  it "publishes typed source-owned NumberLiteral payloads without numeric conversion" do
    source = "class FloatLiteralProbe\n  def values\n    1.5\n    1.0\n    1e2\n    1e+2\n    1e-2\n    1.5_f32\n    1_f32\n    1_000.5e+2\n    -1.5\n    +1.5\n    1.2..3\n    1.2...3\n    1.2.foo\n  end\nend\n"
    revision, result = float_literal_parse(source, "accepted-forms")
    result.status.should eq(AdamasV2::ParseStatus::Complete), "#{result.status}: #{result.issue.try(&.message)}"
    tree = result.tree.not_nil!

    floats = tree.nodes.select { |node| node.kind.number_literal? && node.float_literal }
    floats.map { |node| float_literal_source(revision, node.span) }.should eq(
      ["1.5", "1.0", "1e2", "1e+2", "1e-2", "1.5_f32", "1_f32", "1_000.5e+2", "-1.5", "+1.5", "1.2", "1.2", "1.2"] of String
    )
    floats.each do |node|
      node.integer_literal.should be_nil
      node.float_literal.not_nil!.raw_spelling.should eq(float_literal_source(revision, node.span))
      node.span.validate_for!(revision)
    end
    floats.map(&.value).should eq(
      ["1.5", "1.0", "1e2", "1e+2", "1e-2", "1.5", "1", "1000.5e+2", "-1.5", "+1.5", "1.2", "1.2", "1.2"] of String?
    )
    floats.map { |node| node.float_literal.not_nil!.kind }.should eq(
      [AdamasV2::FloatLiteralKind::Float64, AdamasV2::FloatLiteralKind::Float64,
       AdamasV2::FloatLiteralKind::Float64, AdamasV2::FloatLiteralKind::Float64,
       AdamasV2::FloatLiteralKind::Float64, AdamasV2::FloatLiteralKind::Float32,
       AdamasV2::FloatLiteralKind::Float32, AdamasV2::FloatLiteralKind::Float64,
       AdamasV2::FloatLiteralKind::Float64, AdamasV2::FloatLiteralKind::Float64,
       AdamasV2::FloatLiteralKind::Float64, AdamasV2::FloatLiteralKind::Float64,
       AdamasV2::FloatLiteralKind::Float64] of AdamasV2::FloatLiteralKind
    )

    ranges = tree.nodes.select(&.kind.range_literal?)
    ranges.size.should eq(2)
    ranges.each do |range|
      tree.resolve(range.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      tree.resolve(range.children.first).float_literal.should_not be_nil
    end
    member = tree.nodes.find { |node| node.kind.call? && node.name == "foo" }.not_nil!
    tree.resolve(member.children.first).float_literal.should_not be_nil
  end

  it "keeps integer payloads distinct and does not admit malformed float boundaries" do
    source = "class FloatIntegerControlProbe\n  def values\n    1\n    12_i32\n    0x10\n  end\nend\n"
    _revision, result = float_literal_parse(source, "integer-controls")
    result.status.should eq(AdamasV2::ParseStatus::Complete), "#{result.status}: #{result.issue.try(&.message)}"
    number_nodes = result.tree.not_nil!.nodes.select(&.kind.number_literal?)
    number_nodes.size.should eq(3)
    number_nodes.each do |node|
      node.integer_literal.should_not be_nil
      node.float_literal.should be_nil
    end

    hex_suffix_revision, hex_suffix = float_literal_parse("0x10_f32\n", "hexadecimal-f32-digits")
    hex_suffix.status.should eq(AdamasV2::ParseStatus::Complete), hex_suffix.issue.try(&.message)
    hex_literal = hex_suffix.tree.not_nil!.nodes.find(&.kind.number_literal?).not_nil!
    hex_literal.integer_literal.should_not be_nil
    hex_literal.float_literal.should be_nil
    float_literal_source(hex_suffix_revision, hex_literal.span).should eq("0x10_f32")

    [
      {"leading-dot", ".5"},
      {"trailing-dot", "1."},
      {"incomplete-exponent", "1e"},
      {"incomplete-signed-exponent", "1e+"},
      {"identifier-suffix", "1.2foo"},
      {"exponent-identifier-suffix", "1e2foo"},
      {"integer-type-suffix-on-float", "1.5_i32"},
      {"unsupported-float-suffix", "1.5_f16"},
      {"uppercase-float-suffix", "1.0_F32"},
      {"repeated-separator", "1__0.5"},
      {"separator-before-fraction", "1_.5"},
      {"separator-after-exponent", "1e_2"},
      {"separator-after-exponent-sign", "1e+_2"},
      {"repeated-separator-before-exponent", "1__e2"},
      {"repeated-fraction-separator-before-exponent", "1.2__e3"},
      {"leading-zero", "01.5"},
      {"leading-zero-with-separator", "0_0.5"},
      {"binary-fraction", "0b101.5"},
      {"octal-fraction", "0o12.5"},
      {"hex-fraction", "0x10.5"},
      {"binary-float-suffix", "0b101_f32"},
      {"octal-float-suffix", "0o12_f64"},
      {"float-call", "1.5()"},
    ].each do |label, expression|
      source = "class FloatLiteralBadProbe\n  def value\n    #{expression}\n  end\nend\n"
      _revision, bad = float_literal_parse(source, label)
      bad.status.should_not eq(AdamasV2::ParseStatus::Complete), "#{label}: unexpectedly parsed"
      bad.tree.should be_nil
      bad.root.should be_nil
    end
  end

  it "preserves Pin's exponent, suffix, and range boundaries" do
    source = "class FloatLiteralBoundaryProbe\n  def values\n    1E2\n    1e2_3\n    1e9999\n    1_f64\n    1e2_f32\n    -1_f64\n    1_e2\n    0_e2\n    0e2\n    1.2_e3\n    1.2..3.4\n    1.e2\n    1._5\n  end\nend\n"
    revision, result = float_literal_parse(source, "pin-boundaries")
    result.status.should eq(AdamasV2::ParseStatus::Complete), "#{result.status}: #{result.issue.try(&.message)}"
    tree = result.tree.not_nil!

    floats = tree.nodes.select { |node| node.kind.number_literal? && node.float_literal }
    floats.map { |node| float_literal_source(revision, node.span) }.should eq(
      ["1E2", "1e2_3", "1e9999", "1_f64", "1e2_f32", "-1_f64", "1_e2", "0_e2", "0e2", "1.2_e3", "1.2", "3.4"] of String
    )
    floats.map(&.value).should eq(
      ["1E2", "1e23", "1e9999", "1", "1e2", "-1", "1e2", "0e2", "0e2", "1.2e3", "1.2", "3.4"] of String?
    )
    floats.map { |node| node.float_literal.not_nil!.kind }.should eq(
      [AdamasV2::FloatLiteralKind::Float64, AdamasV2::FloatLiteralKind::Float64,
       AdamasV2::FloatLiteralKind::Float64, AdamasV2::FloatLiteralKind::Float64,
       AdamasV2::FloatLiteralKind::Float32, AdamasV2::FloatLiteralKind::Float64,
       AdamasV2::FloatLiteralKind::Float64, AdamasV2::FloatLiteralKind::Float64,
       AdamasV2::FloatLiteralKind::Float64, AdamasV2::FloatLiteralKind::Float64,
       AdamasV2::FloatLiteralKind::Float64, AdamasV2::FloatLiteralKind::Float64] of AdamasV2::FloatLiteralKind
    )

    range = tree.nodes.find(&.kind.range_literal?).not_nil!
    tree.resolve(range.children[0]).float_literal.should_not be_nil
    tree.resolve(range.children[1]).float_literal.should_not be_nil

    integer_member = tree.nodes.find { |node| node.kind.call? && node.name == "e2" }.not_nil!
    integer_receiver = tree.resolve(integer_member.children.first)
    integer_receiver.integer_literal.should_not be_nil
    integer_receiver.float_literal.should be_nil

    underscore_member = tree.nodes.find { |node| node.kind.call? && node.name == "_5" }.not_nil!
    underscore_receiver = tree.resolve(underscore_member.children.first)
    underscore_receiver.integer_literal.should_not be_nil
    underscore_receiver.float_literal.should be_nil
  end

  it "projects one source-reconstructing public float token at each measured boundary" do
    {"1E2", "1e2_3", "1_f64", "-1_f64", "1.2", "1_e2", "1.2_e3"}.each_with_index do |spelling, index|
      revision = AdamasV2::SourceRevision.capture(
        AdamasV2::SourceUnitKey.new("float-literal-lexer", "mem://float-literal/lexer/#{index}", "root"),
        spelling.to_slice
      )
      lexed = AdamasV2::Lexer.new(revision).lex
      lexed.status.should eq(AdamasV2::LexStatus::Complete), spelling
      tokens = lexed.items.select(AdamasV2::LexToken)
      tokens.size.should eq(1), spelling
      tokens.first.kind.should eq(AdamasV2::LexTokenKind::FloatLiteral), spelling
      tokens.first.value.should eq(spelling)
      lexed.reconstruct(revision).should eq(spelling.to_slice)
    end
  end

  it "keeps float atoms available to command-call and yield argument entries" do
    source = "class FloatLiteralArgumentProbe\n  def command_value\n    consume 1.5\n  end\n  def yield_value\n    yield(1.5)\n  end\nend\n"
    _revision, result = float_literal_parse(source, "command-and-yield-arguments")
    result.status.should eq(AdamasV2::ParseStatus::Complete), "#{result.status}: #{result.issue.try(&.message)}"
    tree = result.tree.not_nil!

    command = tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    command.children.size.should eq(1)
    tree.resolve(command.children.first).float_literal.should_not be_nil

    yielded = tree.nodes.find(&.kind.yield?).not_nil!
    yielded.children.size.should eq(1)
    tree.resolve(yielded.children.first).float_literal.should_not be_nil
  end

  it "refuses float payloads explicitly in the integer-only scalar lane" do
    {
      {"1.5", AdamasV2::FloatLiteralKind::Float64},
      {"1_f64", AdamasV2::FloatLiteralKind::Float64},
      {"1e2_f32", AdamasV2::FloatLiteralKind::Float32},
    }.each_with_index do |(spelling, expected_kind), index|
      revision, parsed = float_literal_parse("#{spelling}\n", "scalar-refusal-#{index}")
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      tree = parsed.tree.not_nil!
      literal = tree.nodes.find(&.kind.number_literal?).not_nil!
      literal.integer_literal.should be_nil
      literal.float_literal.not_nil!.kind.should eq(expected_kind)

      lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [literal.ref], literal.span)
      lowered.success?.should be_false
      lowered.tree.should be_nil
      diagnostic = lowered.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      diagnostic.range.should eq(literal.span)
    end
  end
end
