require "../spec_helper"

module AdamasV2
  private module MacroTemplateScannerSpecHelpers
    def self.open(
      source : String,
      label : String,
      expected_end_end_byte : Int32? = nil,
    ) : Tuple(SourceRevision, LexScanCursor, LexScanContext)
      revision = SourceRevision.capture(
        SourceUnitKey.new("macro-template-scanner", "mem://macro-template-scanner/#{label}", "root"),
        source.to_slice
      )
      cursor = LexScanCursor.new(revision, LexScanUse::ParserDemand)
      context = LexScanContext.new(LexScanDecision::Legacy)
      cursor.enter_macro_template(expected_end_end_byte)
      {revision, cursor, context}
    end

    def self.last_end_start(source : String) : Int32
      source.rindex("end\n").not_nil!
    end
  end

  describe "macro template scanner" do
    it "keeps nested ends and raw keyword decoys distinct across newlines" do
      cases = {
        "do-body"          => "receiver do\n  value\nend\nend\n",
        "assigned-if-body" => "result = if ready?\n  value\nend\nend\n",
        "keyword-decoys"   => "receiver.end\n:end\nend: value\nend\n",
        "abstract-def"     => "abstract def foo\nend\n",
      }

      cases.each do |label, source|
        closing_start = MacroTemplateScannerSpecHelpers.last_end_start(source)
        revision, cursor, context = MacroTemplateScannerSpecHelpers.open(
          source, label, closing_start + 3
        )

        text = cursor.peek(context).not_nil!
        text.event_kind.macro_template_text?.should be_true
        text.start_byte.should eq(0)
        text.finish_byte.should eq(closing_start)
        cursor.checkpoint.position.should eq(0)
        cursor.consume(context).not_nil!.event_kind.macro_template_text?.should be_true

        ending = cursor.peek(context).not_nil!
        ending.event_kind.macro_template_end?.should be_true
        ending.start_byte.should eq(closing_start)
        ending.finish_byte.should eq(closing_start + 3)
        cursor.consume(context).not_nil!.finish_byte.should eq(closing_start + 3)
        cursor.leave_macro_template
        cursor.checkpoint.macro_template_state.should be_nil
        revision.byte_size.should eq(source.bytesize)
      end
    end

    it "restores an immutable peek checkpoint and leaves after the same end span" do
      source = "prefix\nend\n"
      closing_start = MacroTemplateScannerSpecHelpers.last_end_start(source)
      _revision, cursor, context = MacroTemplateScannerSpecHelpers.open(
        source, "checkpoint-replay", closing_start + 3
      )

      initial = cursor.checkpoint
      text = cursor.peek(context).not_nil!
      text.event_kind.macro_template_text?.should be_true
      cursor.checkpoint.same?(initial).should be_true
      cursor.consume(context).not_nil!.finish_byte.should eq(closing_start)

      before_end = cursor.checkpoint
      ending = cursor.peek(context).not_nil!
      ending.event_kind.macro_template_end?.should be_true
      cursor.checkpoint.same?(before_end).should be_true
      cursor.restore(before_end)
      replay = cursor.peek(context).not_nil!
      replay.start_byte.should eq(ending.start_byte)
      replay.finish_byte.should eq(ending.finish_byte)
      replay.event_kind.should eq(ending.event_kind)
      cursor.consume(context).not_nil!.finish_byte.should eq(closing_start + 3)
      cursor.leave_macro_template
      cursor.checkpoint.macro_template_state.should be_nil
    end

    it "replays bare and indexed macro-variable events from the same checkpoint" do
      cases = {
        "bare-variable"    => {"%buffer\nend\n", false},
        "indexed-variable" => {"%buffer{0}\nend\n", true},
      }

      cases.each do |label, options|
        source = options[0]
        indexed = options[1]
        _revision, cursor, context = MacroTemplateScannerSpecHelpers.open(source, label)
        initial = cursor.checkpoint

        first = cursor.peek(context).not_nil!
        first.event_kind.macro_variable?.should be_true
        first.token_value.should eq("buffer")
        first.start_byte.should eq(0)
        first.finish_byte.should eq(indexed ? "%buffer{".bytesize : "%buffer".bytesize)
        cursor.checkpoint.same?(initial).should be_true

        cursor.restore(initial)
        replay = cursor.peek(context).not_nil!
        replay.event_kind.should eq(first.event_kind)
        replay.token_value.should eq(first.token_value)
        replay.start_byte.should eq(first.start_byte)
        replay.finish_byte.should eq(first.finish_byte)

        consumed = cursor.consume(context).not_nil!
        consumed.event_kind.macro_variable?.should be_true
        consumed.finish_byte.should eq(first.finish_byte)
        cursor.checkpoint.position.should eq(first.finish_byte)
      end
    end

    it "keeps raw host interpolation as template text around a nested output marker" do
      host_open = "#" + "{"
      macro_open = "{" + "{"
      source = "text = \"raw " + host_open + " " + macro_open + "byte}}.to_s} tail\"\nend\n"
      marker_start = source.byte_index("{{byte}}").not_nil!
      closing_start = MacroTemplateScannerSpecHelpers.last_end_start(source)
      revision, cursor, context = MacroTemplateScannerSpecHelpers.open(
        source, "raw-host-interpolation-output", closing_start + "end".bytesize
      )

      initial = cursor.checkpoint
      prefix = cursor.peek(context).not_nil!
      prefix.event_kind.macro_template_text?.should be_true
      prefix.start_byte.should eq(0)
      prefix.finish_byte.should eq(marker_start)
      String.new(revision.bytes[prefix.start_byte.to_i...prefix.finish_byte.to_i])
        .should eq(String.new(source.to_slice[0...marker_start]))
      String.new(revision.bytes[prefix.start_byte.to_i...prefix.finish_byte.to_i]).should contain("#{host_open} ")
      cursor.checkpoint.same?(initial).should be_true
      cursor.consume(context).not_nil!.finish_byte.should eq(marker_start)

      output_open = cursor.peek(context).not_nil!
      output_open.token_kind.should eq(LexTokenKind::MacroOutputOpen)
      output_open.start_byte.should eq(marker_start)
      output_open.finish_byte.should eq(marker_start + "{{".bytesize)
      cursor.checkpoint.position.should eq(marker_start)
      cursor.consume(context).not_nil!.token_kind.should eq(LexTokenKind::MacroOutputOpen)

      expression = cursor.peek(context).not_nil!
      expression.token_kind.should eq(LexTokenKind::Identifier)
      expression.token_value.should eq("byte")
      cursor.consume(context).not_nil!.token_value.should eq("byte")
      output_close = cursor.peek(context).not_nil!
      output_close.token_kind.should eq(LexTokenKind::MacroOutputClose)
      cursor.consume(context).not_nil!.finish_byte.should eq(marker_start + "{{byte}}".bytesize)

      suffix = cursor.peek(context).not_nil!
      suffix.event_kind.macro_template_text?.should be_true
      suffix.start_byte.should eq(marker_start + "{{byte}}".bytesize)
      suffix.finish_byte.should eq(closing_start)
      String.new(revision.bytes[suffix.start_byte.to_i...suffix.finish_byte.to_i])
        .should eq(String.new(source.to_slice[suffix.start_byte.to_i...suffix.finish_byte.to_i]))
      String.new(revision.bytes[suffix.start_byte.to_i...suffix.finish_byte.to_i]).should contain(".to_s} tail\"")
      cursor.consume(context).not_nil!.finish_byte.should eq(closing_start)

      ending = cursor.peek(context).not_nil!
      ending.event_kind.macro_template_end?.should be_true
      ending.start_byte.should eq(closing_start)
      cursor.consume(context).not_nil!.finish_byte.should eq(closing_start + "end".bytesize)
      cursor.leave_macro_template
      cursor.checkpoint.macro_template_state.should be_nil
    end

    it "replays a CRLF line continuation inside a template-for header" do
      source = "{% for \\\r\nbyte, i in values %}end\n"
      _revision, cursor, context = MacroTemplateScannerSpecHelpers.open(source, "for-header-continuation")

      opening = cursor.consume(context).not_nil!
      opening.token_kind.should eq(LexTokenKind::MacroControlOpen)
      opening.start_byte.should eq(0)
      opening.finish_byte.should eq(2)

      horizontal = cursor.consume(context).not_nil!
      horizontal.event_kind.trivia?.should be_true
      horizontal.trivia_kind.should eq(TriviaKind::HorizontalSpace)
      horizontal.start_byte.should eq(2)
      horizontal.finish_byte.should eq(3)

      for_keyword = cursor.consume(context).not_nil!
      for_keyword.token_kind.should eq(LexTokenKind::Keyword)
      for_keyword.token_value.should eq("for")

      horizontal = cursor.consume(context).not_nil!
      horizontal.event_kind.trivia?.should be_true
      horizontal.trivia_kind.should eq(TriviaKind::HorizontalSpace)

      continuation_start = source.index("\\\r\n").not_nil!.to_i32
      continuation_finish = continuation_start + 3
      before = cursor.checkpoint
      first = cursor.peek(context).not_nil!
      first.event_kind.trivia?.should be_true
      first.trivia_kind.should eq(TriviaKind::LineContinuation)
      first.start_byte.should eq(continuation_start)
      first.finish_byte.should eq(continuation_finish)
      cursor.checkpoint.same?(before).should be_true

      cursor.restore(before)
      replay = cursor.peek(context).not_nil!
      replay.event_kind.should eq(first.event_kind)
      replay.trivia_kind.should eq(first.trivia_kind)
      replay.start_byte.should eq(first.start_byte)
      replay.finish_byte.should eq(first.finish_byte)
      consumed = cursor.consume(context).not_nil!
      consumed.finish_byte.should eq(continuation_finish)
      cursor.checkpoint.position.should eq(continuation_finish)

      binder = cursor.peek(context).not_nil!
      binder.token_kind.should eq(LexTokenKind::Identifier)
      binder.token_value.should eq("byte")
      binder.start_byte.should eq(continuation_finish)
      binder.finish_byte.should eq(continuation_finish + "byte".bytesize)
    end

    it "reports the earliest real end even when the authenticated boundary is later" do
      source = "end\nend\n"
      later_end_start = MacroTemplateScannerSpecHelpers.last_end_start(source)
      _revision, cursor, context = MacroTemplateScannerSpecHelpers.open(
        source, "earliest-end-mismatch", later_end_start + 3
      )

      earliest = cursor.consume(context).not_nil!
      earliest.event_kind.macro_template_end?.should be_true
      earliest.start_byte.should eq(0)
      earliest.finish_byte.should eq(3)
      expect_raises(ArgumentError) { cursor.leave_macro_template }
    end

    it "returns nil at EOF when raw text has no macro end" do
      source = "raw text only"
      _revision, cursor, context = MacroTemplateScannerSpecHelpers.open(source, "missing-end")

      text = cursor.consume(context).not_nil!
      text.event_kind.macro_template_text?.should be_true
      text.finish_byte.should eq(source.bytesize)
      cursor.peek(context).should be_nil
      cursor.checkpoint.position.should eq(source.bytesize)
      cursor.checkpoint.status.should eq(LexStatus::Complete)
      cursor.checkpoint.macro_template_state.not_nil!.end_seen.should be_false
    end

    it "leaves non-heredoc shift operators eligible to close the macro" do
      source = "bits << count end\n"
      closing_start = source.index("end").not_nil!.to_i32
      _revision, cursor, context = MacroTemplateScannerSpecHelpers.open(
        source, "shift-before-end", closing_start + 3
      )

      text = cursor.consume(context).not_nil!
      text.event_kind.macro_template_text?.should be_true
      text.finish_byte.should eq(closing_start)

      ending = cursor.consume(context).not_nil!
      ending.event_kind.macro_template_end?.should be_true
      ending.start_byte.should eq(closing_start)
      ending.finish_byte.should eq(closing_start + 3)
      cursor.leave_macro_template
    end

    it "scans output markers after the heredoc delimiter on its opening line" do
      source = "call(<<-DOC, {{value}})\nbody\nDOC\nend\n"
      marker_start = source.index("{{value}}").not_nil!.to_i32
      closing_start = MacroTemplateScannerSpecHelpers.last_end_start(source)
      _revision, cursor, context = MacroTemplateScannerSpecHelpers.open(
        source, "heredoc-opener-output", closing_start + 3
      )

      text = cursor.consume(context).not_nil!
      text.event_kind.macro_template_text?.should be_true
      text.finish_byte.should eq(marker_start)

      output_open = cursor.peek(context).not_nil!
      output_open.token_kind.should eq(LexTokenKind::MacroOutputOpen)
      output_open.start_byte.should eq(marker_start)
      output_open.finish_byte.should eq(marker_start + 2)
    end

    it "does not carry an unclosed quoted heredoc header across a line break" do
      source = "call(<<-'DOC\nend\nDOC'\nend\n"
      closing_start = MacroTemplateScannerSpecHelpers.last_end_start(source)
      _revision, cursor, context = MacroTemplateScannerSpecHelpers.open(
        source, "unterminated-heredoc-header", closing_start + 3
      )

      text = cursor.consume(context).not_nil!
      text.event_kind.macro_template_text?.should be_true
      text.finish_byte.should eq(closing_start)

      ending = cursor.consume(context).not_nil!
      ending.event_kind.macro_template_end?.should be_true
      ending.start_byte.should eq(closing_start)
      cursor.leave_macro_template
    end

    it "fails closed on multiple queued heredocs" do
      heredocs = "call(<<-FIRST, <<-SECOND)\nfirst\nFIRST\nsecond\nSECOND\nend\n"

      _revision, cursor, context = MacroTemplateScannerSpecHelpers.open(heredocs, "multiple-heredocs")
      first = cursor.consume(context).not_nil!
      first.event_kind.macro_template_text?.should be_true

      unsupported = cursor.consume(context).not_nil!
      unsupported.event_kind.unsupported?.should be_true
      unsupported.unsupported_kind.should eq(LexUnsupportedKind::Syntax)
      cursor.checkpoint.status.should eq(LexStatus::UnsupportedSyntax)
    end
  end
end
