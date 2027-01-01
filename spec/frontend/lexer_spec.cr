require "../spec_helper"
require "json"

private def lexer_fixture_revision(fixture : JSON::Any) : AdamasV2::SourceRevision
  unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://lexer-slice", "root")
  fields = fixture.as_h
  if encoded = fields["source_bytes"]?
    bytes = Bytes.new(encoded.as_a.size)
    encoded.as_a.each_with_index do |byte, index|
      bytes[index] = byte.as_i.to_u8
    end
    AdamasV2::SourceRevision.capture(unit, bytes)
  else
    AdamasV2::SourceRevision.capture(unit, fields["source"].as_s.to_slice)
  end
end

private def fixture_range(range : JSON::Any) : Tuple(Int64, Int64)
  values = range.as_a
  {values[0].as_i.to_i64, values[1].as_i.to_i64}
end

describe AdamasV2::Lexer do
  it "emits common range operators globally while keeping literal and comment text opaque" do
    source = "1..2 3...4 \".. ...\" # .. ...\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("lexer-spec", "mem://common-range-token-opacity", "root"),
      source.to_slice
    )
    result = AdamasV2::Lexer.new(revision).lex

    result.status.should eq(AdamasV2::LexStatus::Complete)
    range_tokens = result.items.select(AdamasV2::LexToken).select do |token|
      token.kind.in?(AdamasV2::LexTokenKind::InclusiveRangeDelimiter, AdamasV2::LexTokenKind::ExclusiveRangeDelimiter)
    end
    range_tokens.map { |token| {token.kind, token.value} }.should eq([
      {AdamasV2::LexTokenKind::InclusiveRangeDelimiter, ".."},
      {AdamasV2::LexTokenKind::ExclusiveRangeDelimiter, "..."},
    ])
    range_tokens.map { |token| {token.span.start_byte, token.span.end_byte} }.should eq([
      {1_i64, 3_i64},
      {6_i64, 9_i64},
    ])
    result.items.select(AdamasV2::LexToken).count { |token| token.kind.string_literal? }.should eq(1)
    result.reconstruct(revision).should eq(source.to_slice)
  end

  it "splits numeric member suffixes into the existing public token vocabulary" do
    source = "2.to_i32"
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://legacy-numeric-suffix", "root")
    revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
    result = AdamasV2::Lexer.new(revision).lex

    result.status.should eq(AdamasV2::LexStatus::Complete)
    tokens = result.items.select(AdamasV2::LexToken)
    tokens.map(&.kind).should eq([
      AdamasV2::LexTokenKind::IntegerLiteral,
      AdamasV2::LexTokenKind::Dot,
      AdamasV2::LexTokenKind::Identifier,
    ])
    tokens.map(&.value).should eq(["2", ".", "to_i32"])
    tokens.map { |token| {token.span.start_byte, token.span.end_byte} }.should eq([
      {0_i64, 1_i64},
      {1_i64, 2_i64},
      {2_i64, 8_i64},
    ])
    result.reconstruct(revision).should eq(source.to_slice)
  end

  it "classifies double-colon separators and retains whitespace spans" do
    source = "Foo:: Bar"
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://qualified-path-tokens", "root")
    revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
    result = AdamasV2::Lexer.new(revision).lex

    result.status.should eq(AdamasV2::LexStatus::Complete)
    result.items.select(AdamasV2::LexToken).map do |token|
      {token.kind.to_s, token.value, token.span.start_byte, token.span.end_byte}
    end.should eq([
      {"Constant", "Foo", 0_i64, 3_i64},
      {"DoubleColon", "::", 3_i64, 5_i64},
      {"Constant", "Bar", 6_i64, 9_i64},
    ])
    trivia = result.items.select(AdamasV2::LexTrivia).first
    trivia.kind.should eq(AdamasV2::TriviaKind::HorizontalSpace)
    trivia.span.start_byte.should eq(5_i64)
    trivia.span.end_byte.should eq(6_i64)
    result.reconstruct(revision).should eq(source.to_slice)
  end

  it "keeps plain UTF-8 string bodies lossless with quote-inclusive byte spans" do
    {
      {"\"\"", ""},
      {"\"hello π#<loc:1:1>\"", "hello π#<loc:1:1>"},
      {"\"tab\tinside\"", "tab\tinside"},
    }.each do |source, value|
      unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://plain-string", "root")
      revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
      result = AdamasV2::Lexer.new(revision).lex

      result.status.should eq(AdamasV2::LexStatus::Complete)
      result.items.size.should eq(1)
      token = result.items.first.as(AdamasV2::LexToken)
      token.kind.should eq(AdamasV2::LexTokenKind::StringLiteral)
      token.value.should eq(value)
      token.span.start_byte.should eq(0_i64)
      token.span.end_byte.should eq(source.bytesize.to_i64)
      token.raw_bytes(revision).should eq(source.to_slice)
      result.reconstruct(revision).should eq(source.to_slice)
    end
  end

  it "recognizes one raw character scalar with exact quoted source bytes" do
    {
      {"'!'", "!"},
      {"'π'", "π"},
      {"'\n'", "\n"},
      {"'\r'", "\r"},
    }.each do |source, value|
      unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://raw-character/#{source.bytesize}", "root")
      revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
      result = AdamasV2::Lexer.new(revision).lex

      result.status.should eq(AdamasV2::LexStatus::Complete)
      result.items.size.should eq(1)
      token = result.items.first.as(AdamasV2::LexToken)
      token.kind.should eq(AdamasV2::LexTokenKind::CharLiteral)
      token.value.should eq(value)
      token.span.start_byte.should eq(0_i64)
      token.span.end_byte.should eq(source.bytesize.to_i64)
      token.raw_bytes(revision).should eq(source.to_slice)
      result.reconstruct(revision).should eq(source.to_slice)
    end
  end

  it "decodes all eleven simple character escapes with exact source bytes" do
    escapes = [
      {0x5c_u8, 0x5c},
      {0x27_u8, 0x27},
      {0x61_u8, 0x07},
      {0x62_u8, 0x08},
      {0x65_u8, 0x1b},
      {0x66_u8, 0x0c},
      {0x6e_u8, 0x0a},
      {0x72_u8, 0x0d},
      {0x74_u8, 0x09},
      {0x76_u8, 0x0b},
      {0x30_u8, 0x00},
    ]

    escapes.each_with_index do |(escape_byte, decoded_codepoint), index|
      source_bytes = Bytes[0x27_u8, 0x5c_u8, escape_byte, 0x27_u8]
      unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://character-escape/#{index}", "root")
      revision = AdamasV2::SourceRevision.capture(unit, source_bytes)
      result = AdamasV2::Lexer.new(revision).lex

      result.status.should eq(AdamasV2::LexStatus::Complete), "escape byte #{escape_byte}"
      result.items.size.should eq(1), "escape byte #{escape_byte}"
      token = result.items.first.as(AdamasV2::LexToken)
      token.kind.should eq(AdamasV2::LexTokenKind::CharLiteral)
      token.value.to_slice.to_a.should eq([decoded_codepoint.to_u8]), "escape byte #{escape_byte}"
      token.value.each_char.map(&.ord).to_a.should eq([decoded_codepoint]), "escape byte #{escape_byte}"
      token.span.start_byte.should eq(0_i64)
      token.span.end_byte.should eq(source_bytes.size.to_i64)
      token.raw_bytes(revision).should eq(source_bytes)
      result.reconstruct(revision).should eq(source_bytes)
    end
  end

  it "keeps deferred Unicode character escapes outside the simple slice as unsupported syntax" do
    escaped_sources = [
      String.new(Bytes[0x27_u8, 0x5c_u8, 0x75_u8, 0x30_u8, 0x30_u8, 0x34_u8, 0x31_u8, 0x27_u8]),
      String.new(Bytes[0x27_u8, 0x5c_u8, 0x75_u8, 0x7b_u8, 0x34_u8, 0x31_u8, 0x7d_u8, 0x27_u8]),
    ]

    escaped_sources.each_with_index do |source, index|
      unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://character-unicode-escape/#{index}", "root")
      revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
      result = AdamasV2::Lexer.new(revision).lex

      result.status.should eq(AdamasV2::LexStatus::UnsupportedSyntax)
      result.items.last.should be_a(AdamasV2::LexUnsupported)
      result.items.last.as(AdamasV2::LexUnsupported).kind.should eq(AdamasV2::LexUnsupportedKind::Syntax)
      result.items.any?(&.is_a?(AdamasV2::LexError)).should be_false
      result.reconstruct(revision).should eq(source.to_slice)
    end
  end

  it "rejects malformed simple character escape spellings without losing source coverage" do
    malformed_sources = [
      String.new(Bytes[0x27_u8, 0x5c_u8, 0x78_u8, 0x27_u8]),
      String.new(Bytes[0x27_u8, 0x5c_u8, 0x31_u8, 0x27_u8]),
      String.new(Bytes[0x27_u8, 0x5c_u8, 0x30_u8]),
      String.new(Bytes[0x27_u8, 0x5c_u8, 0x30_u8, 0x78_u8, 0x27_u8]),
      String.new(Bytes[0x27_u8, 0x5c_u8, 0x27_u8]),
      String.new(Bytes[0x27_u8, 0x5c_u8, 0x27_u8, 0x78_u8, 0x27_u8]),
    ]

    malformed_sources.each_with_index do |source, index|
      unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://malformed-character-escape/#{index}", "root")
      revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
      result = AdamasV2::Lexer.new(revision).lex

      result.status.should eq(AdamasV2::LexStatus::LexicalError)
      errors = result.items.select(&.is_a?(AdamasV2::LexError))
      errors.size.should eq(1), "malformed source #{index}"
      error = errors.first.as(AdamasV2::LexError)
      error.diagnostic.code.should eq(AdamasV2::LexDiagnosticCode::MalformedCharacterLiteral)
      error.span.start_byte.should eq(0_i64)
      error.span.end_byte.should eq(source.bytesize.to_i64), "malformed source #{index}"
      error.diagnostic.offending_range.start_byte.should eq(0_i64)
      error.diagnostic.offending_range.end_byte.should eq(1_i64)
      result.items.any?(&.is_a?(AdamasV2::LexToken)).should be_false
      result.reconstruct(revision).should eq(source.to_slice)
    end
  end

  it "rejects malformed raw character spellings without losing source coverage" do
    malformed_sources = [
      "''",
      "'ab'",
      "'x",
      "'''",
      "'\r\n'",
      "'e\u0301'",
      String.new(Bytes[0x27_u8, 0x00_u8, 0x27_u8]),
    ]

    malformed_sources.each_with_index do |source, index|
      unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://malformed-character/#{index}", "root")
      revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
      result = AdamasV2::Lexer.new(revision).lex

      result.status.should eq(AdamasV2::LexStatus::LexicalError)
      error = result.items.find(&.is_a?(AdamasV2::LexError)).as(AdamasV2::LexError)
      error.diagnostic.code.should eq(AdamasV2::LexDiagnosticCode::MalformedCharacterLiteral)
      error.span.start_byte.should eq(0_i64)
      error.diagnostic.offending_range.start_byte.should eq(0_i64)
      error.diagnostic.offending_range.end_byte.should eq(1_i64)
      result.reconstruct(revision).should eq(source.to_slice)
    end
  end

  it "rejects a forged malformed-character diagnostic on a non-quote source byte" do
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://forged-character-diagnostic", "root")
    revision = AdamasV2::SourceRevision.capture(unit, "x".to_slice)
    arena = AdamasV2::ArenaId.create(revision, "lexer")
    coverage = AdamasV2::RawByteRange.new(revision, 0, 1)
    forged = AdamasV2::LexError.new(
      AdamasV2::LexItemId.new(AdamasV2::NodeRef.new(arena, 0)),
      AdamasV2::SourceSpan.new(revision, 0, 1),
      AdamasV2::LexDiagnostic.new(
        AdamasV2::LexDiagnosticCode::MalformedCharacterLiteral,
        "Malformed character literal",
        AdamasV2::RawByteRange.new(revision, 0, 1)
      )
    )

    expect_raises(ArgumentError) do
      AdamasV2::LexedRevision.new(
        revision,
        AdamasV2::LexStatus::LexicalError,
        arena,
        [forged] of AdamasV2::LexItem,
        [coverage],
        AdamasV2::SourceSpan.new(revision, 1, 1)
      )
    end
  end

  it "rejects a fabricated unterminated-string diagnostic inside a closed string" do
    source = "\"valid\""
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://forged-string-diagnostic", "root")
    revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
    arena = AdamasV2::ArenaId.create(revision, "lexer")
    coverage = AdamasV2::RawByteRange.new(revision, 0, source.bytesize.to_i64)
    forged = AdamasV2::LexError.new(
      AdamasV2::LexItemId.new(AdamasV2::NodeRef.new(arena, 0)),
      AdamasV2::SourceSpan.new(revision, 0, source.bytesize.to_i64),
      AdamasV2::LexDiagnostic.new(
        AdamasV2::LexDiagnosticCode::UnterminatedString,
        "Unterminated string literal",
        AdamasV2::RawByteRange.new(revision, 0, 1)
      )
    )

    expect_raises(ArgumentError) do
      AdamasV2::LexedRevision.new(
        revision,
        AdamasV2::LexStatus::LexicalError,
        arena,
        [forged] of AdamasV2::LexItem,
        [coverage],
        AdamasV2::SourceSpan.new(revision, source.bytesize.to_i64, source.bytesize.to_i64)
      )
    end
  end

  it "rejects an unterminated-string diagnostic over a guarded escape suffix" do
    source = Bytes[0x22_u8, 0x61_u8, 0x5c_u8, 0x71_u8]
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://forged-unsupported-escape-diagnostic", "root")
    revision = AdamasV2::SourceRevision.capture(unit, source)
    arena = AdamasV2::ArenaId.create(revision, "lexer")
    coverage = AdamasV2::RawByteRange.new(revision, 0, source.size.to_i64)
    forged = AdamasV2::LexError.new(
      AdamasV2::LexItemId.new(AdamasV2::NodeRef.new(arena, 0)),
      AdamasV2::SourceSpan.new(revision, 0, source.size.to_i64),
      AdamasV2::LexDiagnostic.new(
        AdamasV2::LexDiagnosticCode::UnterminatedString,
        "Unterminated string literal",
        AdamasV2::RawByteRange.new(revision, 0, 1)
      )
    )

    expect_raises(ArgumentError) do
      AdamasV2::LexedRevision.new(
        revision,
        AdamasV2::LexStatus::LexicalError,
        arena,
        [forged] of AdamasV2::LexItem,
        [coverage],
        AdamasV2::SourceSpan.new(revision, source.size.to_i64, source.size.to_i64)
      )
    end
  end

  it "preserves invalid UTF-8 precedence when the first byte is a character delimiter" do
    source = Bytes[0x27_u8, 0xff_u8, 0x27_u8]
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://invalid-character-encoding", "root")
    revision = AdamasV2::SourceRevision.capture(unit, source)
    result = AdamasV2::Lexer.new(revision).lex

    result.status.should eq(AdamasV2::LexStatus::InvalidEncoding)
    result.items.should be_empty
    result.arena_id.should be_nil
    result.invalid_encoding.not_nil!.diagnostic.code.should eq(AdamasV2::LexDiagnosticCode::InvalidEncoding)
  end

  it "keeps escaped string payload raw in the public legacy token" do
    source = String.new(Bytes[0x22_u8, 0x61_u8, 0x5c_u8, 0x6e_u8, 0x62_u8, 0x22_u8])
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://escaped-string", "root")
    revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
    result = AdamasV2::Lexer.new(revision).lex

    result.status.should eq(AdamasV2::LexStatus::Complete)
    result.items.size.should eq(1)
    token = result.items.first.as(AdamasV2::LexToken)
    token.kind.should eq(AdamasV2::LexTokenKind::StringLiteral)
    token.value.should eq(String.new(Bytes[0x61_u8, 0x5c_u8, 0x6e_u8, 0x62_u8]))
    token.raw_bytes(revision).should eq(source.to_slice)
    result.reconstruct(revision).should eq(source.to_slice)
  end

  it "does not project a backtick command as a public string literal" do
    source = "`echo hi`"
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://backtick-command", "root")
    revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
    result = AdamasV2::Lexer.new(revision).lex

    result.status.should_not eq(AdamasV2::LexStatus::Complete)
    result.items.select(AdamasV2::LexToken).any?(&.kind.string_literal?).should be_false
    result.reconstruct(revision).should eq(source.to_slice)
  end

  it "keeps raw multiline strings outside the plain slice" do
    source = String.new(Bytes[0x22_u8, 0x61_u8, 0x0a_u8, 0x62_u8, 0x22_u8])
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://unsupported-string", "root")
    revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
    result = AdamasV2::Lexer.new(revision).lex

    result.status.should eq(AdamasV2::LexStatus::UnsupportedContext)
    result.items.last.as(AdamasV2::LexUnsupported).span.start_byte.should eq(0_i64)
    result.reconstruct(revision).should eq(source.to_slice)
  end

  it "lexes a closed interpolation as one raw public string token" do
    source = String.new(Bytes[0x22_u8, 0x23_u8, 0x7b_u8, 0x6e_u8, 0x61_u8, 0x6d_u8, 0x65_u8, 0x7d_u8, 0x22_u8])
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://interpolated-string", "root")
    revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
    result = AdamasV2::Lexer.new(revision).lex

    result.status.should eq(AdamasV2::LexStatus::Complete)
    result.items.size.should eq(1)
    token = result.items.first.as(AdamasV2::LexToken)
    token.kind.should eq(AdamasV2::LexTokenKind::StringLiteral)
    token.value.should eq(String.new(Bytes[0x23_u8, 0x7b_u8, 0x6e_u8, 0x61_u8, 0x6d_u8, 0x65_u8, 0x7d_u8]))
    token.span.start_byte.should eq(0_i64)
    token.span.end_byte.should eq(source.bytesize.to_i64)
    result.raw_ledger.map { |range| {range.start_byte, range.end_byte} }.should eq([{0_i64, source.bytesize.to_i64}])
    result.reconstruct(revision).should eq(source.to_slice)
  end

  it "projects nested arrays, blocks, and comment braces as one dense legacy token" do
    source = String.build do |io|
      io << '"' << '#' << '{'
      io << "[1].map { [2].map { 3 } } # } fake close\n}tail"
      io << '"'
    end
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://nested-interpolation-projection", "root")
    revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
    result = AdamasV2::Lexer.new(revision).lex

    result.status.should eq(AdamasV2::LexStatus::Complete)
    result.items.size.should eq(1)
    token = result.items.first.as(AdamasV2::LexToken)
    token.kind.should eq(AdamasV2::LexTokenKind::StringLiteral)
    token.value.should eq(source.byte_slice(1, source.bytesize - 2))
    token.id.node_ref.index.should eq(0_i64)
    result.raw_ledger.map { |range| {range.start_byte, range.end_byte} }.should eq([{0_i64, source.bytesize.to_i64}])
    result.reconstruct(revision).should eq(source.to_slice)
  end

  it "projects an empty interpolation as a complete raw legacy token" do
    source = String.build do |io|
      io << '"' << '#' << '{' << '}' << '"'
    end
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://empty-interpolation-projection", "root")
    revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
    result = AdamasV2::Lexer.new(revision).lex

    result.status.should eq(AdamasV2::LexStatus::Complete)
    result.items.size.should eq(1)
    token = result.items.first.as(AdamasV2::LexToken)
    token.kind.should eq(AdamasV2::LexTokenKind::StringLiteral)
    token.value.should eq(String.new(Bytes[0x23_u8, 0x7b_u8, 0x7d_u8]))
    token.id.node_ref.index.should eq(0_i64)
    result.reconstruct(revision).should eq(source.to_slice)
  end

  it "reports a NUL inside a quoted string as an unterminated-string error at the NUL" do
    source = Bytes[0x22_u8, 0x61_u8, 0x00_u8, 0x62_u8, 0x22_u8]
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://nul-string", "root")
    revision = AdamasV2::SourceRevision.capture(unit, source)
    result = AdamasV2::Lexer.new(revision).lex

    result.status.should eq(AdamasV2::LexStatus::LexicalError)
    error = result.items.last.as(AdamasV2::LexError)
    error.diagnostic.code.should eq(AdamasV2::LexDiagnosticCode::UnterminatedString)
    error.span.start_byte.should eq(0_i64)
    error.span.end_byte.should eq(source.size.to_i64)
    error.diagnostic.offending_range.start_byte.should eq(2_i64)
    error.diagnostic.offending_range.end_byte.should eq(3_i64)
    result.reconstruct(revision).should eq(source)
  end

  it "reports an unclosed plain quote at EOF without losing source bytes" do
    source = "\"unfinished π"
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://eof-string", "root")
    revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
    result = AdamasV2::Lexer.new(revision).lex

    result.status.should eq(AdamasV2::LexStatus::LexicalError)
    error = result.items.last.as(AdamasV2::LexError)
    error.diagnostic.code.should eq(AdamasV2::LexDiagnosticCode::UnterminatedString)
    error.span.start_byte.should eq(0_i64)
    error.span.end_byte.should eq(source.bytesize.to_i64)
    error.diagnostic.offending_range.start_byte.should eq(0_i64)
    error.diagnostic.offending_range.end_byte.should eq(1_i64)
    result.reconstruct(revision).should eq(source.to_slice)
  end

  it "classifies a final unmatched string backslash as an unterminated quote" do
    source = String.new(Bytes[0x22_u8, 0x74_u8, 0x65_u8, 0x78_u8, 0x74_u8, 0x5c_u8])
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://eof-string-final-backslash", "root")
    revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
    result = AdamasV2::Lexer.new(revision).lex

    result.status.should eq(AdamasV2::LexStatus::LexicalError)
    result.items.size.should eq(1)
    error = result.items.first.as(AdamasV2::LexError)
    error.diagnostic.code.should eq(AdamasV2::LexDiagnosticCode::UnterminatedString)
    error.span.start_byte.should eq(0_i64)
    error.span.end_byte.should eq(source.bytesize.to_i64)
    error.diagnostic.offending_range.start_byte.should eq(0_i64)
    error.diagnostic.offending_range.end_byte.should eq(1_i64)
    result.reconstruct(revision).should eq(source.to_slice)
  end

  it "keeps an escaped prefix before an embedded NUL in one unterminated-string projection" do
    source = Bytes[0x22_u8, 0x61_u8, 0x5c_u8, 0x6e_u8, 0x00_u8, 0x62_u8, 0x22_u8]
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://escaped-prefix-nul-string", "root")
    revision = AdamasV2::SourceRevision.capture(unit, source)
    result = AdamasV2::Lexer.new(revision).lex

    result.status.should eq(AdamasV2::LexStatus::LexicalError)
    result.items.size.should eq(1)
    error = result.items.first.as(AdamasV2::LexError)
    error.diagnostic.code.should eq(AdamasV2::LexDiagnosticCode::UnterminatedString)
    error.span.start_byte.should eq(0_i64)
    error.span.end_byte.should eq(source.size.to_i64)
    error.diagnostic.offending_range.start_byte.should eq(4_i64)
    error.diagnostic.offending_range.end_byte.should eq(5_i64)
    result.reconstruct(revision).should eq(source)
  end

  it "keeps escaped text before a nested interpolation NUL source-authenticated" do
    source = Bytes[
      0x22_u8, 0x6f_u8, 0x75_u8, 0x74_u8, 0x65_u8, 0x72_u8, 0x20_u8,
      0x23_u8, 0x7b_u8,
      0x22_u8, 0x69_u8, 0x6e_u8, 0x6e_u8, 0x65_u8, 0x72_u8,
      0x5c_u8, 0x6e_u8, 0x00_u8, 0x74_u8, 0x61_u8, 0x69_u8, 0x6c_u8,
      0x22_u8, 0x7d_u8, 0x22_u8,
    ]
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://nested-escaped-prefix-nul-string", "root")
    revision = AdamasV2::SourceRevision.capture(unit, source)
    result = AdamasV2::Lexer.new(revision).lex

    result.status.should eq(AdamasV2::LexStatus::LexicalError)
    result.items.size.should eq(1)
    error = result.items.first.as(AdamasV2::LexError)
    error.diagnostic.code.should eq(AdamasV2::LexDiagnosticCode::UnterminatedString)
    error.span.start_byte.should eq(0_i64)
    error.span.end_byte.should eq(source.size.to_i64)
    error.diagnostic.offending_range.start_byte.should eq(17_i64)
    error.diagnostic.offending_range.end_byte.should eq(18_i64)
    result.reconstruct(revision).should eq(source)
  end

  it "lexes bounded type-annotation colons and argument commas without admitting symbols" do
    {
      "value : Int32" => [
        {"Identifier", "value", 0_i64, 5_i64},
        {"Colon", ":", 6_i64, 7_i64},
        {"Constant", "Int32", 8_i64, 13_i64},
      ],
      "value:Int32" => [
        {"Identifier", "value", 0_i64, 5_i64},
        {"Colon", ":", 5_i64, 6_i64},
        {"Constant", "Int32", 6_i64, 11_i64},
      ],
      "f(1,2)" => [
        {"Identifier", "f", 0_i64, 1_i64},
        {"LeftParen", "(", 1_i64, 2_i64},
        {"IntegerLiteral", "1", 2_i64, 3_i64},
        {"Comma", ",", 3_i64, 4_i64},
        {"IntegerLiteral", "2", 4_i64, 5_i64},
        {"RightParen", ")", 5_i64, 6_i64},
      ],
    }.each do |source, expected|
      unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://function-delimiters", "root")
      revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
      result = AdamasV2::Lexer.new(revision).lex

      result.status.should eq(AdamasV2::LexStatus::Complete)
      result.items.select(AdamasV2::LexToken).map do |token|
        {token.kind.to_s, token.value, token.span.start_byte, token.span.end_byte}
      end.should eq(expected)
      result.reconstruct(revision).should eq(source.to_slice)
    end

    symbol_source = ":foo"
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://function-symbol-guard", "root")
    symbol_revision = AdamasV2::SourceRevision.capture(unit, symbol_source.to_slice)
    symbol_result = AdamasV2::Lexer.new(symbol_revision).lex
    symbol_result.status.should eq(AdamasV2::LexStatus::UnsupportedContext)
    symbol_result.items.first.as(AdamasV2::LexUnsupported).span.start_byte.should eq(0_i64)
    symbol_result.reconstruct(symbol_revision).should eq(symbol_source.to_slice)
  end

  it "classifies admitted comparison operators with exact byte spans" do
    source = "1 < 2 <= 3 > 4 >= 5 == 6 != 7"
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://comparison-tokens", "root")
    revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
    result = AdamasV2::Lexer.new(revision).lex

    result.status.should eq(AdamasV2::LexStatus::Complete)
    comparisons = result.items.select(AdamasV2::LexToken).select do |token|
      token.kind.in?(AdamasV2::LexTokenKind::Less, AdamasV2::LexTokenKind::LessEqual,
        AdamasV2::LexTokenKind::Greater, AdamasV2::LexTokenKind::GreaterEqual,
        AdamasV2::LexTokenKind::EqualEqual, AdamasV2::LexTokenKind::NotEqual)
    end
    comparisons.map do |token|
      {token.kind.to_s, token.value, token.span.start_byte, token.span.end_byte}
    end.should eq([
      {"Less", "<", 2_i64, 3_i64},
      {"LessEqual", "<=", 6_i64, 8_i64},
      {"Greater", ">", 11_i64, 12_i64},
      {"GreaterEqual", ">=", 15_i64, 17_i64},
      {"EqualEqual", "==", 20_i64, 22_i64},
      {"NotEqual", "!=", 25_i64, 27_i64},
    ])
    result.reconstruct(revision).should eq(source.to_slice)
  end

  it "recognizes only the existing comparison tokens in method-name header positions" do
    {
      "==" => AdamasV2::LexTokenKind::EqualEqual,
      "!=" => AdamasV2::LexTokenKind::NotEqual,
      "<"  => AdamasV2::LexTokenKind::Less,
      "<=" => AdamasV2::LexTokenKind::LessEqual,
      ">"  => AdamasV2::LexTokenKind::Greater,
      ">=" => AdamasV2::LexTokenKind::GreaterEqual,
    }.each do |spelling, expected_kind|
      source = "def #{spelling}(other : self) : Bool"
      unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://operator-method-header", "root")
      revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
      result = AdamasV2::Lexer.new(revision).lex

      result.status.should eq(AdamasV2::LexStatus::Complete), spelling
      name = result.items.select(AdamasV2::LexToken).find { |token| token.value == spelling }.not_nil!
      name.kind.should eq(expected_kind)
      name.raw_bytes(revision).should eq(spelling.to_slice)
      result.reconstruct(revision).should eq(source.to_slice)
    end

    expression_colon = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("lexer-spec", "mem://operator-expression-colon", "root"),
      "1 < 2 : Bool".to_slice
    )
    AdamasV2::Lexer.new(expression_colon).lex.status.should eq(AdamasV2::LexStatus::UnsupportedContext)
  end

  it "recognizes the bounded horizontal left-shift token with exact byte spans" do
    source = "a<<b; c\t<<\td; 1 << -2"
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://left-shift-token", "root")
    revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
    result = AdamasV2::Lexer.new(revision).lex

    result.status.should eq(AdamasV2::LexStatus::Complete)
    shifts = result.items.select(AdamasV2::LexToken).select(&.kind.shift_left?)
    shifts.map { |token| {token.value, token.span.start_byte, token.span.end_byte} }.should eq([
      {"<<", 1_i64, 3_i64},
      {"<<", 8_i64, 10_i64},
      {"<<", 16_i64, 18_i64},
    ])
    negative = result.items.select(AdamasV2::LexToken).last(3)
    negative.map { |token| {token.kind.to_s, token.value} }.should eq([
      {"IntegerLiteral", "1"},
      {"ShiftLeft", "<<"},
      {"IntegerLiteral", "-2"},
    ])
    result.reconstruct(revision).should eq(source.to_slice)
  end

  it "recognizes bitwise and right-shift tokens with exact byte spans" do
    source = "a|b ^ c; d>>e"
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://bitwise-shift-tokens", "root")
    revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
    result = AdamasV2::Lexer.new(revision).lex

    result.status.should eq(AdamasV2::LexStatus::Complete)
    operators = result.items.select(AdamasV2::LexToken).select do |token|
      token.kind.in?(AdamasV2::LexTokenKind::Pipe, AdamasV2::LexTokenKind::BitwiseXor, AdamasV2::LexTokenKind::ShiftRight)
    end
    operators.map { |token| {token.kind.to_s, token.value, token.span.start_byte, token.span.end_byte} }.should eq([
      {"Pipe", "|", 1_i64, 2_i64},
      {"BitwiseXor", "^", 4_i64, 5_i64},
      {"ShiftRight", ">>", 10_i64, 12_i64},
    ])
    result.reconstruct(revision).should eq(source.to_slice)
  end

  it "recognizes the admitted compound tokens and keeps longer spellings opaque" do
    ["<=>", "<<=", ">>=", "|=", "^=", "&=", "<<<", ">>>", "<<-", "&+", "&-", "&*", "&**", "+=", "-=", "*=", "/=", "**", "=>", "++", "--"].each do |operator|
      source = "1#{operator}2"
      unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://unsupported-operator", "root")
      revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
      result = AdamasV2::Lexer.new(revision).lex

      if {"+=", "-=", "*=", "/=", "<<=", ">>=", "|=", "^=", "&=", "&+", "&-", "&*"}.includes?(operator)
        result.status.should eq(AdamasV2::LexStatus::Complete)
        token_kind = case operator
                     when "+=" then "PlusAssign"
                     when "-=" then "MinusAssign"
                     when "*=" then "StarAssign"
                     when "&+" then "WrappingPlus"
                     when "&-" then "WrappingMinus"
                     when "&*" then "WrappingStar"
                     else           "CompoundAssign"
                     end
        operator_end = 1_i64 + operator.bytesize.to_i64
        tokens = result.items.map(&.as?(AdamasV2::LexToken)).compact
        tokens.map { |token| {token.kind.to_s, token.value, token.span.start_byte, token.span.end_byte} }.should eq([
          {"IntegerLiteral", "1", 0_i64, 1_i64},
          {token_kind, operator, 1_i64, operator_end},
          {"IntegerLiteral", "2", operator_end, operator_end + 1_i64},
        ])
        result.items.size.should eq(3)
      else
        result.status.should eq(AdamasV2::LexStatus::UnsupportedSyntax)
        tail = result.items.last.as(AdamasV2::LexUnsupported)
        tail.span.start_byte.should eq(1_i64)
        String.new(tail.raw_bytes(revision)).should eq(source.byte_slice(1, source.bytesize - 1))
        result.items.select(AdamasV2::LexToken).map(&.value).should eq(["1"])
      end
      result.reconstruct(revision).should eq(source.to_slice)
    end
  end

  it "recognizes === as one dedicated token with its full source span" do
    source = "left === right"
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://triple-equal-token", "root")
    revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
    result = AdamasV2::Lexer.new(revision).lex

    result.status.should eq(AdamasV2::LexStatus::Complete)
    tokens = result.items.select(AdamasV2::LexToken)
    tokens.map(&.value).should eq(["left", "===", "right"])
    operator = tokens[1]
    operator.kind.to_s.should eq("TripleEqual")
    operator.value.should eq("===")
    operator.span.start_byte.should eq(5_i64)
    operator.span.end_byte.should eq(8_i64)
    String.new(operator.raw_bytes(revision)).should eq("===")
    result.reconstruct(revision).should eq(source.to_slice)
  end

  it "keeps wrapping operators distinct from neighboring ampersand spellings" do
    cases = [
      {"left &- right", [
        {"Identifier", "left", 0_i64, 4_i64},
        {"WrappingMinus", "&-", 5_i64, 7_i64},
        {"Identifier", "right", 8_i64, 13_i64},
      ]},
      {"&-left", [
        {"WrappingMinus", "&-", 0_i64, 2_i64},
        {"Identifier", "left", 2_i64, 6_i64},
      ]},
      {"left &-= right", [
        {"Identifier", "left", 0_i64, 4_i64},
        {"CompoundAssign", "&-=", 5_i64, 8_i64},
        {"Identifier", "right", 9_i64, 14_i64},
      ]},
      {"left &-> right", [
        {"Identifier", "left", 0_i64, 4_i64},
        {"BitwiseAnd", "&", 5_i64, 6_i64},
        {"ProcArrow", "->", 6_i64, 8_i64},
        {"Identifier", "right", 9_i64, 14_i64},
      ]},
      {"left && right", [
        {"Identifier", "left", 0_i64, 4_i64},
        {"And", "&&", 5_i64, 7_i64},
        {"Identifier", "right", 8_i64, 13_i64},
      ]},
      {"left &&= right", [
        {"Identifier", "left", 0_i64, 4_i64},
        {"CompoundAssign", "&&=", 5_i64, 8_i64},
        {"Identifier", "right", 9_i64, 14_i64},
      ]},
      {"left &+ right", [
        {"Identifier", "left", 0_i64, 4_i64},
        {"WrappingPlus", "&+", 5_i64, 7_i64},
        {"Identifier", "right", 8_i64, 13_i64},
      ]},
      {"left &* right", [
        {"Identifier", "left", 0_i64, 4_i64},
        {"WrappingStar", "&*", 5_i64, 7_i64},
        {"Identifier", "right", 8_i64, 13_i64},
      ]},
      {"left &*= right", [
        {"Identifier", "left", 0_i64, 4_i64},
        {"CompoundAssign", "&*=", 5_i64, 8_i64},
        {"Identifier", "right", 9_i64, 14_i64},
      ]},
    ]

    cases.each do |source, expected|
      unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://wrapping-minus-boundary", "root")
      revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
      result = AdamasV2::Lexer.new(revision).lex

      result.status.should eq(AdamasV2::LexStatus::Complete)
      tokens = result.items.map(&.as?(AdamasV2::LexToken)).compact
      tokens.map { |token| {token.kind.to_s, token.value, token.span.start_byte, token.span.end_byte} }.should eq(expected)
      result.reconstruct(revision).should eq(source.to_slice)
    end
  end

  it "classifies the bounded arithmetic token surface with exact byte spans" do
    source = "a=1+2*3;(x)"
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://arithmetic-tokens", "root")
    revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
    result = AdamasV2::Lexer.new(revision).lex

    result.status.to_s.should eq("Complete")
    expected = [
      {"Identifier", "a", 0_i64, 1_i64},
      {"Assign", "=", 1_i64, 2_i64},
      {"IntegerLiteral", "1", 2_i64, 3_i64},
      {"IntegerLiteral", "+2", 3_i64, 5_i64},
      {"Star", "*", 5_i64, 6_i64},
      {"IntegerLiteral", "3", 6_i64, 7_i64},
      {"Semicolon", ";", 7_i64, 8_i64},
      {"LeftParen", "(", 8_i64, 9_i64},
      {"Identifier", "x", 9_i64, 10_i64},
      {"RightParen", ")", 10_i64, 11_i64},
    ]
    tokens = result.items.map(&.as?(AdamasV2::LexToken)).compact
    tokens.map { |token| {token.kind.to_s, token.value, token.span.start_byte, token.span.end_byte} }.should eq(expected)
    result.items.size.should eq(expected.size)
    result.reconstruct(revision).should eq(source.to_slice)
  end

  it "preserves upstream signed-number lexemes and isolated minus operators" do
    source = "-1 +2 - 3 x-4"
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://signed-arithmetic", "root")
    revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
    result = AdamasV2::Lexer.new(revision).lex

    result.status.should eq(AdamasV2::LexStatus::Complete)
    tokens = result.items.select(AdamasV2::LexToken)
    tokens.map { |token| {token.kind.to_s, token.value, token.span.start_byte, token.span.end_byte} }.should eq([
      {"IntegerLiteral", "-1", 0_i64, 2_i64},
      {"IntegerLiteral", "+2", 3_i64, 5_i64},
      {"Minus", "-", 6_i64, 7_i64},
      {"IntegerLiteral", "3", 8_i64, 9_i64},
      {"Identifier", "x", 10_i64, 11_i64},
      {"IntegerLiteral", "-4", 11_i64, 13_i64},
    ])
    result.reconstruct(revision).should eq(source.to_slice)

    leading_zero = AdamasV2::Lexer.new(AdamasV2::SourceRevision.capture(unit, "-01".to_slice)).lex
    leading_zero.status.should eq(AdamasV2::LexStatus::LexicalError)
    error = leading_zero.items.first.as(AdamasV2::LexError)
    error.span.start_byte.should eq(0_i64)
    error.span.end_byte.should eq(3_i64)
    error.diagnostic.offending_range.start_byte.should eq(1_i64)
    error.diagnostic.offending_range.end_byte.should eq(2_i64)

    alternating = AdamasV2::Lexer.new(AdamasV2::SourceRevision.capture(unit, "1+-2".to_slice)).lex
    alternating.status.should eq(AdamasV2::LexStatus::Complete)
    alternating.items.select(AdamasV2::LexToken).map { |token| {token.kind.to_s, token.value} }.should eq([
      {"IntegerLiteral", "1"},
      {"Plus", "+"},
      {"IntegerLiteral", "-2"},
    ])
  end

  it "separates admitted operators from adjacent signed integer operands" do
    signed_values = {
      "x=-1"          => "-1",
      "x=+1"          => "+1",
      "x=-2147483648" => "-2147483648",
      "1*-2"          => "-2",
      "1*+2"          => "+2",
      "1<-2"          => "-2",
      "1<=-2"         => "-2",
      "1==-2"         => "-2",
      "1!=+2"         => "+2",
      "1>=+2"         => "+2",
    }
    {
      "x=-1"          => {"Identifier", "Assign", "IntegerLiteral"},
      "x=+1"          => {"Identifier", "Assign", "IntegerLiteral"},
      "x=-2147483648" => {"Identifier", "Assign", "IntegerLiteral"},
      "1*-2"          => {"IntegerLiteral", "Star", "IntegerLiteral"},
      "1*+2"          => {"IntegerLiteral", "Star", "IntegerLiteral"},
      "1<-2"          => {"IntegerLiteral", "Less", "IntegerLiteral"},
      "1<=-2"         => {"IntegerLiteral", "LessEqual", "IntegerLiteral"},
      "1==-2"         => {"IntegerLiteral", "EqualEqual", "IntegerLiteral"},
      "1!=+2"         => {"IntegerLiteral", "NotEqual", "IntegerLiteral"},
      "1>=+2"         => {"IntegerLiteral", "GreaterEqual", "IntegerLiteral"},
    }.each do |source, kinds|
      unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://operator-signed-operand", "root")
      revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
      result = AdamasV2::Lexer.new(revision).lex

      result.status.should eq(AdamasV2::LexStatus::Complete)
      tokens = result.items.select(AdamasV2::LexToken)
      tokens.map(&.kind.to_s).should eq(kinds.to_a)
      tokens.last.value.should eq(signed_values[source])
      result.reconstruct(revision).should eq(source.to_slice)
      tokens.each { |token| token.span.validate_for!(revision) }
    end
  end

  it "keeps leading-zero coverage separate from Crystal's one-byte diagnostic" do
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://leading-zero-validation", "root")
    revision = AdamasV2::SourceRevision.capture(unit, "012".to_slice)
    arena = AdamasV2::ArenaId.create(revision, "lexer")
    coverage = AdamasV2::RawByteRange.new(revision, 0, 3)
    offending = AdamasV2::RawByteRange.new(revision, 0, 1)
    item = AdamasV2::LexError.new(
      AdamasV2::LexItemId.new(AdamasV2::NodeRef.new(arena, 0)),
      AdamasV2::SourceSpan.new(revision, 0, 3),
      AdamasV2::LexDiagnostic.new(
        AdamasV2::LexDiagnosticCode::LeadingZeroInteger,
        "octal constants should be prefixed with 0o",
        offending
      )
    )
    result = AdamasV2::LexedRevision.new(
      revision,
      AdamasV2::LexStatus::LexicalError,
      arena,
      [item] of AdamasV2::LexItem,
      [coverage],
      AdamasV2::SourceSpan.new(revision, 3, 3)
    )
    result.items.first.raw_bytes(revision).should eq("012".to_slice)
    result.items.first.as(AdamasV2::LexError).diagnostic.offending_range.should eq(offending)

    outside_revision = AdamasV2::SourceRevision.capture(unit, "012x".to_slice)
    outside_arena = AdamasV2::ArenaId.create(outside_revision, "lexer")
    outside_coverage = AdamasV2::RawByteRange.new(outside_revision, 0, 3)
    outside_suffix = AdamasV2::RawByteRange.new(outside_revision, 3, 4)
    out_of_item_error = AdamasV2::LexError.new(
      AdamasV2::LexItemId.new(AdamasV2::NodeRef.new(outside_arena, 0)),
      AdamasV2::SourceSpan.new(outside_revision, 0, 3),
      AdamasV2::LexDiagnostic.new(
        AdamasV2::LexDiagnosticCode::LeadingZeroInteger,
        "octal constants should be prefixed with 0o",
        outside_suffix
      )
    )
    outside_suffix_item = AdamasV2::LexToken.new(
      AdamasV2::LexItemId.new(AdamasV2::NodeRef.new(outside_arena, 1)),
      AdamasV2::SourceSpan.new(outside_revision, 3, 4),
      AdamasV2::LexTokenKind::Identifier,
      "x"
    )
    expect_raises(ArgumentError) do
      AdamasV2::LexedRevision.new(
        outside_revision,
        AdamasV2::LexStatus::LexicalError,
        outside_arena,
        [out_of_item_error, outside_suffix_item] of AdamasV2::LexItem,
        [outside_coverage, outside_suffix],
        AdamasV2::SourceSpan.new(outside_revision, 4, 4)
      )
    end

    foreign_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("lexer-spec", "mem://foreign-leading-zero", "root"),
      "0".to_slice
    )
    foreign_range = AdamasV2::RawByteRange.new(foreign_revision, 0, 1)
    foreign_error = AdamasV2::LexError.new(
      AdamasV2::LexItemId.new(AdamasV2::NodeRef.new(arena, 0)),
      AdamasV2::SourceSpan.new(revision, 0, 3),
      AdamasV2::LexDiagnostic.new(
        AdamasV2::LexDiagnosticCode::LeadingZeroInteger,
        "octal constants should be prefixed with 0o",
        foreign_range
      )
    )
    expect_raises(ArgumentError) do
      AdamasV2::LexedRevision.new(
        revision,
        AdamasV2::LexStatus::LexicalError,
        arena,
        [foreign_error] of AdamasV2::LexItem,
        [coverage],
        AdamasV2::SourceSpan.new(revision, 3, 3)
      )
    end

    nonzero_revision = AdamasV2::SourceRevision.capture(unit, "12".to_slice)
    nonzero_arena = AdamasV2::ArenaId.create(nonzero_revision, "lexer")
    nonzero_coverage = AdamasV2::RawByteRange.new(nonzero_revision, 0, 2)
    nonzero_error = AdamasV2::LexError.new(
      AdamasV2::LexItemId.new(AdamasV2::NodeRef.new(nonzero_arena, 0)),
      AdamasV2::SourceSpan.new(nonzero_revision, 0, 2),
      AdamasV2::LexDiagnostic.new(
        AdamasV2::LexDiagnosticCode::LeadingZeroInteger,
        "octal constants should be prefixed with 0o",
        AdamasV2::RawByteRange.new(nonzero_revision, 0, 1)
      )
    )
    expect_raises(ArgumentError) do
      AdamasV2::LexedRevision.new(
        nonzero_revision,
        AdamasV2::LexStatus::LexicalError,
        nonzero_arena,
        [nonzero_error] of AdamasV2::LexItem,
        [nonzero_coverage],
        AdamasV2::SourceSpan.new(nonzero_revision, 2, 2)
      )
    end

    expect_raises(ArgumentError) do
      AdamasV2::LexedRevision.new(
        revision,
        AdamasV2::LexStatus::Complete,
        arena,
        [item] of AdamasV2::LexItem,
        [coverage],
        AdamasV2::SourceSpan.new(revision, 3, 3)
      )
    end
  end

  it "reports a leading-zero error before excluded numeric suffixes" do
    [
      {"01.0", "01"},
      {"01e2", "01"},
      {"01_0", "01"},
      {"01u32", "01"},
      {"01a", "01"},
      {"00x", "00"},
      {"09.1", "09"},
      {"012 + 3", "012"},
    ].each do |source, digits|
      unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://leading-zero-precedence", "root")
      revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
      result = AdamasV2::Lexer.new(revision).lex

      result.status.should eq(AdamasV2::LexStatus::LexicalError)
      error = result.items.select(AdamasV2::LexError).first
      error.raw_bytes(revision).should eq(digits.to_slice)
      error.span.start_byte.should eq(0)
      error.span.end_byte.should eq(digits.bytesize)
      error.diagnostic.offending_range.start_byte.should eq(0)
      error.diagnostic.offending_range.end_byte.should eq(1)
      result.reconstruct(revision).should eq(source.to_slice)
    end
  end

  it "keeps hexadecimal UInt8 literals bounded and 128-bit values beyond 64 bits opaque" do
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://hex-u8-boundary", "root")
    {"0x00_u8" => 0_i64, "0x80_u8" => 128_i64, "0xc0_u8" => 192_i64, "0xff_u8" => 255_i64, "0x000000000000000000ff_u8" => 255_i64}.each do |source, _expected|
      revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
      result = AdamasV2::Lexer.new(revision).lex

      result.status.should eq(AdamasV2::LexStatus::Complete)
      result.items.size.should eq(1)
      token = result.items.first.as(AdamasV2::LexToken)
      token.kind.should eq(AdamasV2::LexTokenKind::IntegerLiteral)
      token.value.should eq(source)
      token.raw_bytes(revision).should eq(source.to_slice)
      result.reconstruct(revision).should eq(source.to_slice)
    end

    ["0xff_u16", "0xff_u128", "0xff_i128", "0xf_f_u8"].each do |source|
      revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
      result = AdamasV2::Lexer.new(revision).lex

      result.status.should eq(AdamasV2::LexStatus::Complete)
      result.items.size.should eq(1)
      result.items.first.as(AdamasV2::LexToken).value.should eq(source)
      result.reconstruct(revision).should eq(source.to_slice)
    end

    ["0x10000000000000000_u128", "0x8000000000000000_i128"].each do |source|
      revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
      result = AdamasV2::Lexer.new(revision).lex

      result.status.should eq(AdamasV2::LexStatus::UnsupportedSyntax)
      result.items.last.as(AdamasV2::LexUnsupported).raw_bytes(revision).should eq(source.to_slice)
      result.reconstruct(revision).should eq(source.to_slice)
    end

    {"0x0_u9" => {3_i64, 6_i64}, "0x100_u8" => {0_i64, 8_i64}, "0x10000000000000000_u8" => {0_i64, 22_i64}}.each do |source, offending_range|
      revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
      result = AdamasV2::Lexer.new(revision).lex

      result.status.should eq(AdamasV2::LexStatus::LexicalError)
      error = result.items.last.as(AdamasV2::LexError)
      error.diagnostic.offending_range.start_byte.should eq(offending_range[0])
      error.diagnostic.offending_range.end_byte.should eq(offending_range[1])
      result.reconstruct(revision).should eq(source.to_slice)
    end

    missing_digits = "0x"
    revision = AdamasV2::SourceRevision.capture(unit, missing_digits.to_slice)
    result = AdamasV2::Lexer.new(revision).lex
    result.status.should eq(AdamasV2::LexStatus::LexicalError)
    malformed = result.items.last.as(AdamasV2::LexError)
    malformed.diagnostic.code.should eq(AdamasV2::LexDiagnosticCode::MalformedInteger)
    malformed.diagnostic.offending_range.start_byte.should eq(0_i64)
    malformed.diagnostic.offending_range.end_byte.should eq(2_i64)
    result.reconstruct(revision).should eq(missing_digits.to_slice)

    ["0xff", "0xff_u16", "0x10000000000000000_u128", "0xff_i32", "0xff_i128", "0xf_f_u8", "0x0_u9", "0x100_u8", "0x10000000000000000_u8", "0x"].each do |source|
      revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
      result = AdamasV2::Lexer.new(revision).lex
      ledger = result.raw_ledger

      ledger.first.start_byte.should eq(0_i64)
      ledger.last.end_byte.should eq(revision.byte_size)
      ledger.each_with_index do |range, index|
        ledger[index - 1].end_byte.should eq(range.start_byte) if index > 0
      end
      result.reconstruct(revision).should eq(revision.bytes)
    end
  end

  it "matches hand-authored token/trivia classifications and byte ranges" do
    fixtures = JSON.parse(File.read("spec/frontend/fixtures/lexer_slice.json"))["cases"].as_a
    fixtures.each do |fixture|
      revision = lexer_fixture_revision(fixture)
      result = AdamasV2::Lexer.new(revision).lex
      fields = fixture.as_h

      result.status.to_s.should eq(fields["status"].as_s)
      eof_start, eof_end = fixture_range(fields["eof"])
      result.eof.start_byte.should eq(eof_start)
      result.eof.end_byte.should eq(eof_end)

      expected_items = fields["items"].as_a
      items = result.items
      items.size.should eq(expected_items.size)
      items.each_with_index do |item, index|
        expected = expected_items[index].as_h
        start_byte, end_byte = fixture_range(expected["range"])
        item.span.start_byte.should eq(start_byte)
        item.span.end_byte.should eq(end_byte)
        String.new(item.raw_bytes(revision)).should eq(expected["text"].as_s)

        case expected["kind"].as_s
        when "token"
          token = item.as(AdamasV2::LexToken)
          token.kind.to_s.should eq(expected["token"].as_s)
          token.value.should eq(expected["text"].as_s)
        when "trivia"
          trivia = item.as(AdamasV2::LexTrivia)
          trivia.kind.to_s.should eq(expected["trivia"].as_s)
        when "unsupported"
          unsupported = item.as(AdamasV2::LexUnsupported)
          unsupported.kind.to_s.should eq(expected["unsupported"].as_s)
        when "error"
          error = item.as(AdamasV2::LexError)
          error.diagnostic.code.to_s.should eq(expected["code"].as_s)
          error.diagnostic.message.should eq(expected["message"].as_s)
          if offending = expected["offending_range"]?
            error.diagnostic.offending_range.start_byte.should eq(fixture_range(offending)[0])
            error.diagnostic.offending_range.end_byte.should eq(fixture_range(offending)[1])
          end
        else
          fail "unknown fixture item kind: #{expected["kind"].as_s}"
        end
      end

      ledger = result.raw_ledger
      if invalid = fields["covered_raw_range"]?
        result.arena_id.should be_nil
        result.invalid_encoding.should_not be_nil
        result.invalid_encoding.not_nil!.covered_raw_range.start_byte.should eq(fixture_range(invalid)[0])
        result.invalid_encoding.not_nil!.covered_raw_range.end_byte.should eq(fixture_range(invalid)[1])
        offending = fixture_range(fields["offending_range"])
        result.invalid_encoding.not_nil!.diagnostic.offending_range.start_byte.should eq(offending[0])
        result.invalid_encoding.not_nil!.diagnostic.offending_range.end_byte.should eq(offending[1])
        result.eof.should be_a(AdamasV2::RawByteRange)
      else
        result.arena_id.should_not be_nil
        result.invalid_encoding.should be_nil
        result.eof.should be_a(AdamasV2::SourceSpan)
        items.each do |item|
          result.resolve(item.id).id.node_ref.should eq(item.id.node_ref)
        end
      end

      expected_ranges = expected_items.map do |expected|
        fixture_range(expected.as_h["range"])
      end
      if fields["covered_raw_range"]?
        expected_ranges = [fixture_range(fields["covered_raw_range"])]
      end
      ledger.map { |range| {range.start_byte, range.end_byte} }.should eq(expected_ranges)

      reconstructed = IO::Memory.new
      ledger.each { |range| reconstructed.write(range.raw_bytes(revision)) }
      reconstructed.to_slice.should eq(revision.bytes)
      result.reconstruct(revision).should eq(revision.bytes)
    end
  end

  it "rejects handles from another lexer arena over the same revision" do
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://same-revision", "root")
    revision = AdamasV2::SourceRevision.capture(unit, "name".to_slice)
    first = AdamasV2::Lexer.new(revision).lex
    second = AdamasV2::Lexer.new(revision).lex
    reference = first.items.first.id

    expect_raises(AdamasV2::NodeRef::OwnerMismatchError) { second.resolve(reference) }
  end

  it "rejects public results whose arena or item slot does not match the source" do
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://constructor-guards", "root")
    revision = AdamasV2::SourceRevision.capture(unit, "ab".to_slice)
    foreign_revision = AdamasV2::SourceRevision.capture(unit, "ab".to_slice)
    eof = AdamasV2::SourceSpan.new(revision, 2, 2)

    foreign_arena = AdamasV2::ArenaId.create(foreign_revision, "lexer")
    foreign_token = AdamasV2::LexToken.new(
      AdamasV2::LexItemId.new(AdamasV2::NodeRef.new(foreign_arena, 0)),
      AdamasV2::SourceSpan.new(revision, 0, 1),
      AdamasV2::LexTokenKind::Identifier,
      "a"
    )
    expect_raises(ArgumentError) do
      AdamasV2::LexedRevision.new(
        revision,
        AdamasV2::LexStatus::Complete,
        foreign_arena,
        [foreign_token] of AdamasV2::LexItem,
        [AdamasV2::RawByteRange.new(revision, 0, 1)],
        eof
      )
    end

    arena = AdamasV2::ArenaId.create(revision, "lexer")
    first = AdamasV2::LexToken.new(
      AdamasV2::LexItemId.new(AdamasV2::NodeRef.new(arena, 0)),
      AdamasV2::SourceSpan.new(revision, 0, 1),
      AdamasV2::LexTokenKind::Identifier,
      "a"
    )
    second = AdamasV2::LexToken.new(
      AdamasV2::LexItemId.new(AdamasV2::NodeRef.new(arena, 0)),
      AdamasV2::SourceSpan.new(revision, 1, 2),
      AdamasV2::LexTokenKind::Identifier,
      "b"
    )
    expect_raises(ArgumentError) do
      AdamasV2::LexedRevision.new(
        revision,
        AdamasV2::LexStatus::Complete,
        arena,
        [first, second] of AdamasV2::LexItem,
        [AdamasV2::RawByteRange.new(revision, 0, 1), AdamasV2::RawByteRange.new(revision, 1, 2)],
        eof
      )
    end
  end

  it "rejects forged invalid-suffix diagnostics over valid hexadecimal integer families" do
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://forged-integer-suffix", "root")
    ["0xff_u8", "0xff_u16", "0xff_u32", "0xff_u64", "0xff_u128", "0x10000000000000000_u128"].each do |source|
      revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
      normal = AdamasV2::Lexer.new(revision).lex
      if source.starts_with?("0xff")
        normal.status.should eq(AdamasV2::LexStatus::Complete)
      else
        normal.status.should eq(AdamasV2::LexStatus::UnsupportedSyntax)
      end

      arena = AdamasV2::ArenaId.create(revision, "lexer")
      span = AdamasV2::SourceSpan.new(revision, 0, source.bytesize.to_i64)
      suffix_start = source.index('_').not_nil!.to_i64
      error = AdamasV2::LexError.new(
        AdamasV2::LexItemId.new(AdamasV2::NodeRef.new(arena, 0)),
        span,
        AdamasV2::LexDiagnostic.new(
          AdamasV2::LexDiagnosticCode::InvalidIntegerSuffix,
          "invalid unsigned integer suffix",
          AdamasV2::RawByteRange.new(revision, suffix_start, source.bytesize.to_i64)
        )
      )

      expect_raises(ArgumentError) do
        AdamasV2::LexedRevision.new(
          revision,
          AdamasV2::LexStatus::LexicalError,
          arena,
          [error] of AdamasV2::LexItem,
          [AdamasV2::RawByteRange.new(revision, 0, source.bytesize.to_i64)],
          AdamasV2::SourceSpan.new(revision, source.bytesize.to_i64, source.bytesize.to_i64)
        )
      end
    end

    malformed_revision = AdamasV2::SourceRevision.capture(unit, "0xff_u9".to_slice)
    malformed = AdamasV2::Lexer.new(malformed_revision).lex
    malformed.status.should eq(AdamasV2::LexStatus::LexicalError)
    malformed.items.last.as(AdamasV2::LexError).diagnostic.code.should eq(AdamasV2::LexDiagnosticCode::InvalidIntegerSuffix)
  end

  it "rejects raw ranges and reconstructions from a different source revision" do
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://foreign-revision", "root")
    revision = AdamasV2::SourceRevision.capture(unit, "name".to_slice)
    other_revision = AdamasV2::SourceRevision.capture(unit, "name".to_slice)
    result = AdamasV2::Lexer.new(revision).lex
    range = AdamasV2::RawByteRange.new(revision, 0, 4)

    expect_raises(ArgumentError) { range.raw_bytes(other_revision) }
    expect_raises(ArgumentError) { result.reconstruct(other_revision) }
    range.hash.should eq(AdamasV2::RawByteRange.new(revision, 0, 4).hash)

    empty_revision = AdamasV2::SourceRevision.capture(unit, Bytes.empty)
    other_empty_revision = AdamasV2::SourceRevision.capture(unit, Bytes.empty)
    empty_result = AdamasV2::Lexer.new(empty_revision).lex
    empty_result.reconstruct(empty_revision).should be_empty
    expect_raises(ArgumentError) { empty_result.reconstruct(other_empty_revision) }
  end

  it "returns immutable snapshots and copied containers" do
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://snapshots", "root")
    revision = AdamasV2::SourceRevision.capture(unit, "name".to_slice)
    result = AdamasV2::Lexer.new(revision).lex
    old_items = result.items
    old_ledger = result.raw_ledger
    old_reference = old_items.first.id

    AdamasV2::Lexer.new(revision).lex
    old_items.size.should eq(1)
    old_ledger.size.should eq(1)
    old_items.clear
    old_ledger.clear
    result.items.size.should eq(1)
    result.raw_ledger.size.should eq(1)
    result.resolve(old_reference).as(AdamasV2::LexToken).value.should eq("name")
  end

  it "tracks malformed bytes without inventing valid-prefix spans" do
    unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://invalid", "root")
    revision = AdamasV2::SourceRevision.capture(unit, Bytes[0x61, 0xff, 0x62])
    result = AdamasV2::Lexer.new(revision).lex

    result.status.should eq(AdamasV2::LexStatus::InvalidEncoding)
    result.items.should be_empty
    result.arena_id.should be_nil
    expect_raises(ArgumentError) { AdamasV2::SourceSpan.new(revision, 0, 1) }
    expect_raises(ArgumentError) { AdamasV2::ArenaId.create(revision, "lex") }
  end

  it "locates the malformed UTF-8 sequence without including a following valid byte" do
    malformed_sequences = [
      {Bytes[0xc2, 0x41], 1_i64, 2_i64},
      {Bytes[0xc2], 1_i64, 2_i64},
      {Bytes[0xe2, 0x41], 1_i64, 2_i64},
      {Bytes[0xe2, 0x82, 0x41], 1_i64, 3_i64},
      {Bytes[0xf0, 0x90, 0x80, 0x41], 1_i64, 4_i64},
      {Bytes[0xe0, 0x80, 0x80], 1_i64, 3_i64},
      {Bytes[0xed, 0xa0, 0x80], 1_i64, 3_i64},
      {Bytes[0xf4, 0x90, 0x80, 0x80], 1_i64, 3_i64},
      {Bytes[0xf0, 0x90], 1_i64, 3_i64},
    ]

    malformed_sequences.each_with_index do |(invalid_bytes, offending_start, offending_end), index|
      bytes = Bytes.new(invalid_bytes.size + 1)
      bytes[0] = 0x61_u8
      invalid_bytes.each_with_index { |byte, offset| bytes[offset + 1] = byte }
      unit = AdamasV2::SourceUnitKey.new("lexer-spec", "mem://invalid-sequence-#{index}", "root")
      revision = AdamasV2::SourceRevision.capture(unit, bytes)
      result = AdamasV2::Lexer.new(revision).lex

      result.status.should eq(AdamasV2::LexStatus::InvalidEncoding)
      result.items.should be_empty
      result.arena_id.should be_nil
      invalid = result.invalid_encoding.not_nil!
      invalid.covered_raw_range.start_byte.should eq(0)
      invalid.covered_raw_range.end_byte.should eq(bytes.size)
      invalid.diagnostic.offending_range.start_byte.should eq(offending_start)
      invalid.diagnostic.offending_range.end_byte.should eq(offending_end)
    end
  end
end
