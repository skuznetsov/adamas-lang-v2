require "../spec_helper"

module AdamasV2
  describe "common brace FatArrow lexical context" do
    it "preserves the permission across base and orthogonal context copies" do
      enabled = LexScanContext.new(LexScanDecision::Legacy).with_common_brace_fat_arrow_tokens
      enabled.common_brace_fat_arrow_tokens_enabled?.should be_true

      decisions = [
        LexScanDecision::Legacy,
        LexScanDecision::TypeColon,
        LexScanDecision::NotTypeColon,
        LexScanDecision::TypeSyntax,
        LexScanDecision::IndexRead,
        LexScanDecision::EmptyTypedHash,
        LexScanDecision::EmptyTypedArray,
        LexScanDecision::NonemptyArray,
        LexScanDecision::DelimitedListIndex,
      ]
      decisions.each do |decision|
        enabled.with_base_decision(decision).common_brace_fat_arrow_tokens_enabled?.should be_true
      end

      copies = [
        enabled.with_ternary_delimiters,
        enabled.with_ternary_delimiters(false),
        enabled.with_brace_call_block_tokens,
        enabled.with_brace_call_block_tokens(false),
        enabled.with_floor_division_tokens,
        enabled.with_floor_division_tokens(false),
        enabled.with_symbol_literals,
        enabled.with_symbol_literals(false),
      ]
      copies.each do |context|
        context.common_brace_fat_arrow_tokens_enabled?.should be_true
      end

      disabled = LexScanContext.new(LexScanDecision::Legacy)
      disabled.common_brace_fat_arrow_tokens_enabled?.should be_false
      disabled_copies = [
        disabled.with_base_decision(LexScanDecision::TypeSyntax),
        disabled.with_ternary_delimiters,
        disabled.with_ternary_delimiters(false),
        disabled.with_brace_call_block_tokens,
        disabled.with_brace_call_block_tokens(false),
        disabled.with_floor_division_tokens,
        disabled.with_floor_division_tokens(false),
        disabled.with_symbol_literals,
        disabled.with_symbol_literals(false),
        enabled.with_common_brace_fat_arrow_tokens(false),
      ]
      disabled_copies.each do |context|
        context.common_brace_fat_arrow_tokens_enabled?.should be_false
      end

      enabled.should eq(LexScanContext.new(LexScanDecision::Legacy).with_common_brace_fat_arrow_tokens)
      enabled.should_not eq(disabled)
    end

    it "scans inclusive and exclusive range delimiters in the common context" do
      source = "1..2;3...4"
      revision = SourceRevision.capture(
        SourceUnitKey.new("nonempty-hash-lex-context", "mem://nonempty-hash-lex-context/common-ranges", "root"),
        source.to_slice
      )
      cursor = TokenCursor.new(revision)

      ranges = [] of {LexTokenKind, String}
      while token = cursor.current_token
        if token.kind.in?(LexTokenKind::InclusiveRangeDelimiter, LexTokenKind::ExclusiveRangeDelimiter)
          ranges << {token.kind, token.value}
        end
        cursor.advance_raw(1)
      end

      ranges.should eq([
        {LexTokenKind::InclusiveRangeDelimiter, ".."},
        {LexTokenKind::ExclusiveRangeDelimiter, "..."},
      ])
      cursor.context.should eq(LexScanContext.new(LexScanDecision::Legacy))
    end

    it "reprobes a private cursor with the permission and restores default and IndexRead refusal" do
      source = "Key=>Value"
      revision = SourceRevision.capture(
        SourceUnitKey.new("nonempty-hash-lex-context", "mem://nonempty-hash-lex-context/reprobe", "root"),
        source.to_slice
      )
      cursor = TokenCursor.new(revision)
      cursor.current_token.not_nil!.value.should eq("Key")
      cursor.advance_raw(1)
      checkpoint = cursor.committed_checkpoint

      default_event = cursor.raw_item_at(0).as(ParseUnsupported)
      default_event.span.start_byte.should eq(3_i64)
      default_event.span.end_byte.should eq(source.bytesize.to_i64)
      default_event.kind.should eq(LexUnsupportedKind::Syntax)
      cursor.committed_checkpoint.same?(checkpoint).should be_true

      admitted = cursor.with_common_brace_fat_arrow_tokens do
        cursor.context.common_brace_fat_arrow_tokens_enabled?.should be_true
        token = cursor.raw_item_at(0).as(ParseToken)
        token.kind.should eq(LexTokenKind::FatArrow)
        token.value.should eq("=>")
        token.span.start_byte.should eq(3_i64)
        token.span.end_byte.should eq(5_i64)
        token
      end
      admitted.kind.should eq(LexTokenKind::FatArrow)
      cursor.context.common_brace_fat_arrow_tokens_enabled?.should be_false
      cursor.committed_checkpoint.same?(checkpoint).should be_true

      restored_default = cursor.raw_item_at(0).as(ParseUnsupported)
      restored_default.span.start_byte.should eq(3_i64)
      restored_default.span.end_byte.should eq(source.bytesize.to_i64)
      restored_default.kind.should eq(LexUnsupportedKind::Syntax)

      index_read = cursor.with_decision(LexScanDecision::IndexRead) do
        cursor.raw_item_at(0).as(ParseUnsupported)
      end
      index_read.span.start_byte.should eq(3_i64)
      index_read.kind.should eq(LexUnsupportedKind::Syntax)
      cursor.context.base_decision.should eq(LexScanDecision::Legacy)
      cursor.context.common_brace_fat_arrow_tokens_enabled?.should be_false
      cursor.committed_checkpoint.same?(checkpoint).should be_true
    end

    it "keeps the bare arrow outside the public Lexer surface" do
      source = "Key=>Value"
      revision = SourceRevision.capture(
        SourceUnitKey.new("nonempty-hash-lex-context", "mem://nonempty-hash-lex-context/public-lexer", "root"),
        source.to_slice
      )
      result = Lexer.new(revision).lex

      result.status.should eq(LexStatus::UnsupportedSyntax)
      result.items.select(LexToken).map(&.value).should eq(["Key"])
      unsupported = result.items.last.as(LexUnsupported)
      unsupported.kind.should eq(LexUnsupportedKind::Syntax)
      unsupported.span.start_byte.should eq(3_i64)
      unsupported.span.end_byte.should eq(source.bytesize.to_i64)
      String.new(unsupported.raw_bytes(revision)).should eq("=>Value")
      result.reconstruct(revision).should eq(source.to_slice)
    end
  end
end
