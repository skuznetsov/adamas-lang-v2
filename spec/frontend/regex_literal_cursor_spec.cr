require "../spec_helper"

module AdamasV2
  private class RegexLiteralCursorSpecHelpers
    def self.revision(source : String) : SourceRevision
      unit = SourceUnitKey.new("regex-literal-cursor-spec", "mem://regex-literal/cursor", "root")
      SourceRevision.capture(unit, source.to_slice)
    end
  end

  describe "regex literal scanner context" do
    it "rescans the same slash bytes as regex, division, or floor division by context" do
      {"/a/" => LexTokenKind::Division, "//" => LexTokenKind::FloorDivision}.each do |source, operator_kind|
        revision = RegexLiteralCursorSpecHelpers.revision(source)
        cursor = LexScanCursor.new(revision, LexScanUse::ParserDemand)
        ordinary = LexScanContext.new(LexScanDecision::Legacy)
        regex = ordinary.with_regex_operand
        operator = ordinary.with_multiplicative_tokens
        checkpoint = cursor.checkpoint

        regex_open = cursor.peek(regex).not_nil!
        regex_open.event_kind.should eq(LexScanCandidateKind::RegexOpen)
        regex_open.start_byte.should eq(0)
        regex_open.finish_byte.should eq(1)
        cursor.checkpoint.same?(checkpoint).should be_true

        division = cursor.peek(operator).not_nil!
        division.event_kind.should eq(LexScanCandidateKind::Token)
        division.token_kind.should eq(operator_kind)
        division.start_byte.should eq(0)
        cursor.checkpoint.same?(checkpoint).should be_true

        cursor.consume(operator).not_nil!.token_kind.should eq(operator_kind)
        cursor.restore(checkpoint)
        cursor.consume(regex).not_nil!.event_kind.should eq(LexScanCandidateKind::RegexOpen)
        if source == "//"
          close = cursor.consume(regex).not_nil!
          close.event_kind.should eq(LexScanCandidateKind::RegexClose)
          close.start_byte.should eq(1)
          close.finish_byte.should eq(2)
          cursor.checkpoint.position.should eq(2)
        else
          cursor.checkpoint.position.should eq(1)
          text = cursor.consume(regex).not_nil!
          text.event_kind.should eq(LexScanCandidateKind::RegexText)
          text.start_byte.should eq(1)
          text.finish_byte.should eq(2)
          close = cursor.consume(regex).not_nil!
          close.event_kind.should eq(LexScanCandidateKind::RegexClose)
          close.start_byte.should eq(2)
          close.finish_byte.should eq(3)
        end
        cursor.checkpoint.position.should eq(source.bytesize)
      end
    end

    it "retains paired percent-regex delimiters and nesting in scanner events" do
      revision = RegexLiteralCursorSpecHelpers.revision("%r(a(b)c)")
      cursor = LexScanCursor.new(revision, LexScanUse::ParserDemand)
      context = LexScanContext.new(LexScanDecision::Legacy).with_regex_operand

      opener = cursor.consume(context).not_nil!
      opener.event_kind.should eq(LexScanCandidateKind::RegexOpen)
      opener.start_byte.should eq(0)
      opener.finish_byte.should eq(3)
      text = cursor.consume(context).not_nil!
      text.event_kind.should eq(LexScanCandidateKind::RegexText)
      text.start_byte.should eq(3)
      text.finish_byte.should eq(8)
      close = cursor.consume(context).not_nil!
      close.event_kind.should eq(LexScanCandidateKind::RegexClose)
      close.start_byte.should eq(8)
      close.finish_byte.should eq(9)
    end

    it "keeps the regex overlay in context equality and every existing overlay clone" do
      base = LexScanContext.new(LexScanDecision::Legacy)
      regex = base.with_regex_operand

      regex.regex_operand_enabled?.should be_true
      regex.should_not eq(base)
      regex.with_regex_operand(false).should eq(base)
      regex.with_base_decision(LexScanDecision::TypeSyntax).regex_operand_enabled?.should be_true
      regex.with_ternary_delimiters.regex_operand_enabled?.should be_true
      regex.with_brace_call_block_tokens.regex_operand_enabled?.should be_true
      regex.with_floor_division_tokens.regex_operand_enabled?.should be_true
      regex.with_multiplicative_tokens.regex_operand_enabled?.should be_true
      regex.with_symbol_literals.regex_operand_enabled?.should be_true
      regex.with_common_brace_fat_arrow_tokens.regex_operand_enabled?.should be_true
    end

    it "does not promote regex openers through the legacy projection scanner" do
      revision = RegexLiteralCursorSpecHelpers.revision("/a/i")
      cursor = LexScanCursor.new(revision, LexScanUse::LegacyProjection)
      context = LexScanContext.new(LexScanDecision::Legacy).with_regex_operand

      cursor.peek(context).not_nil!.event_kind.should_not eq(LexScanCandidateKind::RegexOpen)
      cursor.checkpoint.position.should eq(0)
    end

    it "restores regex context and buffered position after a typed parser abort" do
      revision = RegexLiteralCursorSpecHelpers.revision("/a/i")
      cursor = TokenCursor.new(revision)
      original_context = cursor.context
      original_checkpoint = cursor.committed_checkpoint

      expect_raises(ParserAbort) do
        cursor.with_regex_operand do
          cursor.context.regex_operand_enabled?.should be_true
          open = cursor.current_item.as(ParseRegexOpen)
          open.span.start_byte.should eq(0_i64)
          open.span.end_byte.should eq(1_i64)
          cursor.committed_checkpoint.same?(original_checkpoint).should be_true
          raise ParserAbort.new(
            ParseStatus::Unsupported,
            ParseIssue.new(ParseIssueCode::UnsupportedSyntax, "regex cursor restoration probe", open.span)
          )
        end
      end

      cursor.context.should eq(original_context)
      cursor.committed_checkpoint.same?(original_checkpoint).should be_true
    end
  end
end
