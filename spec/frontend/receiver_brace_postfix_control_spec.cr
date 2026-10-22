require "../spec_helper"

private def receiver_brace_postfix_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("receiver-brace-postfix-#{label}", "mem://receiver-brace-postfix/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def receiver_brace_postfix_text(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def receiver_brace_postfix_refusal(source : String, label : String) : AdamasV2::ParseResult
  result = receiver_brace_postfix_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
  result.tree.should be_nil
  result.root.should be_nil
  result
end

private def receiver_brace_postfix_assert_shape(result : AdamasV2::ParseResult, expected_keyword : String, expected_body_kind : AdamasV2::SyntaxNodeKind) : AdamasV2::SyntaxNode
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  tree = result.tree.not_nil!
  controls = tree.nodes.select do |node|
    (node.kind.if? || node.kind.unless?) && tree.receiver_brace_postfix_control_member?(node.ref)
  end
  controls.size.should eq(1)
  control = controls.first
  condition = tree.resolve(control.children[0])
  condition.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
  condition.children.size.should eq(2)
  call = tree.resolve(condition.children[0])
  call.call_form.should eq(AdamasV2::CallForm::Receiver)
  block = tree.resolve(condition.children[1])
  block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
  block.children.size.should eq(1)
  block.block_parameters.size.should eq(1)
  block.header_span.should_not be_nil
  block.end_span.should_not be_nil
  body = tree.resolve(block.children.first)
  body.kind.should eq(expected_body_kind)
  receiver_brace_postfix_text(result.revision, control.span).should contain("#{expected_keyword} ")
  receiver_brace_postfix_text(result.revision, block.end_span.not_nil!).should eq("}")
  control
end

describe "postfix receiver brace conditions" do
  it "admits the retained postfix-unless and postfix-if Pin fixtures with exact callback shape" do
    fixture_root = File.join(__DIR__, "fixtures", "parser_source_span_full_file")
    unless_source = File.read(File.join(fixture_root, "receiver_brace_postfix_unless.cr"))
    if_source = File.read(File.join(fixture_root, "receiver_brace_postfix_if.cr"))

    unless_result = receiver_brace_postfix_parse(unless_source, "pin-unless")
    unless_control = receiver_brace_postfix_assert_shape(unless_result, "unless", AdamasV2::SyntaxNodeKind::Call)
    unless_control.kind.should eq(AdamasV2::SyntaxNodeKind::Unless)

    if_result = receiver_brace_postfix_parse(if_source, "pin-if")
    if_control = receiver_brace_postfix_assert_shape(if_result, "if", AdamasV2::SyntaxNodeKind::Call)
    if_control.kind.should eq(AdamasV2::SyntaxNodeKind::If)
  end

  it "admits the exact bound UInt8 range And in the retained DecimalInt64 source" do
    fixture_root = File.join(__DIR__, "fixtures", "parser_source_span_full_file")
    source = File.read(File.join(fixture_root, "receiver_brace_decimal_i64_inspect.cr"))
    result = receiver_brace_postfix_parse(source, "decimal-int64")
    control = receiver_brace_postfix_assert_shape(result, "unless", AdamasV2::SyntaxNodeKind::And)
    tree = result.tree.not_nil!
    comparisons = tree.nodes.select do |node|
      node.kind.call? && node.name.try(&.in?(">=", "<=")) == true
    end.sort_by(&.span.start_byte)
    comparisons.map(&.name).should eq([">=", "<="])
  end

  it "admits renamed receiver and parameter names with different HexUInt8 bounds" do
    source = <<-CRYSTAL
      class RenamedWindowGate
        def self.accepts?(octets : String) : Bool
          fallback() unless octets.each_octet? { |candidate| candidate >= 0x11_u8 && candidate <= 0xe7_u8 }
        end
      end
      CRYSTAL
    result = receiver_brace_postfix_parse(source, "renamed-window")
    control = receiver_brace_postfix_assert_shape(result, "unless", AdamasV2::SyntaxNodeKind::And)
    tree = result.tree.not_nil!
    condition = tree.resolve(control.children.first)
    wrapper = condition
    call = tree.resolve(condition.children.first)
    call.name.should eq("each_octet?")
    block = tree.resolve(wrapper.children.last)
    block.block_parameters.map(&.name).should eq(["candidate"])

    body = tree.resolve(block.children.first)
    operands = tree.nodes.select do |node|
      node.kind.call? && node.name.try(&.in?(">=", "<=")) == true
    end.sort_by(&.span.start_byte)
    operands.map(&.name).should eq([">=", "<="])
    operands.each do |comparison|
      left = tree.resolve(comparison.children.first)
      right = tree.resolve(comparison.children.last)
      left.name.should eq("candidate")
      payload = right.integer_literal.not_nil!
      payload.kind.hex_u_int8?.should be_true
    end
    tree.resolve(operands.first.children.last).integer_literal.not_nil!.raw_spelling.should eq("0x11_u8")
    tree.resolve(operands.last.children.last).integer_literal.not_nil!.raw_spelling.should eq("0xe7_u8")
  end

  it "binds Unicode receiver and parameter identifiers by their source names" do
    source = <<-CRYSTAL
      class UnicodeWindowGate
        def accepts?(éléments : String) : Bool
          fallback() unless éléments.each_octet? { |jetón| jetón >= 0x21_u8 && jetón <= 0xe1_u8 }
        end
      end
      CRYSTAL
    result = receiver_brace_postfix_parse(source, "unicode-bindings")
    control = receiver_brace_postfix_assert_shape(result, "unless", AdamasV2::SyntaxNodeKind::And)
    tree = result.tree.not_nil!
    condition = tree.resolve(control.children.first)
    call = tree.resolve(condition.children.first)
    call.name.should eq("each_octet?")
    tree.resolve(call.children.first).name.should eq("éléments")
    block = tree.resolve(condition.children.last)
    block.block_parameters.map(&.name).should eq(["jetón"])
    comparisons = tree.nodes.select do |node|
      node.kind.call? && node.name.try(&.in?(">=", "<=")) == true
    end.sort_by(&.span.start_byte)
    comparisons.size.should eq(2)
    comparisons.each do |comparison|
      tree.resolve(comparison.children.first).name.should eq("jetón")
      tree.resolve(comparison.children.last).integer_literal.not_nil!.kind.hex_u_int8?.should be_true
    end
  end

  it "admits a value-less return followed by the postfix brace condition" do
    source = <<-CRYSTAL
      class ReceiverBraceReturn
        def check(items : String)
          return if items.ready? { |token| consume(token) }
        end
      end
      CRYSTAL
    result = receiver_brace_postfix_parse(source, "value-less-return")
    receiver_brace_postfix_assert_shape(result, "if", AdamasV2::SyntaxNodeKind::Call)
  end

  it "skips a quoted right brace while authenticating the callback close" do
    source = <<-CRYSTAL
      class ReceiverBraceQuotedClose
        def check(items : String)
          fallback() if items.ready? { |item| consume("}") }
        end
      end
      CRYSTAL
    result = receiver_brace_postfix_parse(source, "quoted-close")
    receiver_brace_postfix_assert_shape(result, "if", AdamasV2::SyntaxNodeKind::Call)
    result.revision.bytes.includes?('}'.ord.to_u8).should be_true
  end

  it "rejects an unbound And body, wrong operators, and non-UInt8 bounds" do
    sources = {
      {"wrong-binding", "token >= 0x30_u8 && other <= 0x39_u8"},
      {"wrong-operators", "token > 0x30_u8 && token < 0x39_u8"},
      {"wrong-literal-kind", "token >= 0x30 && token <= 0x39"},
      {"extra-and-arm", "token >= 0x30_u8 && token <= 0x39_u8 && token <= 0x7f_u8"},
    }
    sources.each do |label, body|
      source = "class ReceiverBraceNegative\n  def check(items : String)\n    fallback() if items.ready? { |token| #{body} }\n  end\nend\n"
      receiver_brace_postfix_refusal(source, label)
    end
  end

  it "keeps the old ParenthesizedDirect assignment-brace Call-only body rule" do
    source = <<-CRYSTAL
      class ReceiverBraceAssignmentCrossLane
        def check(items : String)
          items.each do |item|
            assigned = predicate(item) { |token| token >= 0x30_u8 && token <= 0x39_u8 }
          end
        end
      end
      CRYSTAL
    result = receiver_brace_postfix_parse(source, "assignment-and-cross-lane")
    result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
    result.tree.should be_nil
    result.root.should be_nil
    result.issue.not_nil!.message.should eq("CallWithBlock is outside an admitted expression body")
  end

  it "rejects empty, multiline, and nested callback bodies before publishing a tree" do
    receiver_brace_postfix_refusal(
      "class ReceiverBraceEmpty\n  def check(items : String)\n    fallback() if items.ready? { |token| }\n  end\nend\n",
      "empty-body"
    )
    receiver_brace_postfix_refusal(
      "class ReceiverBraceMultiline\n  def check(items : String)\n    fallback() if items.ready? { |token|\n      consume(token)\n    }\n  end\nend\n",
      "multiline-body"
    )
    receiver_brace_postfix_refusal(
      "class ReceiverBraceNested\n  def check(items : String)\n    fallback() if items.ready? { |token| consume(token) { |inner| consume(inner) } }\n  end\nend\n",
      "nested-callback"
    )
  end

  it "rejects the same condition inside an already active do/end callback" do
    source = <<-CRYSTAL
      class ReceiverBraceInsideDo
        def check(items : String)
          items.each do |item|
            fallback() if items.ready? { |token| consume(token) }
          end
        end
      end
      CRYSTAL
    receiver_brace_postfix_refusal(source, "inside-do")
  end

  it "rejects source-level postfix receiver braces outside a nominal method body" do
    source = "fallback() if items.ready? { |token| consume(token) }\n"
    result = receiver_brace_postfix_refusal(source, "top-level")
    result.issue.not_nil!.message.should eq("postfix receiver brace condition is outside the direct nominal method statement corridor")
  end

  it "keeps grouped postfix receiver-brace conditions outside assignment and argument owners" do
    cases = {
      "root-if"                => "(fallback() if items.ready? { |token| consume(token) })\n",
      "root-unless"            => "(fallback() unless items.ready? { |token| consume(token) })\n",
      "method-rhs-if"          => "class GroupedBraceRhs\n  def check(items : String) : Int32\n    value = (0 if items.ready? { |token| consume(token) })\n    0\n  end\nend\n",
      "method-rhs-unless"      => "class GroupedBraceRhsUnless\n  def check(items : String) : Int32\n    value = (0 unless items.ready? { |token| consume(token) })\n    0\n  end\nend\n",
      "method-argument-if"     => "class GroupedBraceArgument\n  def check(items : String) : Int32\n    consume((0 if items.ready? { |token| consume(token) }))\n    0\n  end\nend\n",
      "method-argument-unless" => "class GroupedBraceArgumentUnless\n  def check(items : String) : Int32\n    consume((0 unless items.ready? { |token| consume(token) }))\n    0\n  end\nend\n",
    }

    cases.each do |label, source|
      result = receiver_brace_postfix_refusal(source, label)
      result.issue.not_nil!.message.should eq("postfix receiver brace condition is outside the direct nominal method statement corridor")
    end
  end
end
