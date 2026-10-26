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
  it "admits brace callbacks below comparison, arithmetic, and unary conditions" do
    cases = [
      {label: "comparison", condition: "flag == items.ready? { |token| consume(token) }", kind: AdamasV2::SyntaxNodeKind::Call, name: "==", left: "flag", callback_index: 1},
      {label: "arithmetic", condition: "1 + items.ready? { |token| consume(token) }", kind: AdamasV2::SyntaxNodeKind::Call, name: "+", left: "1", callback_index: 1},
      {label: "unary", condition: "!items.ready? { |token| consume(token) }", kind: AdamasV2::SyntaxNodeKind::Not, name: "", left: "", callback_index: 0},
    ]
    cases.each do |row|
      source = "class BracePlacement\n  def check(flag : Bool, items : String)\n    fallback() if #{row[:condition]}\n  end\nend\n"
      result = receiver_brace_postfix_parse(source, "placement-#{row[:label]}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      control = tree.nodes.find do |node|
        node.kind.if? && tree.receiver_brace_postfix_control_member?(node.ref)
      end.not_nil!
      control.children.size.should eq(3)
      condition = tree.resolve(control.children.first)
      condition.kind.should eq(row[:kind])
      receiver_brace_postfix_text(result.revision, condition.span).should eq(row[:condition])

      if row[:kind] == AdamasV2::SyntaxNodeKind::Call
        condition.name.should eq(row[:name])
        condition.children.size.should eq(2)
        receiver_brace_postfix_text(result.revision, tree.resolve(condition.children.first).span).should eq(row[:left])
      else
        condition.children.size.should eq(1)
      end

      wrapper = tree.resolve(condition.children[row[:callback_index]])
      wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
      wrapper.children.size.should eq(2)
      tree.receiver_brace_postfix_control_member?(wrapper.ref).should be_true
      call = tree.resolve(wrapper.children.first)
      call.name.should eq("ready?")
      call.call_form.should eq(AdamasV2::CallForm::Receiver)
      tree.resolve(call.children.first).name.should eq("items")
      block = tree.resolve(wrapper.children.last)
      block.block_parameters.map(&.name).should eq(["token"])
      tree.receiver_brace_postfix_control_member?(block.ref).should be_true
      body = tree.resolve(block.children.first)
      body.name.should eq("consume")
      tree.resolve(body.children.first).name.should eq("token")

      tree.receiver_brace_postfix_control_member?(condition.ref).should be_false
    end
  end

  it "seals a logical receiver brace operand after a unary condition prefix" do
    source = <<-CRYSTAL
      class PostfixBraceUnaryLogicalProbe
        def check(items : String, flag : Bool)
          fallback() if !flag || items.ready? { |token| consume(token) }
        end
      end
      CRYSTAL

    result = receiver_brace_postfix_parse(source, "unary-logical-seal")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    control = tree.nodes.find do |node|
      node.kind.if? && tree.receiver_brace_postfix_control_member?(node.ref)
    end.not_nil!
    condition = tree.resolve(control.children.first)
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::Or)
    tree.resolve(condition.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Not)
    wrapper = tree.resolve(condition.children.last)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    tree.receiver_brace_postfix_control_member?(wrapper.ref).should be_true
    block = tree.resolve(wrapper.children.last)
    tree.receiver_brace_postfix_control_member?(block.ref).should be_true
  end

  it "admits a negated ordinary call in a postfix-if callback body" do
    source = <<-CRYSTAL
      class PostfixBraceNotBody
        def check(items : String)
          fallback() if items.bytes.any? { |byte| !predicate(byte.to_i32) }
        end
      end
      CRYSTAL

    result = receiver_brace_postfix_parse(source, "not-body")
    control = receiver_brace_postfix_assert_shape(result, "if", AdamasV2::SyntaxNodeKind::Not)
    tree = result.tree.not_nil!
    wrapper = tree.resolve(control.children.first)
    block = tree.resolve(wrapper.children.last)
    body = tree.resolve(block.children.first)
    body.children.size.should eq(1)
    predicate = tree.resolve(body.children.first)
    predicate.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    predicate.name.should eq("predicate")
    predicate.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    argument = tree.resolve(predicate.children.first)
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    argument.name.should eq("to_i32")
    receiver = tree.resolve(argument.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    receiver.name.should eq("byte")
    receiver_brace_postfix_text(result.revision, body.span).should eq("!predicate(byte.to_i32)")
  end

  it "admits a boolean literal in a postfix-unless callback body" do
    source = <<-CRYSTAL
      class PostfixBraceBoolBody
        def check(items : String)
          fallback() unless items.bytes.any? { |byte| true }
        end
      end
      CRYSTAL

    result = receiver_brace_postfix_parse(source, "bool-body")
    control = receiver_brace_postfix_assert_shape(result, "unless", AdamasV2::SyntaxNodeKind::BoolLiteral)
    tree = result.tree.not_nil!
    wrapper = tree.resolve(control.children.first)
    block = tree.resolve(wrapper.children.last)
    body = tree.resolve(block.children.first)
    receiver_brace_postfix_text(result.revision, body.span).should eq("true")
  end

  it "admits postfix receiver brace controls in rescue, else, and ensure bodies" do
    rescue_source = <<-CRYSTAL
      class PostfixBraceRescueBody
        def check(items : Items)
          work
        rescue problem : Fault
          fallback() if items.ready? { |token| consume(problem) }
        end
      end
      CRYSTAL
    else_source = <<-CRYSTAL
      class PostfixBraceElseBody
        def check(items : Items)
          work
        rescue Fault
          recover
        else
          fallback() unless items.ready? { |token| consume(token) }
        end
      end
      CRYSTAL
    ensure_source = <<-CRYSTAL
      class PostfixBraceEnsureBody
        def check(items : Items)
          work
        ensure
          fallback() if items.ready? { |token| consume(token) }
        end
      end
      CRYSTAL
    cases = {
      "rescue" => {rescue_source, "RescueArm", "if", "problem"},
      "else"   => {else_source, "ExceptionElseArm", "unless", "token"},
      "ensure" => {ensure_source, "ExceptionEnsureArm", "if", "token"},
    }

    cases.each do |label, details|
      source = details[0]
      expected_arm_kind = details[1]
      expected_keyword = details[2]
      expected_binding = details[3]
      result = receiver_brace_postfix_parse(source, "handler-arm-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      handler = tree.nodes.find { |node| node.kind.to_s == "ExceptionHandler" }.not_nil!
      arm = handler.children[1..].map { |ref| tree.resolve(ref) }
        .find { |node| node.kind.to_s == expected_arm_kind }.not_nil!
      body_ref = if expected_arm_kind == "RescueArm"
                   arm.children.last
                 else
                   arm.children.first
                 end
      arm_body = tree.resolve(body_ref)
      control = tree.nodes.find do |node|
        node.kind.if? || node.kind.unless?
      end.not_nil!
      control.span.start_byte.should be >= arm_body.span.start_byte
      control.span.end_byte.should be <= arm_body.span.end_byte
      tree.receiver_brace_postfix_control_member?(control.ref).should be_true
      condition = tree.resolve(control.children.first)
      condition.kind.call_with_block?.should be_true
      receiver_brace_postfix_text(result.revision, control.span).should contain("#{expected_keyword} ")

      block = tree.resolve(condition.children.last)
      body_call = tree.resolve(block.children.first)
      body_call.kind.call?.should be_true
      body_call.name.should eq("consume")
      binding = tree.resolve(body_call.children.first)
      binding.kind.var?.should be_true
      binding.name.should eq(expected_binding)
    end
  end

  it "admits a source-bound block parameter as an ordinary callback body" do
    source = <<-CRYSTAL
      class PostfixBraceVarBody
        def check(items : String)
          fallback() if items.bytes.any? { |byte| byte }
        end
      end
      CRYSTAL

    result = receiver_brace_postfix_parse(source, "var-body")
    control = receiver_brace_postfix_assert_shape(result, "if", AdamasV2::SyntaxNodeKind::Var)
    tree = result.tree.not_nil!
    wrapper = tree.resolve(control.children.first)
    block = tree.resolve(wrapper.children.last)
    body = tree.resolve(block.children.first)
    body.name.should eq("byte")
    receiver_brace_postfix_text(result.revision, body.span).should eq("byte")
  end

  it "admits grouped and logical ordinary callback bodies" do
    grouped_source = <<-CRYSTAL
      class PostfixBraceGroupedBody
        def check(items : String)
          fallback() unless items.bytes.any? { |byte| (predicate(byte.to_i32)) }
        end
      end
      CRYSTAL
    grouped = receiver_brace_postfix_parse(grouped_source, "grouped-body")
    grouped_control = receiver_brace_postfix_assert_shape(grouped, "unless", AdamasV2::SyntaxNodeKind::ExpressionsParen)
    grouped_tree = grouped.tree.not_nil!
    grouped_wrapper = grouped_tree.resolve(grouped_control.children.first)
    grouped_block = grouped_tree.resolve(grouped_wrapper.children.last)
    grouped_body = grouped_tree.resolve(grouped_block.children.first)
    receiver_brace_postfix_text(grouped.revision, grouped_body.span).should eq("(predicate(byte.to_i32))")

    logical_source = <<-CRYSTAL
      class PostfixBraceLogicalBody
        def check(items : String, flag : Bool)
          fallback() if items.bytes.any? { |byte| flag || predicate(byte.to_i32) }
        end
      end
      CRYSTAL
    logical = receiver_brace_postfix_parse(logical_source, "logical-body")
    logical_control = receiver_brace_postfix_assert_shape(logical, "if", AdamasV2::SyntaxNodeKind::Or)
    logical_tree = logical.tree.not_nil!
    logical_wrapper = logical_tree.resolve(logical_control.children.first)
    logical_block = logical_tree.resolve(logical_wrapper.children.last)
    logical_body = logical_tree.resolve(logical_block.children.first)
    logical_body.children.map { |ref| logical_tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::Var,
      AdamasV2::SyntaxNodeKind::Call,
    ])
    receiver_brace_postfix_text(logical.revision, logical_body.span)
      .should eq("flag || predicate(byte.to_i32)")
  end

  it "attaches each postfix block to its call before logical condition folding" do
    source = <<-CRYSTAL
      class PostfixBraceLogicalProbe
        def check(items : String, other : String, flag : Bool)
          fallback() if flag || items.ready? { |token| consume(token) }
          fallback() if items.ready? { |token| consume(token) } || flag
          fallback() if items.ready? { |token| consume(token) } && other.valid? { |token| consume(token) }
          fallback() if flag || items.ready? { |token| consume(token) } && other.valid? { |token| consume(token) }
        end
      end
      CRYSTAL

    result = receiver_brace_postfix_parse(source, "logical-attachment")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    controls = tree.nodes.select do |node|
      (node.kind.if? || node.kind.unless?) && tree.receiver_brace_postfix_control_member?(node.ref)
    end.sort_by(&.span.start_byte)
    controls.size.should eq(4)
    conditions = controls.map { |control| tree.resolve(control.children.first) }
    conditions.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::Or,
      AdamasV2::SyntaxNodeKind::Or,
      AdamasV2::SyntaxNodeKind::And,
      AdamasV2::SyntaxNodeKind::Or,
    ])

    first_left = tree.resolve(conditions[0].children[0])
    first_right = tree.resolve(conditions[0].children[1])
    first_left.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    first_left.name.should eq("flag")
    first_right.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)

    second_left = tree.resolve(conditions[1].children[0])
    second_right = tree.resolve(conditions[1].children[1])
    second_left.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    second_right.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    second_right.name.should eq("flag")

    conditions[2].children.map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::CallWithBlock,
      AdamasV2::SyntaxNodeKind::CallWithBlock,
    ])

    fourth_left = tree.resolve(conditions[3].children[0])
    fourth_right = tree.resolve(conditions[3].children[1])
    fourth_left.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    fourth_left.name.should eq("flag")
    fourth_right.kind.should eq(AdamasV2::SyntaxNodeKind::And)
    fourth_right.children.map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::CallWithBlock,
      AdamasV2::SyntaxNodeKind::CallWithBlock,
    ])

    wrappers = [first_right, second_left] + conditions[2].children.map { |ref| tree.resolve(ref) } + fourth_right.children.map { |ref| tree.resolve(ref) }
    wrappers.map { |wrapper| tree.resolve(wrapper.children.first).name }.should eq([
      "ready?", "ready?", "ready?", "valid?", "ready?", "valid?",
    ])
    wrappers.each do |wrapper|
      wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
      wrapper.children.size.should eq(2)
      tree.receiver_brace_postfix_control_member?(wrapper.ref).should be_true
      call = tree.resolve(wrapper.children.first)
      call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      call.call_form.should eq(AdamasV2::CallForm::Receiver)
      block = tree.resolve(wrapper.children.last)
      block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
      block.block_parameters.map(&.name).should eq(["token"])
      tree.receiver_brace_postfix_control_member?(block.ref).should be_true
      receiver_brace_postfix_text(result.revision, wrapper.span)
        .should eq("#{receiver_brace_postfix_text(result.revision, call.span)} { |token| consume(token) }")
      receiver_brace_postfix_text(result.revision, block.span).should eq("{ |token| consume(token) }")
    end
  end

  it "preserves parenthesized logical condition ownership around a brace callback" do
    source = <<-CRYSTAL
      class ParenthesizedPostfixBraceProbe
        def check(items : String, flag : Bool)
          fallback() if flag || (items.ready? { |token| consume(token) })
        end
      end
      CRYSTAL
    result = receiver_brace_postfix_parse(source, "parenthesized-logical")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    control = tree.nodes.find { |node| node.kind.if? && tree.receiver_brace_postfix_control_member?(node.ref) }.not_nil!
    condition = tree.resolve(control.children.first)
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::Or)
    condition.children.size.should eq(2)
    left = tree.resolve(condition.children.first)
    left.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    left.name.should eq("flag")
    group = tree.resolve(condition.children.last)
    group.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    tree.receiver_brace_postfix_control_member?(group.ref).should be_false
    group.children.size.should eq(1)
    wrapper = tree.resolve(group.children.first)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    tree.receiver_brace_postfix_control_member?(wrapper.ref).should be_true
    block = tree.resolve(wrapper.children.last)
    tree.receiver_brace_postfix_control_member?(block.ref).should be_true
    receiver_brace_postfix_text(result.revision, group.span)
      .should eq("(items.ready? { |token| consume(token) })")
  end

  it "preserves chained receivers and trailing comments around postfix brace conditions" do
    source = <<-CRYSTAL
      class PostfixBraceReceiverChainProbe
        def check(items : String, flag : Bool)
          fallback() if items.bytes.any? { |byte| consume(byte) } # direct callback comment
          fallback() if flag || items.bytes.any? { |byte| consume(byte) } # logical callback comment
        end
      end
      CRYSTAL

    result = receiver_brace_postfix_parse(source, "receiver-chain-comments")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    controls = tree.nodes.select do |node|
      (node.kind.if? || node.kind.unless?) && tree.receiver_brace_postfix_control_member?(node.ref)
    end.sort_by(&.span.start_byte)
    controls.size.should eq(2)

    direct_condition = tree.resolve(controls[0].children.first)
    direct_condition.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    logical_condition = tree.resolve(controls[1].children.first)
    logical_condition.kind.should eq(AdamasV2::SyntaxNodeKind::Or)
    logical_call = tree.resolve(logical_condition.children.last)
    logical_call.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)

    [direct_condition, logical_call].each do |wrapper|
      call = tree.resolve(wrapper.children.first)
      call.name.should eq("any?")
      receiver_brace_postfix_text(result.revision, call.span).should eq("items.bytes.any?")
      tree.receiver_brace_postfix_control_member?(wrapper.ref).should be_true
    end
  end

  it "finds receiver operands with indexing, calls, and constant paths" do
    source = <<-CRYSTAL
      class PostfixBraceComplexReceiverProbe
        def check(items, flag)
          fallback() if items[0].ready? { |token| consume(token) }
          fallback() if flag || items.values().ready? { |token| consume(token) }
          fallback() if Holder::ITEMS.ready? { |token| consume(token) }
        end
      end
      CRYSTAL

    result = receiver_brace_postfix_parse(source, "complex-receivers")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    controls = tree.nodes.select do |node|
      node.kind.if? && tree.receiver_brace_postfix_control_member?(node.ref)
    end.sort_by(&.span.start_byte)
    controls.size.should eq(3)

    conditions = controls.map { |control| tree.resolve(control.children.first) }
    conditions[0].kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    conditions[1].kind.should eq(AdamasV2::SyntaxNodeKind::Or)
    conditions[2].kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)

    wrappers = [
      conditions[0],
      tree.resolve(conditions[1].children.last),
      conditions[2],
    ]
    controls.each { |control| tree.receiver_brace_postfix_control_member?(control.ref).should be_true }
    wrappers.each do |wrapper|
      wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
      tree.receiver_brace_postfix_control_member?(wrapper.ref).should be_true
      block = tree.resolve(wrapper.children.last)
      tree.receiver_brace_postfix_control_member?(block.ref).should be_true
    end

    calls = [
      tree.resolve(conditions[0].children.first),
      tree.resolve(wrappers[1].children.first),
      tree.resolve(conditions[2].children.first),
    ]
    calls.map(&.name).should eq(["ready?", "ready?", "ready?"])
    calls.map { |call| receiver_brace_postfix_text(result.revision, call.span) }.should eq([
      "items[0].ready?",
      "items.values().ready?",
      "Holder::ITEMS.ready?",
    ])
  end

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

  it "admits common And expressions without requiring the retained UInt8 projection" do
    sources = {
      {"implicit-call-operand", "token >= 0x30_u8 && other <= 0x39_u8"},
      {"comparison-operands", "token > 0x30_u8 && token < 0x39_u8"},
      {"unsuffixed-hex-operands", "token >= 0x30 && token <= 0x39"},
      {"extra-and-arm", "token >= 0x30_u8 && token <= 0x39_u8 && token <= 0x7f_u8"},
    }
    sources.each do |label, body|
      source = "class ReceiverBraceNegative\n  def check(items : String)\n    fallback() if items.ready? { |token| #{body} }\n  end\nend\n"
      result = receiver_brace_postfix_parse(source, label)
      control = receiver_brace_postfix_assert_shape(result, "if", AdamasV2::SyntaxNodeKind::And)
      tree = result.tree.not_nil!
      wrapper = tree.resolve(control.children.first)
      block = tree.resolve(wrapper.children.last)
      receiver_brace_postfix_text(result.revision, tree.resolve(block.children.first).span).should eq(body)
    end

    other_result = receiver_brace_postfix_parse(
      "class ReceiverBraceNegative\n  def check(items : String)\n    fallback() if items.ready? { |token| token >= 0x30_u8 && other <= 0x39_u8 }\n  end\nend\n",
      "unbound-block-name-is-call"
    )
    other_control = receiver_brace_postfix_assert_shape(other_result, "if", AdamasV2::SyntaxNodeKind::And)
    other_tree = other_result.tree.not_nil!
    other_block = other_tree.resolve(other_tree.resolve(other_control.children.first).children.last)
    second_comparison = other_tree.resolve(other_tree.resolve(other_block.children.first).children.last)
    implicit_other = other_tree.resolve(second_comparison.children.first)
    implicit_other.kind.call?.should be_true
    implicit_other.call_form.should eq(AdamasV2::CallForm::Implicit)
    implicit_other.name.should eq("other")
  end

  it "admits a brace CallWithBlock on an assignment inside an ordinary do body" do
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
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "check" }.not_nil!
    method_body = tree.resolve(method.children.last)
    method_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    method_body.children.size.should eq(1)

    each_wrapper = tree.resolve(method_body.children.first)
    each_wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    each_wrapper.children.size.should eq(2)
    each_call = tree.resolve(each_wrapper.children.first)
    each_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    each_call.name.should eq("each")
    each_call.call_form.should eq(AdamasV2::CallForm::Receiver)
    each_block = tree.resolve(each_wrapper.children.last)
    each_block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    each_block.block_parameters.map(&.name).should eq(["item"])
    each_block.children.size.should eq(1)

    assignment = tree.resolve(each_block.children.first)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    assignment.children.size.should eq(2)
    target = tree.resolve(assignment.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("assigned")

    predicate_wrapper = tree.resolve(assignment.children.last)
    predicate_wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    predicate_wrapper.children.size.should eq(2)
    predicate = tree.resolve(predicate_wrapper.children.first)
    predicate.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    predicate.name.should eq("predicate")
    predicate.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    predicate.children.size.should eq(1)
    argument = tree.resolve(predicate.children.first)
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    argument.name.should eq("item")

    predicate_block = tree.resolve(predicate_wrapper.children.last)
    predicate_block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    predicate_block.block_parameters.map(&.name).should eq(["token"])
    predicate_block.children.size.should eq(1)
    conjunction = tree.resolve(predicate_block.children.first)
    conjunction.kind.should eq(AdamasV2::SyntaxNodeKind::And)
    conjunction.children.size.should eq(2)
    comparisons = conjunction.children.map { |ref| tree.resolve(ref) }
    comparisons.map(&.name).should eq([">=", "<="])
    receiver_brace_postfix_text(result.revision, conjunction.span).should eq("token >= 0x30_u8 && token <= 0x39_u8")
    comparisons.map { |comparison| receiver_brace_postfix_text(result.revision, comparison.span) }
      .should eq(["token >= 0x30_u8", "token <= 0x39_u8"])
    receiver_brace_postfix_text(result.revision, predicate_wrapper.span).should eq("predicate(item) { |token| token >= 0x30_u8 && token <= 0x39_u8 }")
  end

  it "admits empty and multiline callback bodies in a postfix condition" do
    empty_source = "class ReceiverBraceEmpty\n  def check(items : String)\n    fallback() if items.ready? { |token| }\n  end\nend\n"
    empty_result = receiver_brace_postfix_parse(empty_source, "empty-body")
    empty_result.status.should eq(AdamasV2::ParseStatus::Complete), empty_result.issue.try(&.message)
    empty_tree = empty_result.tree.not_nil!
    empty_control = empty_tree.nodes.find do |node|
      node.kind.if? && empty_tree.receiver_brace_postfix_control_member?(node.ref)
    end.not_nil!
    empty_wrapper = empty_tree.resolve(empty_control.children.first)
    empty_wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    empty_tree.receiver_brace_postfix_control_member?(empty_wrapper.ref).should be_true
    empty_block = empty_tree.resolve(empty_wrapper.children.last)
    empty_block.block_parameters.map(&.name).should eq(["token"])
    empty_block.children.should be_empty
    receiver_brace_postfix_text(empty_result.revision, empty_block.end_span.not_nil!).should eq("}")

    multiline_source = "class ReceiverBraceMultiline\n  def check(items : String)\n    fallback() if items.ready? { |token|\n      consume(token)\n    }\n  end\nend\n"
    multiline_result = receiver_brace_postfix_parse(multiline_source, "multiline-body")
    multiline_control = receiver_brace_postfix_assert_shape(
      multiline_result,
      "if",
      AdamasV2::SyntaxNodeKind::Call
    )
    multiline_tree = multiline_result.tree.not_nil!
    multiline_wrapper = multiline_tree.resolve(multiline_control.children.first)
    multiline_block = multiline_tree.resolve(multiline_wrapper.children.last)
    multiline_body = multiline_tree.resolve(multiline_block.children.first)
    multiline_body.name.should eq("consume")
    multiline_tree.resolve(multiline_body.children.first).name.should eq("token")
    receiver_brace_postfix_text(multiline_result.revision, multiline_block.end_span.not_nil!).should eq("}")
  end

  it "admits a nested callback in the body of a condition callback" do
    source = "class ReceiverBraceNested\n  def check(items : String)\n    fallback() if items.ready? { |token| consume(token) { |inner| consume(inner) } }\n  end\nend\n"
    result = receiver_brace_postfix_parse(source, "nested-callback")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    control = tree.nodes.find { |node| node.kind.if? && tree.receiver_brace_postfix_control_member?(node.ref) }.not_nil!
    condition = tree.resolve(control.children.first)
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    tree.receiver_brace_postfix_control_member?(condition.ref).should be_true
    outer_block = tree.resolve(condition.children.last)
    outer_block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    tree.receiver_brace_postfix_control_member?(outer_block.ref).should be_true
    nested_wrapper = tree.resolve(outer_block.children.first)
    nested_wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    tree.receiver_brace_postfix_control_member?(nested_wrapper.ref).should be_false
  end

  it "keeps condition membership inside an active do/end callback without marking its owner" do
    source = <<-CRYSTAL
      class ReceiverBraceInsideDo
        def check(items : String)
          items.each do |item|
            fallback() if items.ready? { |token| consume(token) }
          end
        end
      end
      CRYSTAL
    result = receiver_brace_postfix_parse(source, "inside-do")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    outer = tree.nodes.find do |node|
      node.kind.call_with_block? && tree.resolve(node.children.first).name == "each"
    end.not_nil!
    outer_block = tree.resolve(outer.children.last)
    outer_block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    outer_block.block_parameters.map(&.name).should eq(["item"])
    outer_block.children.size.should eq(1)
    control = tree.resolve(outer_block.children.first)
    control.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    tree.receiver_brace_postfix_control_member?(control.ref).should be_true
    inner = tree.resolve(control.children.first)
    inner.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    tree.receiver_brace_postfix_control_member?(inner.ref).should be_true
    inner_block = tree.resolve(inner.children.last)
    tree.receiver_brace_postfix_control_member?(inner_block.ref).should be_true
    tree.receiver_brace_postfix_control_member?(outer.ref).should be_false
    tree.receiver_brace_postfix_control_member?(outer_block.ref).should be_false
    receiver_brace_postfix_text(result.revision, outer_block.end_span.not_nil!).should eq("end")
  end

  it "admits source-level postfix receiver braces with the same condition projection" do
    source = "fallback() if items.ready? { |token| consume(token) }\n"
    result = receiver_brace_postfix_parse(source, "top-level")
    control = receiver_brace_postfix_assert_shape(result, "if", AdamasV2::SyntaxNodeKind::Call)
    tree = result.tree.not_nil!
    tree.receiver_brace_postfix_control_member?(control.ref).should be_true
    wrapper = tree.resolve(control.children.first)
    tree.receiver_brace_postfix_control_member?(wrapper.ref).should be_true
    tree.receiver_brace_postfix_control_member?(tree.resolve(wrapper.children.last).ref).should be_true
  end

  it "admits a postfix receiver brace in the protected body of a nominal method with rescue" do
    source = <<-CRYSTAL
      module AdamasV2
        private class PostfixBracePrivateRoute
          private def compute_root_members(members : String)
            return nil unless members.all? { |ref| !node_for(ref).nil? }
          rescue ArgumentError
            nil
          end
        end
      end
      CRYSTAL

    result = receiver_brace_postfix_parse(source, "nominal-method-rescue-route")
    control = receiver_brace_postfix_assert_shape(result, "unless", AdamasV2::SyntaxNodeKind::Not)
    tree = result.tree.not_nil!
    method = tree.nodes.find do |node|
      node.kind.method_def? && node.name == "compute_root_members"
    end.not_nil!
    body = tree.resolve(method.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    tree.receiver_brace_postfix_control_member?(control.ref).should be_true
  end

  it "preserves grouped postfix controls in assignment and argument owners" do
    cases = {
      "root-if"                => "(fallback() if items.ready? { |token| consume(token) })\n",
      "root-unless"            => "(fallback() unless items.ready? { |token| consume(token) })\n",
      "method-rhs-if"          => "class GroupedBraceRhs\n  def check(items : String) : Int32\n    value = (0 if items.ready? { |token| consume(token) })\n    0\n  end\nend\n",
      "method-rhs-unless"      => "class GroupedBraceRhsUnless\n  def check(items : String) : Int32\n    value = (0 unless items.ready? { |token| consume(token) })\n    0\n  end\nend\n",
      "method-argument-if"     => "class GroupedBraceArgument\n  def check(items : String) : Int32\n    consume((0 if items.ready? { |token| consume(token) }))\n    0\n  end\nend\n",
      "method-argument-unless" => "class GroupedBraceArgumentUnless\n  def check(items : String) : Int32\n    consume((0 unless items.ready? { |token| consume(token) }))\n    0\n  end\nend\n",
    }

    cases.each do |label, source|
      keyword = label.includes?("unless") ? "unless" : "if"
      result = receiver_brace_postfix_parse(source, label)
      control = receiver_brace_postfix_assert_shape(result, keyword, AdamasV2::SyntaxNodeKind::Call)
      tree = result.tree.not_nil!
      group = tree.nodes.find do |node|
        node.kind.expressions_paren? && node.children.includes?(control.ref)
      end.not_nil!
      tree.receiver_brace_postfix_control_member?(group.ref).should be_false
      if label.starts_with?("method-rhs")
        owner = tree.nodes.find { |node| node.kind.assign? && node.children.includes?(group.ref) }.not_nil!
        tree.receiver_brace_postfix_control_member?(owner.ref).should be_false
      elsif label.starts_with?("method-argument")
        owner = tree.nodes.find do |node|
          node.kind.call? && node.name == "consume" && node.children.includes?(group.ref)
        end.not_nil!
        tree.receiver_brace_postfix_control_member?(owner.ref).should be_false
      end
    end
  end
end
