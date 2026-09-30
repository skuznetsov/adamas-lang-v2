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
