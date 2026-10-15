require "../spec_helper"

private def break_next_parse(source : String, label : String = "case") : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("break-next-spec", "mem://break-next/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def break_next_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def break_next_assert_unsupported(source : String, needle : String, label : String) : Nil
  result = break_next_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
  result.tree.should be_nil
  result.root.should be_nil
  issue = result.issue.not_nil!
  issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  issue.range.should be_a(AdamasV2::SourceSpan)
  break_next_text(result, issue.range.as(AdamasV2::SourceSpan)).should eq(needle), "#{label}: #{issue.message}"
end

private def break_next_assert_callback_placement(body : String, label : String) : Nil
  indented_body = body.lines.map { |line| "      #{line}" }.join
  source = "class BreakNextCallbackPlacement#{label.gsub(/[^A-Za-z0-9]/, "")}\n" +
           "  def run\n    receiver = 1\n    result = 0\n#{indented_body}\n    result\n  end\nend\n"
  result = break_next_parse(source, "callback-placement-#{label}")
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  tree = result.tree.not_nil!
  tree.nodes.count(&.kind.next?).should eq(1)
  tree.nodes.find(&.kind.call_with_block?).should_not be_nil
end

describe "method statement Break and Next syntax" do
  it "publishes zero- and one-value transfer nodes with exact source-owned spans and no extra fields" do
    source = <<-CRYSTAL
      class BreakNextValueProbe
        def run
          value = 9
          break
          next value
          break 12_i64
        end
      end
      CRYSTAL

    result = break_next_parse(source, "value-shapes")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    transfers = tree.nodes.select { |node| node.kind.in?(AdamasV2::SyntaxNodeKind::Break, AdamasV2::SyntaxNodeKind::Next) }
    transfers.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::Break,
      AdamasV2::SyntaxNodeKind::Next,
      AdamasV2::SyntaxNodeKind::Break,
    ])
    transfers.map { |node| break_next_text(result, node.span) }.should eq(["break", "next value", "break 12_i64"])
    transfers.map { |node| node.children.size }.should eq([0, 1, 1])
    transfers.each do |node|
      node.name.should be_nil
      node.value.should be_nil
      node.integer_literal.should be_nil
      node.call_form.should be_nil
      node.name_span.should be_nil
      node.end_span.should be_nil
      node.header_span.should be_nil
      node.block_parameters.should be_empty
      node.path_is_absolute.should be_false
      node.is_struct.should be_false
      node.is_abstract.should be_false
      node.visibility.should be_nil
      node.span.validate_for!(result.revision)
    end
    valued = tree.resolve(transfers.last.children.first)
    valued.kind.number_literal?.should be_true
    valued.integer_literal.not_nil!.kind.decimal?.should be_true
    valued.integer_literal.not_nil!.raw_spelling.should eq("12_i64")
  end

  it "keeps comma tuples and splat transfer values outside the one-expression boundary" do
    tuple = "class BreakNextTupleProbe\n  def run\n    break 1, 2\n  end\nend\n"
    break_next_assert_unsupported(tuple, ",", "tuple-value")

    splat = "class BreakNextSplatProbe\n  def run\n    next *values\n  end\nend\n"
    break_next_assert_unsupported(splat, "*", "splat-value")
  end

  it "keeps postfix Break/Next on the then edge with their own keyword-through-value spans" do
    source = <<-CRYSTAL
      class BreakNextPostfixProbe
        def run
          break 4 if true
          next unless false
        end
      end
      CRYSTAL

    result = break_next_parse(source, "postfix")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    controls = tree.nodes.select { |node| node.kind.in?(AdamasV2::SyntaxNodeKind::If, AdamasV2::SyntaxNodeKind::Unless) }
    controls.size.should eq(2)
    transfers = controls.map { |control| tree.resolve(control.children[1]) }
    transfers.map(&.kind).should eq([AdamasV2::SyntaxNodeKind::Break, AdamasV2::SyntaxNodeKind::Next])
    transfers.map { |node| break_next_text(result, node.span) }.should eq(["break 4", "next"])
    controls.each do |control|
      control.end_span.should be_nil
      tree.resolve(control.children[2]).kind.nop?.should be_true
    end
    controls.map { |node| break_next_text(result, node.span) }.should eq(["break 4 if true", "next unless false"])
  end

  it "admits nested loop and control body statements and the authenticated direct-self Case arm" do
    receiver_free = <<-CRYSTAL
      class BreakNextNestedProbe
        def run
          i = 0
          while i < 3
            if i == 1
              break 7
            else
              unless i == 0
                next
              end
            end
            i = i + 1
          end
          i
        end
      end
      CRYSTAL
    result = break_next_parse(receiver_free, "nested-controls")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.tree.not_nil!.nodes.count { |node| node.kind.in?(AdamasV2::SyntaxNodeKind::Break, AdamasV2::SyntaxNodeKind::Next) }.should eq(2)

    direct_self = <<-CRYSTAL
      class BreakNextSelfCaseProbe
        def self.route(value : Int32) : Int32
          case value
          when 0
            next 4
          else
            0
          end
        end
      end
      CRYSTAL
    self_result = break_next_parse(direct_self, "self-case")
    self_result.status.should eq(AdamasV2::ParseStatus::Complete), self_result.issue.try(&.message)
    self_tree = self_result.tree.not_nil!
    self_tree.nodes.count(&.kind.next?).should eq(1)
    self_tree.nodes.find(&.kind.method_self_receiver?).should_not be_nil
  end

  it "admits callback-body transfers in receiver methods and measured callback expression placements" do
    receiver_callback = <<-CRYSTAL
      class BreakNextSelfCallbackProbe
        def self.inspect(spelling : String) : Int32
          spelling.each_byte do
            next
          end
          0
        end
      end
      CRYSTAL
    callback_result = break_next_parse(receiver_callback, "self-callback")
    callback_result.status.should eq(AdamasV2::ParseStatus::Complete), callback_result.issue.try(&.message)
    callback_tree = callback_result.tree.not_nil!
    callback_tree.nodes.count(&.kind.next?).should eq(1)
    callback_tree.nodes.find(&.kind.call_with_block?).should_not be_nil

    assign_rhs = <<-CRYSTAL
      class BreakNextAssignmentCallbackProbe
        def run
          receiver = 1
          result = receiver.tap do
            next
          end
          result
        end
      end
      CRYSTAL
    assignment_result = break_next_parse(assign_rhs, "callback-assignment-rhs")
    assignment_result.status.should eq(AdamasV2::ParseStatus::Complete), assignment_result.issue.try(&.message)
    assignment_tree = assignment_result.tree.not_nil!
    assignment_tree.nodes.count(&.kind.next?).should eq(1)
    assignment = assignment_tree.nodes.find { |node| node.kind.assign? && assignment_tree.resolve(node.children.last).kind.call_with_block? }
    assignment.should_not be_nil

    not_operator = <<-CRYSTAL
      class BreakNextNotCallbackProbe
        def run
          !receiver.call do
            next
          end + 1
        end
      end
      CRYSTAL
    not_result = break_next_parse(not_operator, "callback-not-operator-left")
    not_result.status.should eq(AdamasV2::ParseStatus::Complete), not_result.issue.try(&.message)
    not_result.tree.not_nil!.nodes.count(&.kind.next?).should eq(1)
  end

  it "keeps callback transfers on the measured Not, assignment, and postfix-condition paths" do
    {
      {"direct-not", "!receiver.call do\n  next\nend"},
      {"repeated-not", "!!receiver.call do\n  next\nend"},
      {"not-assignment-rhs", "result = !receiver.call do\n  next\nend"},
      {"if-bare-condition", "0 if receiver.call do\n  next\nend"},
      {"if-not-condition", "0 if !receiver.call do\n  next\nend"},
      {"unless-bare-condition", "0 unless receiver.call do\n  next\nend"},
      {"unless-not-condition", "0 unless !receiver.call do\n  next\nend"},
    }.each do |label, body|
      break_next_assert_callback_placement(body, label)
    end

    after_block = <<-CRYSTAL
      class BreakNextCallbackPostfixAfterBlockProbe
        def run
          receiver = 1
          receiver.call do
            next
          end if true
        end
      end
      CRYSTAL
    break_next_assert_unsupported(after_block, "if", "postfix-after-callback-block")
  end

  it "admits a transfer in the first method when a later method follows" do
    source = <<-CRYSTAL
      class BreakNextMultipleMethodProbe
        def first
          next
        end

        def second
          1
        end
      end
      CRYSTAL
    result = break_next_parse(source, "first-of-two-methods")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    methods = tree.nodes.select(&.kind.method_def?)
    methods.map(&.name).should eq(["first", "second"])
    tree.nodes.count(&.kind.next?).should eq(1)
  end

  it "does not reinterpret adjacent operators as transfer values" do
    {
      "break+1", "break-1", "next+1", "next-1",
      "break + 1", "break - 1", "next + 1", "next - 1",
    }.each_with_index do |snippet, index|
      keyword = snippet.starts_with?("break") ? "break" : "next"
      operator = snippet.includes?("+") ? "+" : "-"
      source = "class BreakNextAdjacentOperatorProbe#{index}\n  def run\n    #{snippet}\n  end\nend\n"
      break_next_assert_unsupported(source, operator, "adjacent-operator-#{index}")
    end
  end

  it "does not treat an adjacent literal or delimiter as a transfer argument" do
    {
      {"break\"value\"", "\"value\""},
      {"break::Value", "::"},
    }.each_with_index do |(snippet, expected), index|
      source = "class BreakNextAdjacentPayloadProbe#{index}\n  def run\n    #{snippet}\n  end\nend\n"
      break_next_assert_unsupported(source, expected, "adjacent-payload-#{index}")
    end
  end

  it "preserves whitespace-separated signed transfer values" do
    {
      {"break +1", AdamasV2::SyntaxNodeKind::Break, "+1"},
      {"break -1", AdamasV2::SyntaxNodeKind::Break, "-1"},
      {"next +1", AdamasV2::SyntaxNodeKind::Next, "+1"},
      {"next -1", AdamasV2::SyntaxNodeKind::Next, "-1"},
      {"break\t+1", AdamasV2::SyntaxNodeKind::Break, "+1"},
      {"next\t-1", AdamasV2::SyntaxNodeKind::Next, "-1"},
    }.each_with_index do |(snippet, kind, signed_value), index|
      source = "class BreakNextSpacedSignProbe#{index}\n  def run\n    #{snippet}\n  end\nend\n"
      result = break_next_parse(source, "spaced-sign-#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      transfer = tree.nodes.find { |node| node.kind == kind }.not_nil!
      transfer.children.size.should eq(1)
      value = tree.resolve(transfer.children.first)
      value.kind.number_literal?.should be_true
      break_next_text(result, value.span).should eq(signed_value)
      value.value.should eq(signed_value)
    end
  end

  it "fails closed on parenthesized transfer values until their exact Pin shape is represented" do
    {"break(1)", "break (1)", "next(1)", "next (1)"}.each_with_index do |snippet, index|
      source = "class BreakNextParenthesizedProbe#{index}\n  def run\n    #{snippet}\n  end\nend\n"
      break_next_assert_unsupported(source, "(", "parenthesized-transfer-#{index}")
    end
  end

  it "keeps bare receiver roots and unmeasured callback parents outside the transfer owner slice" do
    direct_self = "class BreakNextBareSelfProbe\n  def self.run : Int32\n    break\n  end\nend\n"
    break_next_assert_unsupported(direct_self, "break", "bare-self")

    nested_self = "class BreakNextNestedSelfProbe\n  def self.run : Int32\n    if true\n      next\n    end\n  end\nend\n"
    break_next_assert_unsupported(nested_self, "next", "nested-self-without-loop")

    callback_argument = <<-CRYSTAL
      class BreakNextCallbackArgumentProbe
        def run
          receiver = 1
          consume(receiver.tap do
            next
          end)
        end
      end
      CRYSTAL
    argument_result = break_next_parse(callback_argument, "callback-call-argument")
    argument_result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    argument_result.tree.should be_nil
    argument_result.root.should be_nil
    argument_result.issue.not_nil!.message.should contain("call argument form is outside the SourceSpan slice")

    callback_assignment_lhs = <<-CRYSTAL
      class BreakNextCallbackAssignmentLhsProbe
        def run
          receiver = 1
          receiver.tap do
            next
          end = 1
        end
      end
      CRYSTAL
    break_next_assert_unsupported(callback_assignment_lhs, "=", "callback-assignment-lhs")
  end

  it "preserves no-tree refusals outside the admitted owner and admits Return inside While" do
    break_next_assert_unsupported("break\n", "break", "top-level")
    function_source = "def break_next_function\n  next\nend\n"
    function_result = break_next_parse(function_source, "function-body")
    function_result.status.should_not eq(AdamasV2::ParseStatus::Complete)
    function_result.tree.should be_nil
    function_result.root.should be_nil

    return_source = <<-CRYSTAL
      class BreakNextReturnGuardProbe
        def run
          while true
            return 1
          end
        end
      end
      CRYSTAL
    return_result = break_next_parse(return_source, "return-in-loop")
    return_result.status.should eq(AdamasV2::ParseStatus::Complete), return_result.issue.try(&.message)
    return_tree = return_result.tree.not_nil!
    return_tree.nodes.count(&.kind.return?).should eq(1)
    return_tree.nodes.count(&.kind.while?).should eq(1)
  end

  it "rejects source-shaped transfer nodes grafted into an unowned root sequence" do
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("break-next-spec", "mem://break-next/forged-root", "root"),
      "break; next".to_slice
    )
    arena = AdamasV2::SyntaxArenaBuilder.new(revision, AdamasV2::ParseBudget.new)
    break_ref = arena.append(AdamasV2::SyntaxNodeKind::Break, AdamasV2::SourceSpan.new(revision, 0_i64, 5_i64))
    next_ref = arena.append(AdamasV2::SyntaxNodeKind::Next, AdamasV2::SourceSpan.new(revision, 7_i64, 11_i64))
    root = arena.append(
      AdamasV2::SyntaxNodeKind::Expressions,
      AdamasV2::SourceSpan.new(revision, 0_i64, 11_i64),
      children: [break_ref, next_ref]
    )

    error = expect_raises(ArgumentError) { arena.finish(root) }
    error.message.not_nil!.should contain("Break/Next requires an authenticated method statement, loop body, or callback body owner")
  end

  it "rejects forged transfer payload metadata even when source tokens and spans match" do
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("break-next-spec", "mem://break-next/forged-payload", "root"),
      "break".to_slice
    )
    arena = AdamasV2::SyntaxArenaBuilder.new(revision, AdamasV2::ParseBudget.new)
    root = arena.append(
      AdamasV2::SyntaxNodeKind::Break,
      AdamasV2::SourceSpan.new(revision, 0_i64, 5_i64),
      name: "forged"
    )

    error = expect_raises(ArgumentError) { arena.finish(root) }
    error.message.not_nil!.should contain("Break requires an optional value and exact keyword-through-value span")
  end
end
