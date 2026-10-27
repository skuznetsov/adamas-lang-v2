require "../spec_helper"

module AdamasV2
  private class MacroScannerCheckpointSpecHelpers
    def self.revision(source : String, label : String) : SourceRevision
      SourceRevision.capture(
        SourceUnitKey.new("macro-scanner-checkpoint", "mem://macro-scanner-checkpoint/#{label}", "root"),
        source.to_slice
      )
    end

    def self.text(revision : SourceRevision, span : SourceSpan) : String
      span.validate_for!(revision)
      String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
    end

    def self.signature(candidate : LexScanCandidate) : String
      token_kind = candidate.token_kind.try(&.to_s) || "-"
      token_value = candidate.token_value || "-"
      "#{candidate.event_kind}|#{token_kind}|#{candidate.start_byte}|#{candidate.finish_byte}|#{token_value}"
    end

    def self.consume_output_identifier(
      cursor : LexScanCursor,
      context : LexScanContext,
      name : String,
    ) : Array(String)
      signatures = [] of String
      expected = [LexTokenKind::MacroOutputOpen, LexTokenKind::Identifier, LexTokenKind::MacroOutputClose]
      expected.each_with_index do |kind, index|
        before = cursor.checkpoint
        candidate = cursor.peek(context).not_nil!
        cursor.checkpoint.same?(before).should be_true
        candidate.token_kind.should eq(kind)
        if index == 1
          candidate.token_value.should eq(name)
        end
        consumed = cursor.consume(context).not_nil!
        signature(consumed).should eq(signature(candidate))
        signatures << signature(consumed)
      end
      cursor.checkpoint.macro_frames.empty?.should be_true
      signatures
    end

    def self.consume_through_output_close(cursor : LexScanCursor, context : LexScanContext) : Array(String)
      signatures = [] of String
      right_brace_count = 0

      loop do
        before_peek = cursor.checkpoint
        candidate = cursor.peek(context).not_nil!
        cursor.checkpoint.same?(before_peek).should be_true

        if candidate.token_kind == LexTokenKind::RightBrace
          frame = cursor.checkpoint.macro_frames.top?.not_nil!
          frame.kind.should eq(LexMacroFrameKind::Output)
          frame.delimiters_empty?.should be_false
        elsif candidate.token_kind == LexTokenKind::MacroOutputClose
          frame = cursor.checkpoint.macro_frames.top?.not_nil!
          frame.kind.should eq(LexMacroFrameKind::Output)
          frame.delimiters_empty?.should be_true
        end

        consumed = cursor.consume(context).not_nil!
        signature(consumed).should eq(signature(candidate))
        signatures << signature(consumed)

        if candidate.token_kind == LexTokenKind::RightBrace
          right_brace_count += 1
          frame = cursor.checkpoint.macro_frames.top?.not_nil!
          frame.delimiters_empty?.should eq(right_brace_count == 2)
        elsif candidate.token_kind == LexTokenKind::MacroOutputClose
          cursor.checkpoint.macro_frames.empty?.should be_true
          break
        end
      end

      right_brace_count.should eq(2)
      signatures
    end

    def self.consume_macro_suffix_to_sibling(cursor : LexScanCursor, context : LexScanContext) : Array(String)
      signatures = [] of String
      saw_macro_close = false
      saw_interpolation_close = false
      saw_string_close = false

      loop do
        before_peek = cursor.checkpoint
        candidate = cursor.peek(context).not_nil!
        cursor.checkpoint.same?(before_peek).should be_true

        if candidate.token_kind == LexTokenKind::MacroOutputClose
          saw_macro_close.should be_false
          candidate.start_byte.should eq(9)
          candidate.finish_byte.should eq(11)
          frame = cursor.checkpoint.macro_frames.top?.not_nil!
          frame.kind.should eq(LexMacroFrameKind::Output)
          frame.delimiters_empty?.should be_true
        elsif candidate.event_kind == LexScanCandidateKind::InterpolationClose
          saw_macro_close.should be_true
          saw_interpolation_close.should be_false
          candidate.start_byte.should eq(12)
          candidate.finish_byte.should eq(13)
        elsif candidate.event_kind == LexScanCandidateKind::StringClose
          saw_interpolation_close.should be_true
          saw_string_close.should be_false
          candidate.start_byte.should eq(13)
          candidate.finish_byte.should eq(14)
        elsif candidate.token_kind == LexTokenKind::Identifier && candidate.token_value == "y"
          saw_string_close.should be_true
          candidate.start_byte.should eq(15)
          candidate.finish_byte.should eq(16)
        end

        consumed = cursor.consume(context).not_nil!
        signature(consumed).should eq(signature(candidate))
        signatures << signature(consumed)

        if candidate.token_kind == LexTokenKind::MacroOutputClose
          saw_macro_close = true
          cursor.checkpoint.macro_frames.empty?.should be_true
        elsif candidate.event_kind == LexScanCandidateKind::InterpolationClose
          saw_interpolation_close = true
          cursor.restore(before_peek)
          cursor.checkpoint.same?(before_peek).should be_true
          replay = cursor.peek(context).not_nil!
          signature(replay).should eq(signature(candidate))
          cursor.consume(context).not_nil!.event_kind.should eq(LexScanCandidateKind::InterpolationClose)
        elsif candidate.event_kind == LexScanCandidateKind::StringClose
          saw_string_close = true
        elsif candidate.token_kind == LexTokenKind::Identifier && candidate.token_value == "y"
          break
        end
      end

      saw_macro_close.should be_true
      saw_interpolation_close.should be_true
      saw_string_close.should be_true
      signatures
    end
  end

  describe "macro scanner checkpoints" do
    it "replays nested macro output and the raw host suffix from an active host checkpoint" do
      host_open = "#" + "{"
      macro_open = "{" + "{"
      macro_close = "}" + "}"
      source = "text = \"raw " + host_open + " " + macro_open + "byte" + macro_close + ".to_s} tail\"\nend\n"
      final_end = source.byte_index("end\n").not_nil!
      marker = source.byte_index("{{byte}}").not_nil!
      revision = MacroScannerCheckpointSpecHelpers.revision(source, "raw-host-active-replay")
      cursor = LexScanCursor.new(revision, LexScanUse::ParserDemand)
      context = LexScanContext.new(LexScanDecision::Legacy)
      cursor.enter_macro_template(final_end + "end".bytesize)

      raw_prefix = cursor.peek(context).not_nil!
      raw_prefix.event_kind.macro_template_text?.should be_true
      raw_prefix.finish_byte.should eq(marker)
      cursor.checkpoint.position.should eq(0)
      cursor.consume(context).not_nil!.finish_byte.should eq(marker)
      active_host = cursor.checkpoint
      active_host.position.should eq(marker)
      active_host.macro_template_state.should_not be_nil

      first_output = MacroScannerCheckpointSpecHelpers.consume_output_identifier(cursor, context, "byte")
      before_suffix = cursor.checkpoint
      raw_suffix = cursor.peek(context).not_nil!
      raw_suffix.event_kind.macro_template_text?.should be_true
      raw_suffix_sig = MacroScannerCheckpointSpecHelpers.signature(raw_suffix)
      suffix_text = String.new(revision.bytes[raw_suffix.start_byte.to_i...raw_suffix.finish_byte.to_i])
      suffix_text.should contain(".to_s} tail\"")
      raw_suffix.finish_byte.should eq(final_end)
      cursor.checkpoint.same?(before_suffix).should be_true
      cursor.consume(context).not_nil!

      cursor.restore(active_host)
      cursor.checkpoint.same?(active_host).should be_true
      replayed_output = MacroScannerCheckpointSpecHelpers.consume_output_identifier(cursor, context, "byte")
      replayed_output.should eq(first_output)
      before_replayed_suffix = cursor.checkpoint
      replayed_suffix = cursor.peek(context).not_nil!
      replayed_suffix.event_kind.macro_template_text?.should be_true
      MacroScannerCheckpointSpecHelpers.signature(replayed_suffix).should eq(raw_suffix_sig)
      cursor.checkpoint.same?(before_replayed_suffix).should be_true
      cursor.consume(context).not_nil!.finish_byte.should eq(final_end)

      macro_end = cursor.consume(context).not_nil!
      macro_end.event_kind.macro_template_end?.should be_true
      macro_end.start_byte.should eq(final_end)
      cursor.leave_macro_template
      cursor.checkpoint.macro_template_state.should be_nil
      first_output.size.should eq(3)
    end

    it "keeps parser-demand lookahead reversible and restores nested scan modes after abort" do
      revision = MacroScannerCheckpointSpecHelpers.revision("{{ x }}", "lookahead")
      cursor = TokenCursor.new(revision)
      original_context = cursor.context
      checkpoint = cursor.committed_checkpoint
      first = cursor.raw_item_at(0).not_nil!
      first.span.start_byte.should eq(0_i64)
      cursor.committed_checkpoint.same?(checkpoint).should be_true

      expect_raises(ParserAbort) do
        cursor.with_decision(LexScanDecision::TypeSyntax) do
          type_view = cursor.raw_item_at(0).not_nil!
          type_view.span.start_byte.should eq(0_i64)
          cursor.committed_checkpoint.same?(checkpoint).should be_true

          cursor.with_decision(LexScanDecision::TypeColon) do
            colon_view = cursor.raw_item_at(0).not_nil!
            colon_view.span.start_byte.should eq(0_i64)
            cursor.committed_checkpoint.same?(checkpoint).should be_true
          end
          cursor.decision.should eq(LexScanDecision::TypeSyntax)
          raise ParserAbort.new(
            ParseStatus::Unsupported,
            ParseIssue.new(ParseIssueCode::UnsupportedSyntax, "macro scanner mode restoration probe", SourceSpan.new(revision, 0_i64, 1_i64))
          )
        end
      end

      cursor.context.should eq(original_context)
      cursor.decision.should eq(LexScanDecision::Legacy)
      cursor.committed_checkpoint.same?(checkpoint).should be_true
      restored = cursor.raw_item_at(0).not_nil!
      restored.span.start_byte.should eq(first.span.start_byte)
      restored.span.end_byte.should eq(first.span.end_byte)
      restored.span.end_byte.should be > 0_i64
    end

    it "keeps the legacy eager Lexer fail-closed for both macro openers" do
      {"{% x %}", "{{ x }}"}.each_with_index do |source, index|
        revision = MacroScannerCheckpointSpecHelpers.revision(source, "legacy-#{index}")
        lexed = Lexer.new(revision).lex
        lexed.status.should eq(LexStatus::UnsupportedSyntax)
        lexed.reconstruct(revision).should eq(source.to_slice)
      end
    end

    it "restores active macro delimiter state and invalidates buffered lookahead" do
      source = "{{ {1 => {2, 3}} }}\n"
      revision = MacroScannerCheckpointSpecHelpers.revision(source, "nested-delimiter-replay")
      cursor = LexScanCursor.new(revision, LexScanUse::ParserDemand)
      context = LexScanContext.new(
        LexScanDecision::DelimitedListIndex,
        ternary_delimiters_enabled: true,
        brace_call_block_tokens_enabled: true,
        floor_division_tokens_enabled: true,
        symbol_literals_enabled: true,
        common_brace_fat_arrow_tokens_enabled: true,
      )

      initial = cursor.checkpoint
      opener = cursor.peek(context).not_nil!
      opener.token_kind.should eq(LexTokenKind::MacroOutputOpen)
      opener.start_byte.should eq(0)
      opener.finish_byte.should eq(2)
      cursor.checkpoint.same?(initial).should be_true
      cursor.consume(context).not_nil!.token_kind.should eq(LexTokenKind::MacroOutputOpen)

      open_frame = cursor.checkpoint.macro_frames.top?.not_nil!
      open_frame.kind.should eq(LexMacroFrameKind::Output)
      open_frame.delimiters_empty?.should be_true

      loop do
        candidate = cursor.peek(context).not_nil!
        break if candidate.token_kind == LexTokenKind::LeftBrace
        cursor.consume(context).should_not be_nil
      end

      before_outer_brace = cursor.checkpoint
      outer_brace = cursor.peek(context).not_nil!
      outer_brace.token_kind.should eq(LexTokenKind::LeftBrace)
      cursor.checkpoint.same?(before_outer_brace).should be_true
      cursor.consume(context).not_nil!.token_kind.should eq(LexTokenKind::LeftBrace)

      inside_outer_brace = cursor.checkpoint
      active_frame = inside_outer_brace.macro_frames.top?.not_nil!
      active_frame.kind.should eq(LexMacroFrameKind::Output)
      active_frame.delimiters_empty?.should be_false

      cached_next = cursor.peek(context).not_nil!
      cursor.checkpoint.same?(inside_outer_brace).should be_true
      cursor.restore(inside_outer_brace)
      cursor.checkpoint.same?(inside_outer_brace).should be_true
      replayed_next = cursor.peek(context).not_nil!
      MacroScannerCheckpointSpecHelpers.signature(replayed_next).should eq(
        MacroScannerCheckpointSpecHelpers.signature(cached_next)
      )
      cursor.checkpoint.same?(inside_outer_brace).should be_true

      first_suffix = MacroScannerCheckpointSpecHelpers.consume_through_output_close(cursor, context)
      cursor.checkpoint.macro_frames.empty?.should be_true
      cursor.restore(inside_outer_brace)
      replayed_suffix = MacroScannerCheckpointSpecHelpers.consume_through_output_close(cursor, context)
      replayed_suffix.should eq(first_suffix)
      cursor.checkpoint.macro_frames.empty?.should be_true
    end

    it "keeps the output frame active across nested string interpolation" do
      source = "{{ \"\#{x}\" }}"
      revision = MacroScannerCheckpointSpecHelpers.revision(source, "interpolation-frame")
      cursor = LexScanCursor.new(revision, LexScanUse::ParserDemand)
      context = LexScanContext.new(LexScanDecision::Legacy)

      opener = cursor.peek(context).not_nil!
      opener.token_kind.should eq(LexTokenKind::MacroOutputOpen)
      cursor.consume(context).not_nil!
      cursor.checkpoint.macro_frames.top?.not_nil!.kind.should eq(LexMacroFrameKind::Output)

      interpolation_open : LexScanCandidate? = nil
      loop do
        before_peek = cursor.checkpoint
        candidate = cursor.peek(context).not_nil!
        cursor.checkpoint.same?(before_peek).should be_true
        if candidate.event_kind == LexScanCandidateKind::InterpolationOpen
          interpolation_open = candidate
          break
        end
        cursor.consume(context).should_not be_nil
      end

      marker = interpolation_open.not_nil!
      marker.start_byte.should eq(4)
      marker.finish_byte.should eq(6)
      cursor.consume(context).not_nil!.event_kind.should eq(LexScanCandidateKind::InterpolationOpen)
      frame = cursor.checkpoint.macro_frames.top?.not_nil!
      frame.kind.should eq(LexMacroFrameKind::Output)
      frame.delimiters_empty?.should be_true

      identifier = cursor.peek(context).not_nil!
      identifier.token_kind.should eq(LexTokenKind::Identifier)
      identifier.token_value.should eq("x")
      identifier.start_byte.should eq(6)
      identifier.finish_byte.should eq(7)
      cursor.consume(context).not_nil!.token_kind.should eq(LexTokenKind::Identifier)

      interpolation_close = cursor.peek(context).not_nil!
      interpolation_close.event_kind.should eq(LexScanCandidateKind::InterpolationClose)
      interpolation_close.start_byte.should eq(7)
      interpolation_close.finish_byte.should eq(8)
      cursor.consume(context).not_nil!.event_kind.should eq(LexScanCandidateKind::InterpolationClose)
      cursor.checkpoint.macro_frames.top?.not_nil!.kind.should eq(LexMacroFrameKind::Output)

      string_close = cursor.peek(context).not_nil!
      string_close.event_kind.should eq(LexScanCandidateKind::StringClose)
      string_close.start_byte.should eq(8)
      cursor.consume(context).not_nil!.event_kind.should eq(LexScanCandidateKind::StringClose)

      loop do
        close = cursor.peek(context).not_nil!
        break if close.token_kind == LexTokenKind::MacroOutputClose
        cursor.consume(context).should_not be_nil
      end
      close = cursor.peek(context).not_nil!
      close.start_byte.should eq(10)
      close.finish_byte.should eq(12)
      cursor.checkpoint.macro_frames.top?.not_nil!.kind.should eq(LexMacroFrameKind::Output)
      cursor.consume(context).not_nil!.token_kind.should eq(LexTokenKind::MacroOutputClose)
      cursor.checkpoint.macro_frames.empty?.should be_true
    end

    it "replays a macro close inside an active interpolation before its own closers and sibling" do
      source = "\"\#{ {{ x }} }\"\ny\n"
      revision = MacroScannerCheckpointSpecHelpers.revision(source, "macro-close-inside-host-interpolation")
      cursor = LexScanCursor.new(revision, LexScanUse::ParserDemand)
      context = LexScanContext.new(LexScanDecision::Legacy)

      string_open = cursor.peek(context).not_nil!
      string_open.event_kind.should eq(LexScanCandidateKind::StringOpen)
      string_open.start_byte.should eq(0)
      string_open.finish_byte.should eq(1)
      cursor.consume(context).not_nil!.event_kind.should eq(LexScanCandidateKind::StringOpen)

      interpolation_open = cursor.peek(context).not_nil!
      interpolation_open.event_kind.should eq(LexScanCandidateKind::InterpolationOpen)
      interpolation_open.start_byte.should eq(1)
      interpolation_open.finish_byte.should eq(3)
      cursor.consume(context).not_nil!.event_kind.should eq(LexScanCandidateKind::InterpolationOpen)

      interpolation_space = cursor.peek(context).not_nil!
      interpolation_space.event_kind.should eq(LexScanCandidateKind::Trivia)
      interpolation_space.trivia_kind.should eq(TriviaKind::HorizontalSpace)
      interpolation_space.start_byte.should eq(3)
      interpolation_space.finish_byte.should eq(4)
      cursor.consume(context).not_nil!.trivia_kind.should eq(TriviaKind::HorizontalSpace)

      macro_open = cursor.peek(context).not_nil!
      macro_open.token_kind.should eq(LexTokenKind::MacroOutputOpen)
      macro_open.start_byte.should eq(4)
      macro_open.finish_byte.should eq(6)
      cursor.consume(context).not_nil!.token_kind.should eq(LexTokenKind::MacroOutputOpen)

      macro_body_space = cursor.peek(context).not_nil!
      macro_body_space.event_kind.should eq(LexScanCandidateKind::Trivia)
      macro_body_space.trivia_kind.should eq(TriviaKind::HorizontalSpace)
      macro_body_space.start_byte.should eq(6)
      macro_body_space.finish_byte.should eq(7)
      cursor.consume(context).not_nil!.trivia_kind.should eq(TriviaKind::HorizontalSpace)

      variable = cursor.peek(context).not_nil!
      variable.token_kind.should eq(LexTokenKind::Identifier)
      variable.token_value.should eq("x")
      variable.start_byte.should eq(7)
      variable.finish_byte.should eq(8)
      cursor.consume(context).not_nil!.token_kind.should eq(LexTokenKind::Identifier)

      loop do
        candidate = cursor.peek(context).not_nil!
        break if candidate.token_kind == LexTokenKind::MacroOutputClose
        frame = cursor.checkpoint.macro_frames.top?.not_nil!
        frame.kind.should eq(LexMacroFrameKind::Output)
        cursor.consume(context).should_not be_nil
      end

      before_macro_close = cursor.checkpoint
      active_interpolation = before_macro_close.string_frames.top?.not_nil!
      active_interpolation.mode.to_s.should eq("InterpolationCode")
      active_interpolation.opening_byte.should eq(1)
      first_close = cursor.peek(context).not_nil!
      first_close.token_kind.should eq(LexTokenKind::MacroOutputClose)
      first_close.start_byte.should eq(9)
      first_close.finish_byte.should eq(11)
      cursor.checkpoint.same?(before_macro_close).should be_true
      first_suffix = MacroScannerCheckpointSpecHelpers.consume_macro_suffix_to_sibling(cursor, context)
      cursor.checkpoint.macro_frames.empty?.should be_true
      cursor.checkpoint.string_frames.empty?.should be_true

      cursor.restore(before_macro_close)
      cursor.checkpoint.same?(before_macro_close).should be_true
      replayed_suffix = MacroScannerCheckpointSpecHelpers.consume_macro_suffix_to_sibling(cursor, context)
      replayed_suffix.should eq(first_suffix)
      cursor.checkpoint.macro_frames.empty?.should be_true
      cursor.checkpoint.string_frames.empty?.should be_true
    end

    it "restores ordinary string and nested brace scanning after a parsed macro" do
      source = "{{ x }}\n\"{{ ordinary }}\"\n{1, {2, 3}}\n"
      revision = MacroScannerCheckpointSpecHelpers.revision(source, "ordinary-after-macro")
      result = Parser.new(revision).parse
      detail = result.issue.try { |issue| "#{issue.code}: #{issue.message}" }
      result.status.should eq(ParseStatus::Complete), detail
      result.issue.should be_nil

      tree = result.tree.not_nil!
      root = tree.resolve(tree.root)
      root.kind.to_s.should eq("Expressions")
      root.children.size.should eq(3)

      first = tree.resolve(root.children[0])
      first.kind.to_s.should eq("MacroOutputExpression")
      second = tree.resolve(root.children[1])
      second.kind.to_s.should eq("StringLiteral")
      MacroScannerCheckpointSpecHelpers.text(revision, second.span).should eq("\"{{ ordinary }}\"")

      outer_tuple = tree.resolve(root.children[2])
      outer_tuple.kind.to_s.should eq("TupleLiteral")
      MacroScannerCheckpointSpecHelpers.text(revision, outer_tuple.span).should eq("{1, {2, 3}}")
      inner_tuple = tree.nodes.find do |node|
        node.kind.to_s == "TupleLiteral" && node.span.start_byte > outer_tuple.span.start_byte
      end
      inner_tuple.should_not be_nil
      MacroScannerCheckpointSpecHelpers.text(revision, inner_tuple.not_nil!.span).should eq("{2, 3}")
    end

    it "keeps the live scanner implementation within the candidate parser slice" do
      source = File.read("src/adamas_v2/frontend/lex_scan_candidate.cr")
      revision = MacroScannerCheckpointSpecHelpers.revision(source, "live-scanner-source")
      result = Parser.new(revision).parse
      detail = result.issue.try { |issue| "#{issue.code}: #{issue.message}" }

      result.status.should eq(ParseStatus::Complete), detail
      result.issue.should be_nil
    end
  end
end
