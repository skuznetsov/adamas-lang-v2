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
  end
end
