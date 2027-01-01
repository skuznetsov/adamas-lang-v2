require "../spec_helper"

private def source_span_lex(source : String) : {AdamasV2::SourceRevision, AdamasV2::LexedRevision}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("source-span-lexer", "mem://source-span/lexer", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Lexer.new(revision).lex}
end

describe "SourceSpan lexer boundaries" do
  it "preserves UTF-8 trivia offsets and source-exact admitted u8 spelling" do
    source = "# π\n0xff_u8"
    revision, lexed = source_span_lex(source)

    lexed.status.should eq(AdamasV2::LexStatus::Complete)
    tokens = lexed.items.select(AdamasV2::LexToken)
    tokens.size.should eq(1)
    token = tokens.first
    token.kind.should eq(AdamasV2::LexTokenKind::IntegerLiteral)
    token.value.should eq("0xff_u8")
    token.span.start_byte.should eq(5_i64)
    token.span.end_byte.should eq(12_i64)
    token.raw_bytes(revision).should eq("0xff_u8".to_slice)
    lexed.raw_ledger.map { |entry| {entry.start_byte, entry.end_byte} }.should eq([
      {0_i64, 4_i64},
      {4_i64, 5_i64},
      {5_i64, 12_i64},
    ])
    lexed.reconstruct(revision).should eq(source.to_slice)
  end

  it "keeps 128-bit values beyond 64 bits and an uppercase prefix unsupported" do
    ["0x10000000000000000_u128", "0x8000000000000000_i128", "0XFF_u8"].each do |source|
      revision, lexed = source_span_lex(source)
      lexed.status.should eq(AdamasV2::LexStatus::UnsupportedSyntax)
      lexed.items.size.should eq(1)
      suffix = lexed.items.first.as(AdamasV2::LexUnsupported)
      suffix.span.start_byte.should eq(0_i64)
      suffix.span.end_byte.should eq(source.bytesize.to_i64)
      lexed.reconstruct(revision).should eq(source.to_slice)
    end
  end

  it "preserves exact decimal UInt64 spellings, byte spans, and lossless ledger coverage" do
    {
      {"0_u64", 0_u64},
      {"1_u64", 1_u64},
      {"1_000_u64", 1000_u64},
      {"9_223_372_036_854_775_808_u64", 9_223_372_036_854_775_808_u64},
      {"18_446_744_073_709_551_615_u64", 18_446_744_073_709_551_615_u64},
    }.each do |source, expected_value|
      revision, lexed = source_span_lex(source)
      lexed.status.should eq(AdamasV2::LexStatus::Complete)
      token = lexed.items.first.as(AdamasV2::LexToken)
      token.kind.should eq(AdamasV2::LexTokenKind::IntegerLiteral)
      token.value.should eq(source)
      token.span.start_byte.should eq(0_i64)
      token.span.end_byte.should eq(source.bytesize.to_i64)
      token.raw_bytes(revision).should eq(source.to_slice)
      lexed.raw_ledger.map { |range| {range.start_byte, range.end_byte} }.should eq([{0_i64, source.bytesize.to_i64}])
      lexed.reconstruct(revision).should eq(source.to_slice)
      AdamasV2::DecimalUInt64Literal.decode(token.value).should eq(expected_value)
    end
  end

  it "rejects malformed decimal UInt64 spellings and range overflow without losing source bytes" do
    {
      {"01_u64", AdamasV2::LexDiagnosticCode::MalformedDecimalUInt64},
      {"0_0_u64", AdamasV2::LexDiagnosticCode::MalformedDecimalUInt64},
      {"1__0_u64", AdamasV2::LexDiagnosticCode::MalformedDecimalUInt64},
      {"1__u64", AdamasV2::LexDiagnosticCode::MalformedDecimalUInt64},
      {"18_446_744_073_709_551_616_u64", AdamasV2::LexDiagnosticCode::DecimalUInt64OutOfRange},
    }.each do |source, expected_code|
      revision, lexed = source_span_lex(source)
      lexed.status.should eq(AdamasV2::LexStatus::LexicalError)
      error = lexed.items.first.as(AdamasV2::LexError)
      error.diagnostic.code.should eq(expected_code)
      error.span.start_byte.should eq(0_i64)
      error.span.end_byte.should eq(source.bytesize.to_i64)
      error.diagnostic.offending_range.start_byte.should eq(0_i64)
      error.diagnostic.offending_range.end_byte.should eq(source.bytesize.to_i64)
      lexed.raw_ledger.map { |range| {range.start_byte, range.end_byte} }.should eq([{0_i64, source.bytesize.to_i64}])
      lexed.reconstruct(revision).should eq(source.to_slice)
    end
  end

  it "rejects forged decimal UInt64 lexical diagnostics by code, range, and raw spelling" do
    {
      {"1_u64", AdamasV2::LexDiagnosticCode::MalformedDecimalUInt64, 0_i64},
      {"1_u64", AdamasV2::LexDiagnosticCode::DecimalUInt64OutOfRange, 0_i64},
      {"1__0_u64", AdamasV2::LexDiagnosticCode::MalformedDecimalUInt64, 1_i64},
      {"0x1_u64", AdamasV2::LexDiagnosticCode::MalformedDecimalUInt64, 0_i64},
      {"18_446_744_073_709_551_616_u64", AdamasV2::LexDiagnosticCode::MalformedDecimalUInt64, 0_i64},
    }.each do |source, code, range_start|
      revision = AdamasV2::SourceRevision.capture(
        AdamasV2::SourceUnitKey.new("forged-u64-lex-error", "mem://source-span/forged-u64", "root"),
        source.to_slice
      )
      arena = AdamasV2::ArenaId.create(revision, "forged-lexer")
      span = AdamasV2::SourceSpan.new(revision, 0_i64, source.bytesize.to_i64)
      range = AdamasV2::RawByteRange.new(revision, range_start, source.bytesize.to_i64)
      item = AdamasV2::LexError.new(
        AdamasV2::LexItemId.new(AdamasV2::NodeRef.new(arena, 0_i64)),
        span,
        AdamasV2::LexDiagnostic.new(code, "forged", range)
      )
      expect_raises(ArgumentError) do
        AdamasV2::LexedRevision.new(
          revision,
          AdamasV2::LexStatus::LexicalError,
          arena,
          [item] of AdamasV2::LexItem,
          [AdamasV2::RawByteRange.new(revision, 0_i64, source.bytesize.to_i64)],
          AdamasV2::SourceSpan.new(revision, source.bytesize.to_i64, source.bytesize.to_i64)
        )
      end
    end
  end

  it "scans class-variable identifiers with the general identifier byte rules" do
    source = "@@name @@_hidden @@Lock @@名7 @field"
    revision, lexed = source_span_lex(source)

    lexed.status.should eq(AdamasV2::LexStatus::Complete)
    tokens = lexed.items.select(AdamasV2::LexToken)
    tokens.map(&.kind).should eq([
      AdamasV2::LexTokenKind::ClassVariable,
      AdamasV2::LexTokenKind::ClassVariable,
      AdamasV2::LexTokenKind::ClassVariable,
      AdamasV2::LexTokenKind::ClassVariable,
      AdamasV2::LexTokenKind::InstanceVariable,
    ])
    tokens.map(&.value).should eq(["@@name", "@@_hidden", "@@Lock", "@@名7", "@field"])
    tokens.each do |token|
      token.raw_bytes(revision).should eq(token.value.to_slice)
    end

    cursor = 0_i64
    lexed.raw_ledger.each do |entry|
      entry.start_byte.should eq(cursor)
      entry.end_byte.should be >= entry.start_byte
      cursor = entry.end_byte
    end
    cursor.should eq(revision.byte_size)
    lexed.reconstruct(revision).should eq(source.to_slice)
  end

  it "reports malformed class-variable starts at exact byte ranges without losing raw bytes" do
    {"@@" => {0_i64, 2_i64}, "@@9bad" => {2_i64, 3_i64}}.each do |source, expected_range|
      revision, lexed = source_span_lex(source)
      lexed.status.should eq(AdamasV2::LexStatus::LexicalError)
      error = lexed.items.first.as(AdamasV2::LexError)
      error.diagnostic.code.should eq(AdamasV2::LexDiagnosticCode::MalformedClassVariable)
      error.diagnostic.offending_range.start_byte.should eq(expected_range[0])
      error.diagnostic.offending_range.end_byte.should eq(expected_range[1])
      lexed.raw_ledger.map { |entry| {entry.start_byte, entry.end_byte} }.should eq([{0_i64, source.bytesize.to_i64}])
      lexed.eof.as(AdamasV2::SourceSpan).start_byte.should eq(source.bytesize.to_i64)
      lexed.eof.as(AdamasV2::SourceSpan).end_byte.should eq(source.bytesize.to_i64)
      lexed.reconstruct(revision).should eq(source.to_slice)
    end
  end

  it "tokenizes only the three admitted ClassVariable compound operators with complete byte coverage" do
    source = "@@x += 1\n@@y -= 2\n@@z *= 3"
    revision, lexed = source_span_lex(source)

    lexed.status.should eq(AdamasV2::LexStatus::Complete)
    tokens = lexed.items.select(AdamasV2::LexToken)
    tokens.map(&.kind).should eq([
      AdamasV2::LexTokenKind::ClassVariable,
      AdamasV2::LexTokenKind::PlusAssign,
      AdamasV2::LexTokenKind::IntegerLiteral,
      AdamasV2::LexTokenKind::ClassVariable,
      AdamasV2::LexTokenKind::MinusAssign,
      AdamasV2::LexTokenKind::IntegerLiteral,
      AdamasV2::LexTokenKind::ClassVariable,
      AdamasV2::LexTokenKind::StarAssign,
      AdamasV2::LexTokenKind::IntegerLiteral,
    ])
    tokens.map(&.value).should eq(["@@x", "+=", "1", "@@y", "-=", "2", "@@z", "*=", "3"])

    cursor = 0_i64
    lexed.raw_ledger.each do |entry|
      entry.start_byte.should eq(cursor)
      entry.end_byte.should be >= entry.start_byte
      cursor = entry.end_byte
    end
    cursor.should eq(revision.byte_size)
    lexed.reconstruct(revision).should eq(source.to_slice)
  end

  it "tokenizes exact local compound spellings and preserves byte spans and raw reconstruction" do
    source = "local+=1\nminus -= 2\nstar*=3"
    revision, lexed = source_span_lex(source)

    lexed.status.should eq(AdamasV2::LexStatus::Complete)
    tokens = lexed.items.select(AdamasV2::LexToken)
    operators = tokens.select do |token|
      token.kind.in?(AdamasV2::LexTokenKind::PlusAssign, AdamasV2::LexTokenKind::MinusAssign, AdamasV2::LexTokenKind::StarAssign)
    end
    operators.map(&.kind).should eq([
      AdamasV2::LexTokenKind::PlusAssign,
      AdamasV2::LexTokenKind::MinusAssign,
      AdamasV2::LexTokenKind::StarAssign,
    ])
    operators.map(&.value).should eq(["+=", "-=", "*="])
    expected_spans = [{5_i64, 7_i64}, {15_i64, 17_i64}, {24_i64, 26_i64}]
    operators.each_with_index do |token, index|
      expected_span = expected_spans[index]
      token.span.start_byte.should eq(expected_span[0])
      token.span.end_byte.should eq(expected_span[1])
      token.raw_bytes(revision).should eq(token.value.to_slice)
    end

    cursor = 0_i64
    lexed.raw_ledger.each do |entry|
      entry.start_byte.should eq(cursor)
      entry.end_byte.should be >= entry.start_byte
      cursor = entry.end_byte
    end
    cursor.should eq(revision.byte_size)
    lexed.reconstruct(revision).should eq(source.to_slice)
  end

  it "records compound tokens losslessly without deciding assignment grammar" do
    [
      {"@value -= 1", "-=", AdamasV2::LexTokenKind::MinusAssign},
      {"1 *= 2", "*=", AdamasV2::LexTokenKind::StarAssign},
      {"local\n+= 1", "+=", AdamasV2::LexTokenKind::PlusAssign},
    ].each do |source, spelling, kind|
      revision, lexed = source_span_lex(source)
      lexed.status.should eq(AdamasV2::LexStatus::Complete), source
      token = lexed.items.compact_map(&.as?(AdamasV2::LexToken)).find { |item| item.kind == kind }.not_nil!
      token.value.should eq(spelling)
      token.span.start_byte.should eq(source.index(spelling).not_nil!.to_i64)
      token.span.end_byte.should eq(token.span.start_byte + spelling.bytesize)
      String.new(token.raw_bytes(revision)).should eq(spelling)
      lexed.raw_ledger.last.end_byte.should eq(revision.byte_size)
      lexed.reconstruct(revision).should eq(source.to_slice)
    end
  end

  it "tokenizes slash assignment losslessly while preserving exact operator coverage" do
    source = "local /= 2"
    revision, lexed = source_span_lex(source)

    lexed.status.should eq(AdamasV2::LexStatus::Complete)
    tokens = lexed.items.select(AdamasV2::LexToken)
    tokens.map { |token| {token.kind.to_s, token.value, token.span.start_byte, token.span.end_byte} }.should eq([
      {"Identifier", "local", 0_i64, 5_i64},
      {"CompoundAssign", "/=", 6_i64, 8_i64},
      {"IntegerLiteral", "2", 9_i64, 10_i64},
    ])
    lexed.raw_ledger.last.end_byte.should eq(revision.byte_size)
    lexed.reconstruct(revision).should eq(source.to_slice)
  end

  it "recognizes exact logical And without consuming deferred compound or malformed neighbors" do
    source = "true && false"
    revision, lexed = source_span_lex(source)
    lexed.status.should eq(AdamasV2::LexStatus::Complete)
    tokens = lexed.items.select(AdamasV2::LexToken)
    tokens.map(&.kind).should eq([
      AdamasV2::LexTokenKind::Keyword,
      AdamasV2::LexTokenKind::And,
      AdamasV2::LexTokenKind::Keyword,
    ])
    and_token = tokens[1]
    and_token.value.should eq("&&")
    and_token.span.start_byte.should eq(5_i64)
    and_token.span.end_byte.should eq(7_i64)
    and_token.raw_bytes(revision).should eq("&&".to_slice)
    lexed.raw_ledger.map { |entry| {entry.start_byte, entry.end_byte} }.should eq([
      {0_i64, 4_i64}, {4_i64, 5_i64}, {5_i64, 7_i64}, {7_i64, 8_i64}, {8_i64, 13_i64},
    ])
    lexed.reconstruct(revision).should eq(source.to_slice)

    assignment_source = "true &&= false"
    assignment_revision, assignment_lexed = source_span_lex(assignment_source)
    assignment_lexed.status.should eq(AdamasV2::LexStatus::Complete)
    assignment_tokens = assignment_lexed.items.select(AdamasV2::LexToken)
    assignment_tokens.map { |token| {token.kind.to_s, token.value, token.span.start_byte, token.span.end_byte} }.should eq([
      {"Keyword", "true", 0_i64, 4_i64},
      {"CompoundAssign", "&&=", 5_i64, 8_i64},
      {"Keyword", "false", 9_i64, 14_i64},
    ])
    assignment_lexed.reconstruct(assignment_revision).should eq(assignment_source.to_slice)
    assignment_lexed.raw_ledger.last.end_byte.should eq(assignment_revision.byte_size)

    malformed_source = "true &&& false"
    malformed_revision, malformed_lexed = source_span_lex(malformed_source)
    malformed_lexed.status.should eq(AdamasV2::LexStatus::Complete)
    malformed_tokens = malformed_lexed.items.select(AdamasV2::LexToken)
    malformed_tokens.map(&.kind).should eq([
      AdamasV2::LexTokenKind::Keyword,
      AdamasV2::LexTokenKind::And,
      AdamasV2::LexTokenKind::BitwiseAnd,
      AdamasV2::LexTokenKind::Keyword,
    ])
    malformed_lexed.reconstruct(malformed_revision).should eq(malformed_source.to_slice)
    malformed_lexed.raw_ledger.last.end_byte.should eq(malformed_revision.byte_size)
  end

  it "keeps range operators source-exact and ignores matching bytes in comments and strings" do
    source = "1 .. 2; 3...4 # .. ...\n\"... ..\""
    revision, lexed = source_span_lex(source)

    lexed.status.should eq(AdamasV2::LexStatus::Complete)
    ranges = lexed.items.select(AdamasV2::LexToken).select do |token|
      token.kind.in?(
        AdamasV2::LexTokenKind::InclusiveRangeDelimiter,
        AdamasV2::LexTokenKind::ExclusiveRangeDelimiter
      )
    end
    ranges.map(&.kind).should eq([
      AdamasV2::LexTokenKind::InclusiveRangeDelimiter,
      AdamasV2::LexTokenKind::ExclusiveRangeDelimiter,
    ])
    ranges.map(&.value).should eq(["..", "..."])
    ranges.each_with_index do |token, index|
      expected_span = [{2_i64, 4_i64}, {9_i64, 12_i64}][index]
      {token.span.start_byte, token.span.end_byte}.should eq(expected_span)
      token.raw_bytes(revision).should eq(token.value.to_slice)
      source.byte_slice(token.span.start_byte.to_i32, (token.span.end_byte - token.span.start_byte).to_i32).should eq(token.value)
    end
    lexed.raw_ledger.last.end_byte.should eq(revision.byte_size)
    lexed.reconstruct(revision).should eq(source.to_slice)
  end
end
