require "../spec_helper"

describe "compound assignment token boundaries" do
  it "recognizes the fixed operators independently of the token to their left" do
    source = "+= 1\n1 -= 2\n@counter *= 3\n@@counter += 4\ncall() -= 5\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("op-assignment-lexer", "mem://fixed-operators", "root"),
      source.to_slice
    )
    result = AdamasV2::Lexer.new(revision).lex

    result.status.should eq(AdamasV2::LexStatus::Complete)
    operators = result.items.select(AdamasV2::LexToken).select do |token|
      token.kind.in?(
        AdamasV2::LexTokenKind::PlusAssign,
        AdamasV2::LexTokenKind::MinusAssign,
        AdamasV2::LexTokenKind::StarAssign
      )
    end
    operators.map { |token| {token.kind, token.value} }.should eq([
      {AdamasV2::LexTokenKind::PlusAssign, "+="},
      {AdamasV2::LexTokenKind::MinusAssign, "-="},
      {AdamasV2::LexTokenKind::StarAssign, "*="},
      {AdamasV2::LexTokenKind::PlusAssign, "+="},
      {AdamasV2::LexTokenKind::MinusAssign, "-="},
    ])
    operators.each do |token|
      (token.span.end_byte - token.span.start_byte).should eq(2_i64)
      token.raw_bytes(revision).should eq(token.value.to_slice)
    end
    result.reconstruct(revision).should eq(source.to_slice)
  end

  it "keeps operator spellings inside string and comment bytes opaque" do
    source = "message = \"+= -= *= ||= &&=\" # += -= *= ||= &&=\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("op-assignment-lexer", "mem://opaque-operators", "root"),
      source.to_slice
    )
    result = AdamasV2::Lexer.new(revision).lex

    result.status.should eq(AdamasV2::LexStatus::Complete)
    result.items.select(AdamasV2::LexToken).none? do |token|
      token.kind.in?(
        AdamasV2::LexTokenKind::PlusAssign,
        AdamasV2::LexTokenKind::MinusAssign,
        AdamasV2::LexTokenKind::StarAssign,
        AdamasV2::LexTokenKind::Or,
        AdamasV2::LexTokenKind::And
      )
    end.should be_true
    result.items.select(AdamasV2::LexToken).count(&.kind.string_literal?).should eq(1)
    result.reconstruct(revision).should eq(source.to_slice)
  end

  it "keeps logical assignment spellings deferred without splitting ordinary logical operators" do
    ["&&=", "||="].each do |operator|
      source = "left #{operator} right"
      revision = AdamasV2::SourceRevision.capture(
        AdamasV2::SourceUnitKey.new("op-assignment-lexer", "mem://deferred-#{operator}", "root"),
        source.to_slice
      )
      result = AdamasV2::Lexer.new(revision).lex

      result.status.should eq(AdamasV2::LexStatus::UnsupportedSyntax)
      result.items.select(AdamasV2::LexToken).map(&.value).should eq(["left"])
      tail = result.items.last.as(AdamasV2::LexUnsupported)
      tail.span.start_byte.should eq(source.index(operator).not_nil!.to_i64)
      tail.raw_bytes(revision).should eq("#{operator} right".to_slice)
      result.reconstruct(revision).should eq(source.to_slice)
    end

    source = "left || right\nleft && right\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("op-assignment-lexer", "mem://logical-operators", "root"),
      source.to_slice
    )
    result = AdamasV2::Lexer.new(revision).lex

    result.status.should eq(AdamasV2::LexStatus::Complete)
    logical = result.items.select(AdamasV2::LexToken).select do |token|
      token.kind.in?(AdamasV2::LexTokenKind::Or, AdamasV2::LexTokenKind::And)
    end
    logical.map { |token| {token.kind, token.value} }.should eq([
      {AdamasV2::LexTokenKind::Or, "||"},
      {AdamasV2::LexTokenKind::And, "&&"},
    ])
    result.reconstruct(revision).should eq(source.to_slice)
  end
end
