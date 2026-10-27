require "../spec_helper"

module AdamasV2
  private class LexScanCursorSpecHelpers
    def self.revision(source : String) : SourceRevision
      unit = SourceUnitKey.new("lex-cursor-spec", "mem://lex-scan-cursor", "root")
      SourceRevision.capture(unit, source.to_slice)
    end

    def self.drain(cursor : LexScanCursor, decision : LexScanDecision) : Nil
      while cursor.consume(decision)
      end
    end

    def self.signature(candidate : LexScanCandidate) : Tuple(String, Int32, Int32, LexTokenKind?, String?)
      {candidate.event_kind.to_s, candidate.start_byte, candidate.finish_byte, candidate.token_kind, candidate.token_value}
    end

    def self.drain_signatures(cursor : LexScanCursor, context : LexScanContext) : Array(Tuple(String, Int32, Int32, LexTokenKind?, String?))
      signatures = [] of Tuple(String, Int32, Int32, LexTokenKind?, String?)
      while candidate = cursor.consume(context)
        signatures << signature(candidate)
      end
      signatures
    end
  end

  describe LexScanCursor do
    it "rescans a rejected colon when consume switches to TypeColon" do
      revision = LexScanCursorSpecHelpers.revision("x : T")
      cursor = LexScanCursor.new(revision)
      cursor.consume(LexScanDecision::Legacy).not_nil!.token_kind.should eq(LexTokenKind::Identifier)
      cursor.consume(LexScanDecision::Legacy).not_nil!.trivia_kind.should eq(TriviaKind::HorizontalSpace)
      before_colon_checkpoint = cursor.checkpoint

      rejected = cursor.peek(LexScanDecision::NotTypeColon).not_nil!
      rejected.event_kind.should eq(LexScanCandidateKind::Unsupported)
      rejected.start_byte.should eq(2)
      rejected.responds_to?(:id).should be_false
      cursor.checkpoint.same?(before_colon_checkpoint).should be_true
      cursor.checkpoint.position.should eq(2)
      cursor.checkpoint.status.should eq(LexStatus::Complete)
      cursor.checkpoint.history.not_nil!.count.should eq(2)

      admitted = cursor.consume(LexScanDecision::TypeColon).not_nil!
      admitted.event_kind.should eq(LexScanCandidateKind::Token)
      admitted.token_kind.should eq(LexTokenKind::Colon)
      admitted.start_byte.should eq(2)
      LexScanCursorSpecHelpers.drain(cursor, LexScanDecision::TypeColon)
      lexed = cursor.publish
      lexed.status.should eq(LexStatus::Complete)
      lexed.items.map(&.id.node_ref.index).should eq((0...lexed.items.size).map(&.to_i64))
      lexed.reconstruct(revision).should eq(revision.bytes)
    end

    it "lets TypeSyntax observe but not consume an owning typed-hash arrow" do
      source = "Key=>Value"
      revision = LexScanCursorSpecHelpers.revision(source)
      cursor = TokenCursor.new(revision)
      cursor.current_token.not_nil!.value.should eq("Key")
      cursor.advance_raw(1)
      before_arrow = cursor.committed_checkpoint
      before_arrow.position.should eq(3)

      observed = cursor.with_decision(LexScanDecision::TypeSyntax) do
        token = cursor.current_token.not_nil!
        token.kind.should eq(LexTokenKind::FatArrow)
        token
      end
      observed.span.start_byte.should eq(3_i64)
      observed.span.end_byte.should eq(5_i64)
      cursor.decision.should eq(LexScanDecision::Legacy)
      cursor.committed_checkpoint.same?(before_arrow).should be_true

      legacy = cursor.raw_item_at(0).as(ParseUnsupported)
      legacy.span.start_byte.should eq(3_i64)
      cursor.committed_checkpoint.same?(before_arrow).should be_true

      owner = cursor.with_decision(LexScanDecision::EmptyTypedHash) do
        token = cursor.current_token.not_nil!
        token.kind.should eq(LexTokenKind::FatArrow)
        cursor.advance_raw(1)
        token
      end
      owner.span.start_byte.should eq(3_i64)
      cursor.decision.should eq(LexScanDecision::Legacy)
      cursor.current_token.not_nil!.value.should eq("Value")
    end

    it "rescans a TypeColon when consume switches back to NotTypeColon" do
      revision = LexScanCursorSpecHelpers.revision("x : T")
      cursor = LexScanCursor.new(revision)
      cursor.consume(LexScanDecision::Legacy).not_nil!
      cursor.consume(LexScanDecision::Legacy).not_nil!

      admitted = cursor.peek(LexScanDecision::TypeColon).not_nil!
      admitted.token_kind.should eq(LexTokenKind::Colon)
      admitted.responds_to?(:id).should be_false
      rejected = cursor.consume(LexScanDecision::NotTypeColon).not_nil!
      rejected.event_kind.should eq(LexScanCandidateKind::Unsupported)
      rejected.start_byte.should eq(2)

      lexed = cursor.publish
      lexed.status.should eq(LexStatus::UnsupportedContext)
      lexed.items.last.as(LexUnsupported).span.start_byte.should eq(2_i64)
      lexed.reconstruct(revision).should eq(revision.bytes)
    end

    it "keys scan lookahead by both the base decision and ternary overlay" do
      revision = LexScanCursorSpecHelpers.revision("x ?;")
      cursor = LexScanCursor.new(revision)
      base = LexScanContext.new(LexScanDecision::Legacy)
      ternary = base.with_ternary_delimiters

      cursor.consume(base).not_nil!.token_value.should eq("x")
      cursor.consume(base).not_nil!.trivia_kind.should eq(TriviaKind::HorizontalSpace)
      checkpoint = cursor.checkpoint

      rejected = cursor.peek(base).not_nil!
      rejected.event_kind.should eq(LexScanCandidateKind::Unsupported)
      cursor.checkpoint.same?(checkpoint).should be_true

      admitted = cursor.peek(ternary).not_nil!
      admitted.event_kind.should eq(LexScanCandidateKind::Token)
      admitted.token_kind.should eq(LexTokenKind::Question)
      cursor.checkpoint.same?(checkpoint).should be_true

      cursor.consume(ternary).not_nil!.token_kind.should eq(LexTokenKind::Question)
      cursor.checkpoint.history.not_nil!.decision.should eq(LexScanDecision::Legacy)
      cursor.checkpoint.history.not_nil!.context.should eq(ternary)
      cursor.consume(ternary).not_nil!.token_kind.should eq(LexTokenKind::Semicolon)
      lexed = cursor.publish
      lexed.status.should eq(LexStatus::Complete)
      lexed.reconstruct(revision).should eq(revision.bytes)
    end

    it "invalidates buffered suffixes when only the ternary overlay changes" do
      revision = LexScanCursorSpecHelpers.revision("x ?;")
      cursor = TokenCursor.new(revision)
      cursor.current_token.not_nil!.value.should eq("x")
      cursor.advance_raw(2)
      checkpoint = cursor.committed_checkpoint
      cursor.raw_item_at(0).as(ParseUnsupported).span.start_byte.should eq(2_i64)

      buffered_semicolon = cursor.with_ternary_delimiters do
        cursor.context.base_decision.should eq(LexScanDecision::Legacy)
        cursor.context.ternary_delimiters_enabled?.should be_true
        cursor.current_token.not_nil!.kind.should eq(LexTokenKind::Question)
        cursor.advance_raw(1)
        cursor.current_token.not_nil!
      end

      cursor.context.base_decision.should eq(LexScanDecision::Legacy)
      cursor.context.ternary_delimiters_enabled?.should be_false
      cursor.committed_checkpoint.same?(checkpoint).should be_false
      rescanned_semicolon = cursor.current_token.not_nil!
      rescanned_semicolon.kind.should eq(LexTokenKind::Semicolon)
      rescanned_semicolon.same_occurrence?(buffered_semicolon).should be_true
    end

    it "invalidates buffered suffixes when only the brace-call-block overlay changes" do
      revision = LexScanCursorSpecHelpers.revision("{}[]")
      cursor = TokenCursor.new(revision)
      cursor.raw_item_at(0).as(ParseUnsupported).span.start_byte.should eq(0_i64)
      checkpoint = cursor.committed_checkpoint

      buffered_brace = cursor.with_brace_call_block_tokens do
        cursor.context.base_decision.should eq(LexScanDecision::Legacy)
        cursor.context.ternary_delimiters_enabled?.should be_false
        cursor.context.brace_call_block_tokens_enabled?.should be_true
        opening = cursor.current_token.not_nil!
        opening.kind.should eq(LexTokenKind::LeftBrace)
        cursor.advance_raw(1)
        cursor.current_token.not_nil!.kind.should eq(LexTokenKind::RightBrace)
        cursor.advance_raw(1)
        cursor.raw_item_at(0).as(ParseUnsupported).span.start_byte.should eq(2_i64)
        cursor.raw_item_at(0).as(ParseUnsupported).kind.should eq(LexUnsupportedKind::Syntax)
        opening
      end

      cursor.context.base_decision.should eq(LexScanDecision::Legacy)
      cursor.context.ternary_delimiters_enabled?.should be_false
      cursor.context.brace_call_block_tokens_enabled?.should be_false
      cursor.committed_checkpoint.same?(checkpoint).should be_false
      cursor.raw_item_at(0).as(ParseUnsupported).span.start_byte.should eq(2_i64)
      cursor.raw_item_at(0).as(ParseUnsupported).kind.should eq(LexUnsupportedKind::Syntax)
      buffered_brace.kind.should eq(LexTokenKind::LeftBrace)
    end

    it "keeps a cached common exclusive-range token across scoped-context abort" do
      revision = LexScanCursorSpecHelpers.revision("x...;")
      cursor = TokenCursor.new(revision)
      cursor.raw_item_at(0).as(ParseToken).value.should eq("x")
      cursor.advance_raw(1)
      original_context = cursor.context
      checkpoint = cursor.committed_checkpoint

      common = cursor.raw_item_at(0).as(ParseToken)
      common.kind.should eq(LexTokenKind::ExclusiveRangeDelimiter)
      common.value.should eq("...")
      common.span.start_byte.should eq(1_i64)
      common.span.end_byte.should eq(4_i64)
      cursor.raw_item_at(1).as(ParseToken).kind.should eq(LexTokenKind::Semicolon)
      cursor.committed_checkpoint.same?(checkpoint).should be_true

      expect_raises(ParserAbort) do
        cursor.with_ternary_delimiters do
          cursor.context.ternary_delimiters_enabled?.should be_true
          delimiter = cursor.raw_item_at(0).as(ParseToken)
          delimiter.kind.should eq(LexTokenKind::ExclusiveRangeDelimiter)
          delimiter.value.should eq("...")
          delimiter.span.start_byte.should eq(1_i64)
          delimiter.span.end_byte.should eq(4_i64)
          delimiter.same_occurrence?(common).should be_true
          cursor.raw_item_at(1).as(ParseToken).kind.should eq(LexTokenKind::Semicolon)
          cursor.committed_checkpoint.same?(checkpoint).should be_true
          raise ParserAbort.new(
            ParseStatus::Unsupported,
            ParseIssue.new(ParseIssueCode::UnsupportedSyntax, "common range scope abort probe", SourceSpan.new(revision, 1_i64, 4_i64))
          )
        end
      end

      cursor.context.should eq(original_context)
      cursor.committed_checkpoint.same?(checkpoint).should be_true
      rescanned = cursor.raw_item_at(0).as(ParseToken)
      rescanned.kind.should eq(LexTokenKind::ExclusiveRangeDelimiter)
      rescanned.same_occurrence?(common).should be_true
      cursor.raw_item_at(1).as(ParseToken).kind.should eq(LexTokenKind::Semicolon)
    end

    it "restores nested base and ternary contexts after a brace overlay ParserAbort" do
      revision = LexScanCursorSpecHelpers.revision("T?{}")
      cursor = TokenCursor.new(revision)
      cursor.current_token.not_nil!.value.should eq("T")
      cursor.advance_raw(1)
      original_context = cursor.context
      committed = cursor.committed_checkpoint

      expect_raises(ParserAbort) do
        cursor.with_ternary_delimiters do
          cursor.with_brace_call_block_tokens do
            cursor.with_decision(LexScanDecision::IndexRead) do
              cursor.context.base_decision.should eq(LexScanDecision::IndexRead)
              cursor.context.ternary_delimiters_enabled?.should be_true
              cursor.context.brace_call_block_tokens_enabled?.should be_true
              cursor.current_token.not_nil!.kind.should eq(LexTokenKind::Question)
              cursor.advance_raw(1)
              cursor.current_token.not_nil!.kind.should eq(LexTokenKind::LeftBrace)
              cursor.advance_raw(1)
              cursor.with_decision(LexScanDecision::TypeSyntax) do
                cursor.context.base_decision.should eq(LexScanDecision::TypeSyntax)
                cursor.context.ternary_delimiters_enabled?.should be_true
                cursor.context.brace_call_block_tokens_enabled?.should be_true
                cursor.current_token.not_nil!.kind.should eq(LexTokenKind::RightBrace)
                raise ParserAbort.new(
                  ParseStatus::Unsupported,
                  ParseIssue.new(ParseIssueCode::UnsupportedSyntax, "brace overlay scope abort probe", SourceSpan.new(revision, 3_i64, 4_i64))
                )
              end
            end
          end
        end
      end

      cursor.context.should eq(original_context)
      cursor.committed_checkpoint.position.should eq(3)
      cursor.committed_checkpoint.same?(committed).should be_false
      cursor.raw_item_at(0).as(ParseUnsupported).span.start_byte.should eq(3_i64)
      cursor.raw_item_at(0).as(ParseUnsupported).kind.should eq(LexUnsupportedKind::Syntax)
    end

    it "restores nested base decisions and the ternary overlay after an exception" do
      revision = LexScanCursorSpecHelpers.revision("T?;")
      cursor = TokenCursor.new(revision)
      original_context = cursor.context
      cursor.current_token.not_nil!.value.should eq("T")
      cursor.advance_raw(1)
      committed = cursor.committed_checkpoint
      cursor.raw_item_at(0).as(ParseUnsupported).span.start_byte.should eq(1_i64)

      expect_raises(ParserAbort) do
        cursor.with_ternary_delimiters do
          cursor.with_decision(LexScanDecision::IndexRead) do
            cursor.context.base_decision.should eq(LexScanDecision::IndexRead)
            cursor.context.ternary_delimiters_enabled?.should be_true
            cursor.current_token.not_nil!.kind.should eq(LexTokenKind::Question)
            raise ParserAbort.new(
              ParseStatus::Unsupported,
              ParseIssue.new(ParseIssueCode::UnsupportedSyntax, "nested scan scope abort probe", SourceSpan.new(revision, 1_i64, 2_i64))
            )
          end
        end
      end

      cursor.context.base_decision.should eq(LexScanDecision::Legacy)
      cursor.context.ternary_delimiters_enabled?.should be_false
      cursor.context.should eq(original_context)
      cursor.committed_checkpoint.same?(committed).should be_true
      cursor.raw_item_at(0).as(ParseUnsupported).span.start_byte.should eq(1_i64)
    end

    it "keeps TypeSyntax and TypeColon punctuation rules under the ternary overlay" do
      revision = LexScanCursorSpecHelpers.revision("T? : U?")
      cursor = TokenCursor.new(revision)
      cursor.current_token.not_nil!.value.should eq("T")
      cursor.advance_raw(1)

      cursor.with_ternary_delimiters do
        cursor.with_decision(LexScanDecision::TypeSyntax) do
          cursor.current_token.not_nil!.kind.should eq(LexTokenKind::Question)
          cursor.advance_raw(1)
          space_before_type_colon = cursor.raw_item_at(0).as(ParseTrivia)
          space_before_type_colon.kind.should eq(TriviaKind::HorizontalSpace)
          space_before_type_colon.span.start_byte.should eq(2_i64)
          cursor.advance_raw(1)
          colon_in_type_syntax = cursor.raw_item_at(0).as(ParseUnsupported)
          colon_in_type_syntax.span.start_byte.should eq(3_i64)
        end

        cursor.with_decision(LexScanDecision::TypeColon) do
          cursor.current_token.not_nil!.kind.should eq(LexTokenKind::Colon)
          cursor.advance_raw(1)
          cursor.advance_raw(1)
          cursor.current_token.not_nil!.value.should eq("U")
          cursor.advance_raw(1)
          type_colon_question = cursor.raw_item_at(0).as(ParseUnsupported)
          type_colon_question.span.start_byte.should eq(6_i64)
        end
      end

      cursor.context.base_decision.should eq(LexScanDecision::Legacy)
      cursor.context.ternary_delimiters_enabled?.should be_false
      cursor.raw_item_at(0).as(ParseUnsupported).span.start_byte.should eq(6_i64)
    end

    it "rescans a buffered Legacy question only inside a scoped TypeSyntax decision" do
      revision = LexScanCursorSpecHelpers.revision("T?;")
      cursor = TokenCursor.new(revision)
      cursor.current_token.not_nil!.value.should eq("T")
      cursor.advance_raw(1)
      committed = cursor.committed_checkpoint
      legacy = cursor.raw_item_at(0).as(ParseUnsupported)
      legacy.span.start_byte.should eq(1_i64)
      legacy.kind.should eq(LexUnsupportedKind::Syntax)

      delimiter = cursor.with_decision(LexScanDecision::TypeSyntax) do
        cursor.decision.should eq(LexScanDecision::TypeSyntax)
        question = cursor.current_token.not_nil!
        question.kind.should eq(LexTokenKind::Question)
        question.span.start_byte.should eq(1_i64)
        cursor.advance_raw(1)
        buffered_delimiter = cursor.current_token.not_nil!
        buffered_delimiter.kind.should eq(LexTokenKind::Semicolon)
        buffered_delimiter
      end

      cursor.decision.should eq(LexScanDecision::Legacy)
      cursor.committed_checkpoint.position.should eq(2)
      cursor.buffer_head.should eq(2)
      cursor.committed_checkpoint.same?(committed).should be_false
      rescanned_delimiter = cursor.current_token.not_nil!
      rescanned_delimiter.same_occurrence?(delimiter).should be_true
      rescanned_delimiter.kind.should eq(LexTokenKind::Semicolon)
    end

    it "restores nested scan decisions and the committed checkpoint after ParserAbort" do
      revision = LexScanCursorSpecHelpers.revision("T?;")
      cursor = TokenCursor.new(revision)
      cursor.current_token.not_nil!.value.should eq("T")
      cursor.advance_raw(1)
      question_span = SourceSpan.new(revision, 1_i64, 2_i64)

      expect_raises(ParserAbort) do
        cursor.with_decision(LexScanDecision::TypeSyntax) do
          cursor.current_token.not_nil!.kind.should eq(LexTokenKind::Question)
          cursor.advance_raw(1)
          cursor.current_token.not_nil!.kind.should eq(LexTokenKind::Semicolon)
          cursor.with_decision(LexScanDecision::TypeSyntax) do
            cursor.current_token.not_nil!.kind.should eq(LexTokenKind::Semicolon)
          end
          raise ParserAbort.new(ParseStatus::Unsupported, ParseIssue.new(ParseIssueCode::UnsupportedSyntax, "scope abort probe", question_span))
        end
      end

      cursor.decision.should eq(LexScanDecision::Legacy)
      cursor.committed_checkpoint.position.should eq(2)
      cursor.current_token.not_nil!.kind.should eq(LexTokenKind::Semicolon)
    end

    it "rescans a buffered TypeColon across nested TypeSyntax and restores both decisions" do
      revision = LexScanCursorSpecHelpers.revision("x : ::T?;")
      cursor = TokenCursor.new(revision)
      cursor.current_token.not_nil!.value.should eq("x")
      cursor.advance_raw(1)
      cursor.advance_raw(1)

      legacy_colon = cursor.raw_item_at(0).as(ParseUnsupported)
      legacy_colon.span.start_byte.should eq(2_i64)
      cursor.with_decision(LexScanDecision::TypeColon) do
        colon = cursor.current_token.not_nil!
        colon.kind.should eq(LexTokenKind::Colon)
        cursor.advance_raw(1)
        cursor.current_token.not_nil!.kind.should eq(LexTokenKind::DoubleColon)
        cursor.advance_raw(1)
        cursor.current_token.not_nil!.value.should eq("T")
        cursor.advance_raw(1)

        type_colon_question = cursor.raw_item_at(0).as(ParseUnsupported)
        type_colon_question.span.start_byte.should eq(7_i64)
        cursor.with_decision(LexScanDecision::TypeSyntax) do
          question = cursor.current_token.not_nil!
          question.kind.should eq(LexTokenKind::Question)
          question.span.start_byte.should eq(7_i64)
        end

        cursor.decision.should eq(LexScanDecision::TypeColon)
        restored_type_colon_question = cursor.raw_item_at(0).as(ParseUnsupported)
        restored_type_colon_question.span.start_byte.should eq(7_i64)
      end

      cursor.decision.should eq(LexScanDecision::Legacy)
      cursor.committed_checkpoint.position.should eq(7)
      restored_legacy_question = cursor.raw_item_at(0).as(ParseUnsupported)
      restored_legacy_question.span.start_byte.should eq(7_i64)
    end

    it "restores parent TypeColon when a nested ParseSession demand abort is caught locally" do
      revision = LexScanCursorSpecHelpers.revision("x : ::T?: U")
      session = ParseSession.new(revision, ParseBudget.new)
      session.current_token.not_nil!.value.should eq("x")
      session.advance_raw(1)
      session.advance_raw(1)
      session.raw_item_at(0).as(ParseUnsupported).span.start_byte.should eq(2_i64)

      session.with_scan_decision(LexScanDecision::TypeColon) do
        session.current_token.not_nil!.kind.should eq(LexTokenKind::Colon)
        session.consume_item
        session.current_token.not_nil!.kind.should eq(LexTokenKind::DoubleColon)
        session.consume_item
        session.current_token.not_nil!.value.should eq("T")
        session.consume_item

        failure = expect_raises(ParserAbort) do
          session.with_scan_decision(LexScanDecision::TypeSyntax) do
            session.current_token.not_nil!.kind.should eq(LexTokenKind::Question)
            session.consume_item
            session.current_item
          end
        end
        failure.status.should eq(ParseStatus::Unsupported)
        failure.issue.code.should eq(ParseIssueCode::UnsupportedSyntax)

        restored_type_colon = session.current_token.not_nil!
        restored_type_colon.kind.should eq(LexTokenKind::Colon)
        restored_type_colon.span.start_byte.should eq(8_i64)
      end

      restored_legacy_colon = session.raw_item_at(0).as(ParseUnsupported)
      restored_legacy_colon.span.start_byte.should eq(8_i64)
      restored_legacy_colon.kind.should eq(LexUnsupportedKind::Context)
    end

    it "restores Legacy after a real ParseSession demand abort with a compacted consumed prefix" do
      source = (";" * 1_100) + "T?\r"
      revision = LexScanCursorSpecHelpers.revision(source)

      cursor = TokenCursor.new(revision)
      cursor.raw_item_at(1_101).as(ParseUnsupported).span.start_byte.should eq(1_101_i64)
      cursor.advance_raw(1_101)
      cursor.committed_checkpoint.position.should eq(1_101)
      cursor.buffer_head.should eq(0)
      cursor.with_decision(LexScanDecision::TypeSyntax) do
        cursor.current_token.not_nil!.kind.should eq(LexTokenKind::Question)
      end
      cursor.committed_checkpoint.position.should eq(1_101)
      cursor.buffer_head.should eq(0)
      cursor.raw_item_at(0).as(ParseUnsupported).span.start_byte.should eq(1_101_i64)

      session = ParseSession.new(revision, ParseBudget.new)
      session.advance_raw(1_101)
      failure = expect_raises(ParserAbort) do
        session.with_scan_decision(LexScanDecision::TypeSyntax) do
          session.advance_raw(2)
        end
      end
      failure.status.should eq(ParseStatus::Rejected)
      failure.issue.code.should eq(ParseIssueCode::LexicalError)

      restored_legacy_question = session.raw_item_at(0).as(ParseUnsupported)
      restored_legacy_question.span.start_byte.should eq(1_101_i64)
      restored_legacy_question.kind.should eq(LexUnsupportedKind::Syntax)
    end

    it "retains legacy history and rejects premature publication" do
      standalone = LexScanCursorSpecHelpers.revision("x : self")
      partial = LexScanCursor.new(standalone)
      partial.peek(LexScanDecision::Legacy).should_not be_nil
      expect_raises(ArgumentError) { partial.publish }
      standalone_result = Lexer.new(standalone).lex
      standalone_result.status.should eq(LexStatus::UnsupportedContext)
      standalone_result.items.last.as(LexUnsupported).span.start_byte.should eq(2_i64)

      method_header = LexScanCursorSpecHelpers.revision("def foo(x : self)")
      result = Lexer.new(method_header).lex
      result.status.should eq(LexStatus::Complete)
      result.items.select(LexToken).any? { |token| token.kind.colon? }.should be_true
      result.reconstruct(method_header).should eq(method_header.bytes)
    end

    it "restores position, status, and immutable ordered scan history" do
      revision = LexScanCursorSpecHelpers.revision("\rX")
      cursor = LexScanCursor.new(revision)
      start = cursor.checkpoint

      error = cursor.consume(LexScanDecision::Legacy).not_nil!
      error.event_kind.should eq(LexScanCandidateKind::Error)
      after_error = cursor.checkpoint
      after_error.position.should eq(1)
      after_error.status.should eq(LexStatus::LexicalError)
      after_error.history.not_nil!.count.should eq(1)

      cursor.consume(LexScanDecision::Legacy).not_nil!.token_value.should eq("X")
      cursor.checkpoint.position.should eq(2)
      cursor.restore(after_error)
      cursor.checkpoint.position.should eq(1)
      cursor.checkpoint.status.should eq(LexStatus::LexicalError)
      cursor.checkpoint.history.not_nil!.count.should eq(1)

      cursor.restore(start)
      cursor.checkpoint.position.should eq(0)
      cursor.checkpoint.status.should eq(LexStatus::Complete)
      cursor.checkpoint.history.should be_nil
      cursor.consume(LexScanDecision::Legacy).not_nil!.event_kind.should eq(LexScanCandidateKind::Error)
      cursor.consume(LexScanDecision::Legacy).not_nil!.token_value.should eq("X")
      lexed = cursor.publish
      lexed.status.should eq(LexStatus::LexicalError)
      lexed.reconstruct(revision).should eq(revision.bytes)
    end

    it "invalidates a pending event when restoring an earlier same-owner checkpoint" do
      revision = LexScanCursorSpecHelpers.revision("x : T")
      cursor = LexScanCursor.new(revision)
      start = cursor.checkpoint
      cursor.consume(LexScanDecision::Legacy).not_nil!.token_value.should eq("x")
      cursor.consume(LexScanDecision::Legacy).not_nil!.trivia_kind.should eq(TriviaKind::HorizontalSpace)
      before_colon = cursor.checkpoint
      cursor.consume(LexScanDecision::TypeColon).not_nil!.token_kind.should eq(LexTokenKind::Colon)
      cursor.consume(LexScanDecision::Legacy).not_nil!.trivia_kind.should eq(TriviaKind::HorizontalSpace)
      cursor.peek(LexScanDecision::Legacy).not_nil!.token_kind.should eq(LexTokenKind::Constant)

      cursor.restore(before_colon)
      cursor.checkpoint.position.should eq(2)
      cursor.peek(LexScanDecision::Legacy).not_nil!.event_kind.should eq(LexScanCandidateKind::Token)
      cursor.peek(LexScanDecision::Legacy).not_nil!.token_kind.should eq(LexTokenKind::Colon)
      cursor.restore(start)
      cursor.checkpoint.position.should eq(0)
      cursor.peek(LexScanDecision::Legacy).not_nil!.token_value.should eq("x")
    end

    it "keeps invalid UTF-8 outside the source-span cursor" do
      unit = SourceUnitKey.new("lex-cursor-spec", "mem://lex-scan-invalid", "root")
      revision = SourceRevision.capture(unit, Bytes[0x61_u8, 0xff_u8, 0x62_u8])

      expect_raises(ArgumentError) { LexScanCursor.new(revision) }
      result = Lexer.new(revision).lex
      result.status.should eq(LexStatus::InvalidEncoding)
      result.items.should be_empty
      result.invalid_encoding.should_not be_nil
      result.reconstruct(revision).should eq(revision.bytes)
    end

    it "rejects a checkpoint from another cursor before changing its state" do
      revision = LexScanCursorSpecHelpers.revision("name")
      first = LexScanCursor.new(revision)
      second = LexScanCursor.new(revision)
      checkpoint = first.checkpoint

      expect_raises(ArgumentError) { second.restore(checkpoint) }
      second.consume(LexScanDecision::Legacy).not_nil!.token_kind.should eq(LexTokenKind::Identifier)
    end

    it "rejects a checkpoint from another revision without changing cursor state" do
      revision = LexScanCursorSpecHelpers.revision("first")
      other_revision = LexScanCursorSpecHelpers.revision("second")
      cursor = LexScanCursor.new(revision)
      cursor.consume(LexScanDecision::Legacy).not_nil!.token_value.should eq("first")
      before = cursor.checkpoint
      foreign = LexScanCursor.new(other_revision).checkpoint

      expect_raises(ArgumentError) { cursor.restore(foreign) }
      cursor.checkpoint.same?(before).should be_true
      cursor.checkpoint.position.should eq(5)
      cursor.checkpoint.status.should eq(LexStatus::Complete)
      cursor.consume(LexScanDecision::Legacy).should be_nil
      cursor.publish.reconstruct(revision).should eq(revision.bytes)
    end

    it "rejects materializing a complete checkpoint against a same-length different revision" do
      revision = LexScanCursorSpecHelpers.revision("first")
      other_revision = LexScanCursorSpecHelpers.revision("other")
      cursor = LexScanCursor.new(revision)
      LexScanCursorSpecHelpers.drain(cursor, LexScanDecision::Legacy)
      checkpoint = cursor.checkpoint
      checkpoint.position.should eq(other_revision.byte_size)

      expect_raises(ArgumentError) do
        LexedRevision.from_scan_checkpoint(other_revision, checkpoint)
      end
    end

    it "restores and replays every nested string and interpolation boundary" do
      source = String.new(Bytes[
        0x22_u8, 0x41_u8, 0x23_u8, 0x7b_u8, 0x66_u8, 0x28_u8,
        0x22_u8, 0x42_u8, 0x23_u8, 0x7b_u8, 0x78_u8, 0x7d_u8,
        0x22_u8, 0x29_u8, 0x7d_u8, 0x43_u8, 0x22_u8,
      ])
      revision = LexScanCursorSpecHelpers.revision(source)
      cursor = LexScanCursor.new(revision, LexScanUse::LegacyProjection)
      context = LexScanContext.new(LexScanDecision::Legacy)
      counts = Hash(String, Int32).new(0)

      loop do
        before_peek = cursor.checkpoint
        observed = cursor.peek(context)
        cursor.checkpoint.same?(before_peek).should be_true
        break unless observed

        if observed.event_kind.in?(LexScanCandidateKind::StringOpen, LexScanCandidateKind::StringText,
             LexScanCandidateKind::StringClose, LexScanCandidateKind::InterpolationOpen,
             LexScanCandidateKind::InterpolationClose)
          before = cursor.checkpoint
          consumed = cursor.consume(context).not_nil!
          LexScanCursorSpecHelpers.signature(consumed).should eq(LexScanCursorSpecHelpers.signature(observed))
          after = cursor.checkpoint

          cursor.restore(before)
          cursor.checkpoint.same?(before).should be_true
          replayed = cursor.consume(context).not_nil!
          LexScanCursorSpecHelpers.signature(replayed).should eq(LexScanCursorSpecHelpers.signature(observed))
          cursor.checkpoint.position.should eq(after.position)
          cursor.checkpoint.status.should eq(after.status)
          cursor.checkpoint.string_frames.same?(after.string_frames).should be_true
          cursor.checkpoint.history.not_nil!.count.should eq(after.history.not_nil!.count)
          counts[observed.event_kind.to_s] += 1
        else
          cursor.consume(context).should_not be_nil
        end
      end

      counts["StringOpen"].should eq(2)
      counts["StringText"].should eq(3)
      counts["InterpolationOpen"].should eq(2)
      counts["InterpolationClose"].should eq(2)
      counts["StringClose"].should eq(2)
      lexed = cursor.publish
      lexed.status.should eq(LexStatus::Complete)
      lexed.items.map(&.id.node_ref.index).should eq([0_i64])
      lexed.reconstruct(revision).should eq(revision.bytes)
    end

    it "replays command delimiters through the existing string event frame" do
      source = "`prefix " + "#" + "{nested_call()} suffix`"
      revision = LexScanCursorSpecHelpers.revision(source)
      cursor = LexScanCursor.new(revision, LexScanUse::ParserDemand)
      context = LexScanContext.new(LexScanDecision::Legacy)

      opening = cursor.consume(context).not_nil!
      opening.event_kind.to_s.should eq("StringOpen")
      opening.start_byte.should eq(0)
      opening.finish_byte.should eq(1)
      cursor.checkpoint.string_frames.empty?.should be_false
      cursor.checkpoint.string_frames.top?.not_nil!.opening_byte.should eq(0)
      active_command_frame = cursor.checkpoint

      peeked = cursor.peek(context).not_nil!
      peeked.event_kind.to_s.should eq("StringText")
      cursor.checkpoint.same?(active_command_frame).should be_true
      first_pass = LexScanCursorSpecHelpers.drain_signatures(cursor, context)
      first_pass.any? { |event| event[0] == "InterpolationOpen" }.should be_true
      first_pass.any? { |event| event[0] == "InterpolationClose" }.should be_true
      first_pass.last[0].should eq("StringClose")
      first_pass.last[2].should eq(source.bytesize)

      cursor.restore(active_command_frame)
      cursor.checkpoint.same?(active_command_frame).should be_true
      replay = LexScanCursorSpecHelpers.drain_signatures(cursor, context)
      replay.should eq(first_pass)
      cursor.checkpoint.string_frames.empty?.should be_true
    end

    it "restores and projects an unterminated nested quote as one outer string error" do
      source = String.build do |io|
        io << '"' << "outer " << '#' << '{' << '"' << "inner"
      end
      revision = LexScanCursorSpecHelpers.revision(source)
      cursor = LexScanCursor.new(revision, LexScanUse::LegacyProjection)
      context = LexScanContext.new(LexScanDecision::Legacy)

      loop do
        before = cursor.checkpoint
        candidate = cursor.peek(context)
        break unless candidate
        if candidate.event_kind.error?
          candidate.start_byte.should eq(source.index('"', 1).not_nil!)
          candidate.finish_byte.should eq(source.bytesize)
          cursor.checkpoint.same?(before).should be_true

          consumed = cursor.consume(context).not_nil!
          LexScanCursorSpecHelpers.signature(consumed).should eq(LexScanCursorSpecHelpers.signature(candidate))
          after = cursor.checkpoint
          after.status.should eq(LexStatus::LexicalError)
          after.terminal_string_error?.should be_true

          cursor.restore(before)
          replayed = cursor.consume(context).not_nil!
          LexScanCursorSpecHelpers.signature(replayed).should eq(LexScanCursorSpecHelpers.signature(candidate))
          cursor.checkpoint.position.should eq(after.position)
          cursor.checkpoint.status.should eq(after.status)
          cursor.checkpoint.terminal_string_error?.should eq(after.terminal_string_error?)
          cursor.checkpoint.string_frames.same?(after.string_frames).should be_true
          cursor.checkpoint.history.not_nil!.count.should eq(after.history.not_nil!.count)
          break
        end
        cursor.consume(context).should_not be_nil
      end

      lexed = cursor.publish
      lexed.status.should eq(LexStatus::LexicalError)
      lexed.items.size.should eq(1)
      error = lexed.items.first.as(LexError)
      error.span.start_byte.should eq(0_i64)
      error.span.end_byte.should eq(source.bytesize.to_i64)
      error.diagnostic.code.should eq(LexDiagnosticCode::UnterminatedString)
      error.diagnostic.offending_range.start_byte.should eq(0_i64)
      error.diagnostic.offending_range.end_byte.should eq(1_i64)
      lexed.raw_ledger.map { |range| {range.start_byte, range.end_byte} }.should eq([{0_i64, source.bytesize.to_i64}])
      lexed.reconstruct(revision).should eq(source.to_slice)
    end

    it "keeps Legacy projection punctuation separate from parser-demand context" do
      revision = LexScanCursorSpecHelpers.revision(String.new(Bytes[
        0x22_u8, 0x23_u8, 0x7b_u8, 0x5b_u8, 0x31_u8, 0x5d_u8, 0x7d_u8, 0x22_u8,
      ]))
      legacy_cursor = LexScanCursor.new(revision, LexScanUse::LegacyProjection)
      demand_cursor = LexScanCursor.new(revision, LexScanUse::ParserDemand)
      caller_context = LexScanContext.new(LexScanDecision::Legacy)

      legacy_cursor.consume(caller_context).not_nil!.event_kind.should eq(LexScanCandidateKind::StringOpen)
      legacy_cursor.consume(caller_context).not_nil!.event_kind.should eq(LexScanCandidateKind::InterpolationOpen)
      demand_cursor.consume(caller_context).not_nil!.event_kind.should eq(LexScanCandidateKind::StringOpen)
      demand_cursor.consume(caller_context).not_nil!.event_kind.should eq(LexScanCandidateKind::InterpolationOpen)
      legacy_checkpoint = legacy_cursor.checkpoint
      demand_checkpoint = demand_cursor.checkpoint

      demand = demand_cursor.peek(caller_context).not_nil!
      demand.event_kind.should eq(LexScanCandidateKind::Unsupported)
      demand.start_byte.should eq(3)
      demand_cursor.checkpoint.position.should eq(demand_checkpoint.position)
      demand_cursor.checkpoint.string_frames.same?(demand_checkpoint.string_frames).should be_true

      legacy = legacy_cursor.peek(caller_context).not_nil!
      legacy.event_kind.should eq(LexScanCandidateKind::Token)
      legacy.token_kind.should eq(LexTokenKind::LeftBracket)
      legacy_cursor.checkpoint.position.should eq(legacy_checkpoint.position)
      legacy_cursor.checkpoint.string_frames.same?(legacy_checkpoint.string_frames).should be_true

      demand_cursor.consume(caller_context).not_nil!.event_kind.should eq(LexScanCandidateKind::Unsupported)
      demand_cursor.restore(demand_checkpoint)
      demand_cursor.peek(caller_context).not_nil!.event_kind.should eq(LexScanCandidateKind::Unsupported)
      demand_cursor.restore(demand_checkpoint)
      array_context = caller_context.with_base_decision(LexScanDecision::NonemptyArray)
      demand_cursor.consume(array_context).not_nil!.token_kind.should eq(LexTokenKind::LeftBracket)
      demand_cursor.checkpoint.history.not_nil!.context.should eq(array_context)
      demand_cursor.consume(array_context).not_nil!.token_kind.should eq(LexTokenKind::IntegerLiteral)
      demand_cursor.consume(array_context).not_nil!.token_kind.should eq(LexTokenKind::RightBracket)

      legacy_cursor.consume(caller_context).not_nil!.token_kind.should eq(LexTokenKind::LeftBracket)
      legacy_cursor.checkpoint.history.not_nil!.context.should eq(caller_context)
      while legacy_cursor.consume(caller_context)
      end
      projected = legacy_cursor.publish
      projected.status.should eq(LexStatus::Complete)
      projected.items.size.should eq(1)
      projected.items.first.as(LexToken).kind.should eq(LexTokenKind::StringLiteral)
      projected.reconstruct(revision).should eq(revision.bytes)
    end
  end
end
