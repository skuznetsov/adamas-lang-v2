require "../spec_helper"

describe "compound assignment token boundaries" do
  it "recognizes all pinned assignment-operator spellings as complete tokens" do
    spellings = [
      "//=", "**=", "<<=", ">>=", "||=", "&&=", "&+=", "&-=", "&*=",
      "+=", "-=", "*=", "/=", "%=", "|=", "&=", "^=",
    ]
    expected_kinds = [
      "CompoundAssign", "CompoundAssign", "CompoundAssign", "CompoundAssign",
      "CompoundAssign", "CompoundAssign", "CompoundAssign", "CompoundAssign",
      "CompoundAssign", "PlusAssign", "MinusAssign", "StarAssign",
      "CompoundAssign", "CompoundAssign", "CompoundAssign", "CompoundAssign",
      "CompoundAssign",
    ]
    source = spellings.join(" ")
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("op-assignment-lexer", "mem://all-assignment-operators", "root"),
      source.to_slice
    )
    result = AdamasV2::Lexer.new(revision).lex

    result.status.should eq(AdamasV2::LexStatus::Complete)
    operators = result.items.select(AdamasV2::LexToken).select { |token| spellings.includes?(token.value) }
    operators.map(&.value).should eq(spellings)
    operators.map { |token| token.kind.to_s }.should eq(expected_kinds)
    operators.each do |token|
      token.raw_bytes(revision).should eq(token.value.to_slice)
      (token.span.end_byte - token.span.start_byte).should eq(token.value.bytesize.to_i64)
    end
    result.reconstruct(revision).should eq(source.to_slice)
  end

  it "keeps assignment operator spellings opaque inside strings and comments" do
    spellings = [
      "//=", "**=", "<<=", ">>=", "||=", "&&=", "&+=", "&-=", "&*=",
      "+=", "-=", "*=", "/=", "%=", "|=", "&=", "^=",
    ]
    source = "message = \"+= -= *= ||= &&= <<= >>=\" # += -= *= ||= &&= <<= >>=\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("op-assignment-lexer", "mem://opaque-operators", "root"),
      source.to_slice
    )
    result = AdamasV2::Lexer.new(revision).lex

    result.status.should eq(AdamasV2::LexStatus::Complete)
    result.items.select(AdamasV2::LexToken).none? { |token| spellings.includes?(token.value) }.should be_true
    result.items.select(AdamasV2::LexToken).count(&.kind.string_literal?).should eq(1)
    result.reconstruct(revision).should eq(source.to_slice)
  end

  it "keeps logical operators distinct from longer assignment spellings" do
    source = "left ||= right\nleft &&= ready\nleft || right\nleft && ready\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("op-assignment-lexer", "mem://logical-assignment-boundaries", "root"),
      source.to_slice
    )
    result = AdamasV2::Lexer.new(revision).lex

    result.status.should eq(AdamasV2::LexStatus::Complete)
    tokens = result.items.select(AdamasV2::LexToken)
    logical_assignment_tokens = tokens.select { |token| ["||=", "&&="].includes?(token.value) }
    logical_assignment_tokens.map(&.value).should eq(["||=", "&&="])
    logical_assignment_tokens.map { |token| token.kind.to_s }.should eq(["CompoundAssign", "CompoundAssign"])
    tokens.select { |token| token.kind.in?(AdamasV2::LexTokenKind::Or, AdamasV2::LexTokenKind::And) }
      .map(&.value).should eq(["||", "&&"])
    result.reconstruct(revision).should eq(source.to_slice)
  end

  it "chooses complete compound spellings over overlapping operator prefixes" do
    spellings = ["//=", "/=", "**=", "*=", "<<=", ">>=", "||=", "&&=", "&+=", "&-=", "&*=", "&="]
    source = spellings.join(" ")
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("op-assignment-lexer", "mem://compound-longest-match", "root"),
      source.to_slice
    )
    result = AdamasV2::Lexer.new(revision).lex

    result.status.should eq(AdamasV2::LexStatus::Complete)
    tokens = result.items.select(AdamasV2::LexToken)
    operators = tokens.select { |token| spellings.includes?(token.value) }
    operators.map(&.value).should eq(spellings)
    operators.map { |token| token.kind.to_s }.should eq([
      "CompoundAssign", "CompoundAssign", "CompoundAssign", "StarAssign",
      "CompoundAssign", "CompoundAssign", "CompoundAssign", "CompoundAssign",
      "CompoundAssign", "CompoundAssign", "CompoundAssign", "CompoundAssign",
    ])
    operators.each do |token|
      token.raw_bytes(revision).should eq(token.value.to_slice)
      (token.span.end_byte - token.span.start_byte).should eq(token.value.bytesize.to_i64)
    end

    spaced_supported = "+ = - = * = << = >> = || = && = & + = & - = & * = & ="
    spaced_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("op-assignment-lexer", "mem://operator-equals-spacing-supported", "root"),
      spaced_supported.to_slice
    )
    spaced = AdamasV2::Lexer.new(spaced_revision).lex
    spaced.status.should eq(AdamasV2::LexStatus::Complete)
    spaced_tokens = spaced.items.select(AdamasV2::LexToken)
    spaced_tokens.none? { |token| spellings.includes?(token.value) }.should be_true
    spaced_tokens.map(&.value).should eq([
      "+", "=", "-", "=", "*", "=", "<<", "=", ">>", "=", "||", "=", "&&", "=",
      "&", "+", "=", "&", "-", "=", "&", "*", "=", "&", "=",
    ])
    spaced.reconstruct(spaced_revision).should eq(spaced_supported.to_slice)

    {"/ =", "** ="}.each_with_index do |spaced_operator, index|
      source = "#{spaced_operator}"
      revision = AdamasV2::SourceRevision.capture(
        AdamasV2::SourceUnitKey.new("op-assignment-lexer", "mem://operator-equals-spacing-unsupported-#{index}", "root"),
        source.to_slice
      )
      result = AdamasV2::Lexer.new(revision).lex
      expected_status = index == 0 ? AdamasV2::LexStatus::UnsupportedContext : AdamasV2::LexStatus::UnsupportedSyntax
      result.status.should eq(expected_status)
      result.items.select(AdamasV2::LexToken).none? { |token| spellings.includes?(token.value) }.should be_true
      result.reconstruct(revision).should eq(source.to_slice)
    end
  end
end
