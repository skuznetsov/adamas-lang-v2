require "../spec_helper"

module AdamasV2
  private class FloorDivisionCursorSpecHelpers
    def self.revision(source : String) : SourceRevision
      unit = SourceUnitKey.new("floor-division-cursor-spec", "mem://floor-division/cursor", "root")
      SourceRevision.capture(unit, source.to_slice)
    end
  end

  describe "floor-division scanner context" do
    it "rescans an unsupported slash event under a scoped context and restores before the RHS" do
      revision = FloorDivisionCursorSpecHelpers.revision("left // right")
      cursor = TokenCursor.new(revision)
      original_context = cursor.context

      cursor.current_token.not_nil!.value.should eq("left")
      cursor.advance_raw(1)
      cursor.skip_horizontal_and_comments
      before_operator = cursor.committed_checkpoint
      rejected = cursor.raw_item_at(0).as(ParseUnsupported)
      rejected.kind.should eq(LexUnsupportedKind::Context)
      rejected.span.start_byte.should eq(5_i64)
      cursor.committed_checkpoint.same?(before_operator).should be_true

      operator = cursor.with_floor_division_tokens do
        cursor.context.floor_division_tokens_enabled?.should be_true
        token = cursor.current_token.not_nil!
        token.kind.should eq(LexTokenKind::FloorDivision)
        token.value.should eq("//")
        token.span.start_byte.should eq(5_i64)
        token.span.end_byte.should eq(7_i64)
        cursor.advance_raw(1)
        token
      end

      operator.value.should eq("//")
      cursor.context.should eq(original_context)
      cursor.current_token.not_nil!.value.should eq("right")
    end

    it "composes with existing overlays and restores them after an RHS refusal path" do
      revision = FloorDivisionCursorSpecHelpers.revision("left // /pattern/")
      cursor = TokenCursor.new(revision)
      original_context = cursor.context

      cursor.current_token.not_nil!.value.should eq("left")
      cursor.advance_raw(1)
      cursor.skip_horizontal_and_comments
      operator_start = cursor.committed_checkpoint.position

      expect_raises(ParserAbort) do
        cursor.with_ternary_delimiters do
          cursor.with_brace_call_block_tokens do
            cursor.with_decision(LexScanDecision::IndexRead) do
              cursor.with_floor_division_tokens do
                cursor.context.base_decision.should eq(LexScanDecision::IndexRead)
                cursor.context.ternary_delimiters_enabled?.should be_true
                cursor.context.brace_call_block_tokens_enabled?.should be_true
                cursor.context.floor_division_tokens_enabled?.should be_true
                token = cursor.current_token.not_nil!
                token.kind.should eq(LexTokenKind::FloorDivision)
                token.span.start_byte.should eq(operator_start)
                cursor.advance_raw(1)
                raise ParserAbort.new(
                  ParseStatus::Unsupported,
                  ParseIssue.new(ParseIssueCode::UnsupportedSyntax, "floor RHS restoration probe", token.span)
                )
              end
            end
          end
        end
      end

      cursor.context.should eq(original_context)
      cursor.skip_horizontal_and_comments
      rhs = cursor.raw_item_at(0).as(ParseUnsupported)
      rhs.kind.should eq(LexUnsupportedKind::Context)
      rhs.span.start_byte.should eq(operator_start + 3)
    end

    it "repeats keyed lookahead and restores a prior checkpoint without promoting the slash" do
      revision = FloorDivisionCursorSpecHelpers.revision("left // right")
      cursor = LexScanCursor.new(revision)
      ordinary = LexScanContext.new(LexScanDecision::Legacy)
      floor = ordinary.with_floor_division_tokens

      cursor.consume(ordinary).not_nil!.token_value.should eq("left")
      cursor.consume(ordinary).not_nil!.trivia_kind.should eq(TriviaKind::HorizontalSpace)
      checkpoint = cursor.checkpoint

      2.times do
        rejected = cursor.peek(ordinary).not_nil!
        rejected.event_kind.should eq(LexScanCandidateKind::Unsupported)
        rejected.unsupported_kind.should eq(LexUnsupportedKind::Context)
        rejected.start_byte.should eq(5)
        cursor.checkpoint.same?(checkpoint).should be_true
      end

      2.times do
        admitted = cursor.peek(floor).not_nil!
        admitted.event_kind.should eq(LexScanCandidateKind::Token)
        admitted.token_kind.should eq(LexTokenKind::FloorDivision)
        admitted.token_value.should eq("//")
        cursor.checkpoint.same?(checkpoint).should be_true
      end

      cursor.consume(floor).not_nil!.token_kind.should eq(LexTokenKind::FloorDivision)
      cursor.checkpoint.position.should eq(7)
      cursor.restore(checkpoint)
      cursor.peek(ordinary).not_nil!.event_kind.should eq(LexScanCandidateKind::Unsupported)
      cursor.consume(floor).not_nil!.token_kind.should eq(LexTokenKind::FloorDivision)
      cursor.consume(ordinary).not_nil!.trivia_kind.should eq(TriviaKind::HorizontalSpace)
      cursor.consume(ordinary).not_nil!.token_value.should eq("right")
      cursor.checkpoint.position.should eq(revision.byte_size)
    end
  end
end
