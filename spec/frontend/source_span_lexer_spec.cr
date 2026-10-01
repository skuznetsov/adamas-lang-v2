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

  it "keeps other numeric families and separated hex spelling unsupported" do
    ["0xff_u16", "0xff_u128", "0xf_f_u8"].each do |source|
      revision, lexed = source_span_lex(source)
      lexed.status.should eq(AdamasV2::LexStatus::UnsupportedSyntax)
      lexed.items.size.should eq(1)
      suffix = lexed.items.first.as(AdamasV2::LexUnsupported)
      suffix.span.start_byte.should eq(0_i64)
      suffix.span.end_byte.should eq(source.bytesize.to_i64)
      lexed.reconstruct(revision).should eq(source.to_slice)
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
end
