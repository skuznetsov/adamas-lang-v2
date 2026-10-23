require "../spec_helper"

private def common_break_next_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-break-next", "mem://common-break-next/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def common_break_next_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  span.validate_for!(result.revision)
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def common_break_next_operator(
  result : AdamasV2::ParseResult,
  tree : AdamasV2::SyntaxTree,
  ref : AdamasV2::NodeRef,
  source : String,
) : AdamasV2::SyntaxNode
  node = tree.resolve(ref)
  node.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
  node.name.should eq("+")
  node.call_form.should eq(AdamasV2::CallForm::Operator)
  common_break_next_text(result, node.span).should eq(source)
  common_break_next_text(result, node.name_span.not_nil!).should eq("+")
  node
end

private def common_break_next_number(
  result : AdamasV2::ParseResult,
  tree : AdamasV2::SyntaxTree,
  ref : AdamasV2::NodeRef,
  spelling : String,
) : AdamasV2::SyntaxNode
  node = tree.resolve(ref)
  node.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
  common_break_next_text(result, node.span).should eq(spelling)
  node
end

private def common_break_next_expect_rejected(source : String, label : String, marker : String) : Nil
  result = common_break_next_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
  result.tree.should be_nil, "#{label}: rejected transfer published a tree"
  result.root.should be_nil, "#{label}: rejected transfer published a root"
  issue = result.issue.not_nil!
  issue.range.should be_a(AdamasV2::SourceSpan)
  span = issue.range.as(AdamasV2::SourceSpan)
  span.validate_for!(result.revision)
  start_byte = String.new(result.revision.bytes).index(marker).not_nil!.to_i64
  span.start_byte.should eq(start_byte), "#{label}: diagnostic starts at the wrong token"
  span.end_byte.should eq(start_byte + marker.bytesize.to_i64), "#{label}: diagnostic ends at the wrong token"
  common_break_next_text(result, span).should eq(marker)
end

describe "common Break and Next syntax" do
  it "publishes root zero- and one-value transfers with exact keyword-through-value spans" do
    source = "break\nnext 1\nbreak   \nnext # bare after comment\n"
    result = common_break_next_parse(source, "root-values")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    transfers = tree.nodes.select { |node| node.kind.break? || node.kind.next? }.sort_by(&.span.start_byte)
    transfers.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::Break,
      AdamasV2::SyntaxNodeKind::Next,
      AdamasV2::SyntaxNodeKind::Break,
      AdamasV2::SyntaxNodeKind::Next,
    ])
    transfers.map { |node| common_break_next_text(result, node.span) }.should eq([
      "break", "next 1", "break", "next",
    ])
    transfers.map { |node| node.children.size }.should eq([0, 1, 0, 0])
    transfers.each do |node|
      node.name.should be_nil
      node.value.should be_nil
      node.call_form.should be_nil
      node.name_span.should be_nil
      node.end_span.should be_nil
      node.span.validate_for!(result.revision)
    end
    next_value = tree.resolve(transfers[1].children.first)
    next_value.kind.number_literal?.should be_true
    common_break_next_text(result, next_value.span).should eq("1")
  end

  it "keeps grouped transfers, binary right operands, and hash values in their measured AST roles" do
    grouped_source = "(break)\n"
    grouped_result = common_break_next_parse(grouped_source, "grouped-bare")
    grouped_result.status.should eq(AdamasV2::ParseStatus::Complete), grouped_result.issue.try(&.message)
    grouped_tree = grouped_result.tree.not_nil!
    group = grouped_tree.nodes.find(&.kind.expressions_paren?).not_nil!
    grouped_transfer = grouped_tree.resolve(group.children.first)
    grouped_transfer.kind.break?.should be_true
    grouped_transfer.children.should be_empty
    common_break_next_text(grouped_result, group.span).should eq("(break)")

    operator_source = "1 + break 2\n"
    operator_result = common_break_next_parse(operator_source, "binary-right")
    operator_result.status.should eq(AdamasV2::ParseStatus::Complete), operator_result.issue.try(&.message)
    operator_tree = operator_result.tree.not_nil!
    operator_call = operator_tree.nodes.find { |node| node.kind.call? && node.name == "+" }.not_nil!
    operator_call.children.size.should eq(2)
    operator_break = operator_tree.resolve(operator_call.children.last)
    operator_break.kind.break?.should be_true
    common_break_next_text(operator_result, operator_break.span).should eq("break 2")

    hash_source = "{\"key\" => break 1}\n"
    hash_result = common_break_next_parse(hash_source, "hash-value")
    hash_result.status.should eq(AdamasV2::ParseStatus::Complete), hash_result.issue.try(&.message)
    hash_tree = hash_result.tree.not_nil!
    hash = hash_tree.nodes.find(&.kind.nonempty_hash_literal?).not_nil!
    hash.children.size.should eq(2)
    hash_key = hash_tree.resolve(hash.children[0])
    hash_value = hash_tree.resolve(hash.children[1])
    hash_key.kind.string_literal?.should be_true
    common_break_next_text(hash_result, hash_key.span).should eq("\"key\"")
    hash_value.kind.break?.should be_true
    hash_value.children.size.should eq(1)
    common_break_next_text(hash_result, hash_value.span).should eq("break 1")
    hash_value_argument = hash_tree.resolve(hash_value.children.first)
    hash_value_argument.kind.number_literal?.should be_true
    common_break_next_text(hash_result, hash_value_argument.span).should eq("1")
  end

  it "preserves the measured adjacent and spaced parenthesized payload shapes" do
    adjacent_source = "break(1)\n"
    adjacent_result = common_break_next_parse(adjacent_source, "adjacent-parenthesized-payload")
    adjacent_result.status.should eq(AdamasV2::ParseStatus::Complete), adjacent_result.issue.try(&.message)
    adjacent_tree = adjacent_result.tree.not_nil!
    adjacent = adjacent_tree.nodes.find(&.kind.break?).not_nil!
    adjacent.children.size.should eq(1)
    # Pin gives the close paren to the call-argument delimiter, not the
    # Break node's payload span.
    common_break_next_text(adjacent_result, adjacent.span).should eq("break(1")
    adjacent_value = adjacent_tree.resolve(adjacent.children.first)
    adjacent_value.kind.number_literal?.should be_true
    common_break_next_text(adjacent_result, adjacent_value.span).should eq("1")

    spaced_source = "break (1)\n"
    spaced_result = common_break_next_parse(spaced_source, "spaced-parenthesized-payload")
    spaced_result.status.should eq(AdamasV2::ParseStatus::Complete), spaced_result.issue.try(&.message)
    spaced_tree = spaced_result.tree.not_nil!
    spaced = spaced_tree.nodes.find(&.kind.break?).not_nil!
    spaced.children.size.should eq(1)
    common_break_next_text(spaced_result, spaced.span).should eq("break (1)")
    spaced_group = spaced_tree.resolve(spaced.children.first)
    spaced_group.kind.expressions_paren?.should be_true
    common_break_next_text(spaced_result, spaced_group.span).should eq("(1)")
    spaced_value = spaced_tree.resolve(spaced_group.children.first)
    spaced_value.kind.number_literal?.should be_true
    common_break_next_text(spaced_result, spaced_value.span).should eq("1")
  end

  it "preserves Pin's signed-number source associations for Break and Next" do
    {
      {"break", AdamasV2::SyntaxNodeKind::Break},
      {"next", AdamasV2::SyntaxNodeKind::Next},
    }.each do |keyword, transfer_kind|
      [
        {"keyword-adjacent-sign", "#{keyword}+1\n", "outer-empty-transfer"},
        {"space-before-signed-number", "#{keyword} +1\n", "transfer-signed-number"},
        {"adjacent-empty-parens", "#{keyword}()+1\n", "outer-empty-transfer"},
        {"spaced-empty-parens", "#{keyword}() +1\n", "outer-empty-transfer"},
        {"command-binary-payload", "#{keyword} 1+2\n", "transfer-binary-payload"},
        {"adjacent-value-parens", "#{keyword}(1)+2\n", "outer-value-transfer"},
        {"spaced-value-parens", "#{keyword} (1)+2\n", "transfer-grouped-binary-payload"},
      ].each do |profile, source, shape|
        label = "signed-association-#{keyword}-#{profile}"
        result = common_break_next_parse(source, label)
        result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

        tree = result.tree.not_nil!
        tree.nodes.each { |node| node.span.validate_for!(result.revision) }
        root = tree.resolve(tree.root)
        if root.kind.expressions?
          root.children.size.should eq(1), label
          root = tree.resolve(root.children.first)
        end
        common_break_next_text(result, root.span).should eq(source.chomp("\n")), label

        case shape
        when "outer-empty-transfer"
          operator = common_break_next_operator(result, tree, root.ref, source.chomp("\n"))
          operator.children.size.should eq(2), label
          transfer = tree.resolve(operator.children[0])
          transfer.kind.should eq(transfer_kind), label
          transfer.children.should be_empty, label
          common_break_next_text(result, transfer.span).should eq(keyword), label
          common_break_next_number(result, tree, operator.children[1], "1")
        when "transfer-signed-number"
          root.kind.should eq(transfer_kind), label
          root.children.size.should eq(1), label
          common_break_next_text(result, root.span).should eq("#{keyword} +1"), label
          common_break_next_number(result, tree, root.children.first, "+1")
        when "transfer-binary-payload"
          root.kind.should eq(transfer_kind), label
          root.children.size.should eq(1), label
          common_break_next_text(result, root.span).should eq("#{keyword} 1+2"), label
          payload = common_break_next_operator(result, tree, root.children.first, "1+2")
          payload.children.size.should eq(2), label
          common_break_next_number(result, tree, payload.children[0], "1")
          common_break_next_number(result, tree, payload.children[1], "2")
        when "outer-value-transfer"
          operator = common_break_next_operator(result, tree, root.ref, source.chomp("\n"))
          operator.children.size.should eq(2), label
          transfer = tree.resolve(operator.children[0])
          transfer.kind.should eq(transfer_kind), label
          transfer.children.size.should eq(1), label
          common_break_next_text(result, transfer.span).should eq("#{keyword}(1"), label
          common_break_next_number(result, tree, transfer.children.first, "1")
          common_break_next_number(result, tree, operator.children[1], "2")
        when "transfer-grouped-binary-payload"
          root.kind.should eq(transfer_kind), label
          root.children.size.should eq(1), label
          common_break_next_text(result, root.span).should eq("#{keyword} (1)+2"), label
          payload = common_break_next_operator(result, tree, root.children.first, "(1)+2")
          payload.children.size.should eq(2), label
          group = tree.resolve(payload.children[0])
          group.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen), label
          common_break_next_text(result, group.span).should eq("(1)"), label
          group.children.size.should eq(1), label
          common_break_next_number(result, tree, group.children.first, "1")
          common_break_next_number(result, tree, payload.children[1], "2")
        else
          raise "unknown signed association shape: #{shape}"
        end
      end
    end
  end

  it "places postfix controls outside the bare transfer node" do
    source = "break 4 if ready?\nnext 1 unless done?\n"
    result = common_break_next_parse(source, "postfix-ownership")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    if_node = tree.nodes.find(&.kind.if?).not_nil!
    unless_node = tree.nodes.find(&.kind.unless?).not_nil!
    if_transfer = tree.resolve(if_node.children[1])
    unless_transfer = tree.resolve(unless_node.children[1])
    if_transfer.kind.break?.should be_true
    unless_transfer.kind.next?.should be_true
    common_break_next_text(result, if_transfer.span).should eq("break 4")
    common_break_next_text(result, unless_transfer.span).should eq("next 1")
    common_break_next_text(result, if_node.span).should eq("break 4 if ready?")
    common_break_next_text(result, unless_node.span).should eq("next 1 unless done?")
    tree.resolve(if_node.children[2]).kind.nop?.should be_true
    tree.resolve(unless_node.children[2]).kind.nop?.should be_true
  end

  it "keeps postfix controls outside operator expressions and transfer operands" do
    operator_rhs_source = "1 + break 2 if ready?\n"
    operator_rhs_result = common_break_next_parse(operator_rhs_source, "operator-rhs-postfix")
    operator_rhs_result.status.should eq(AdamasV2::ParseStatus::Complete), operator_rhs_result.issue.try(&.message)
    operator_rhs_tree = operator_rhs_result.tree.not_nil!
    operator_rhs_if = operator_rhs_tree.nodes.find(&.kind.if?).not_nil!
    operator_rhs_call = operator_rhs_tree.resolve(operator_rhs_if.children[1])
    operator_rhs_call.kind.call?.should be_true
    operator_rhs_call.name.should eq("+")
    operator_rhs_call.children.size.should eq(2)
    operator_rhs_break = operator_rhs_tree.resolve(operator_rhs_call.children[1])
    operator_rhs_break.kind.break?.should be_true
    common_break_next_text(operator_rhs_result, operator_rhs_break.span).should eq("break 2")
    operator_rhs_if_condition = operator_rhs_tree.resolve(operator_rhs_if.children[0])
    operator_rhs_if_condition.kind.call?.should be_true
    operator_rhs_if_condition.name.should eq("ready?")
    common_break_next_text(operator_rhs_result, operator_rhs_if.span).should eq("1 + break 2 if ready?")

    payload_source = "break 1 + 2 if ready?\n"
    payload_result = common_break_next_parse(payload_source, "transfer-payload-postfix")
    payload_result.status.should eq(AdamasV2::ParseStatus::Complete), payload_result.issue.try(&.message)
    payload_tree = payload_result.tree.not_nil!
    payload_if = payload_tree.nodes.find(&.kind.if?).not_nil!
    payload_break = payload_tree.resolve(payload_if.children[1])
    payload_break.kind.break?.should be_true
    common_break_next_text(payload_result, payload_break.span).should eq("break 1 + 2")
    payload_break.children.size.should eq(1)
    payload_operator = payload_tree.resolve(payload_break.children.first)
    payload_operator.kind.call?.should be_true
    payload_operator.name.should eq("+")
    payload_operator.children.map { |ref| payload_tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
    ])
    payload_if_condition = payload_tree.resolve(payload_if.children[0])
    payload_if_condition.kind.call?.should be_true
    payload_if_condition.name.should eq("ready?")
    common_break_next_text(payload_result, payload_if.span).should eq("break 1 + 2 if ready?")
  end

  it "admits a transfer in a standalone typed Proc without claiming a destination" do
    source = "->(item : Int32) { next item }\n"
    result = common_break_next_parse(source, "typed-proc")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    proc_literal = tree.nodes.find(&.kind.proc_literal?).not_nil!
    proc_children = proc_literal.children.map { |ref| tree.resolve(ref) }
    proc_children.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::ProcLiteralArrow,
      AdamasV2::SyntaxNodeKind::ProcLiteralParameter,
      AdamasV2::SyntaxNodeKind::ProcLiteralBody,
    ])
    proc_body = proc_children.last
    proc_body.children.size.should eq(1)
    transfer = tree.resolve(proc_body.children.first)
    transfer.kind.next?.should be_true
    transfer.children.size.should eq(1)
    value = tree.resolve(transfer.children.first)
    value.kind.var?.should be_true
    value.name.should eq("item")
    common_break_next_text(result, transfer.span).should eq("next item")
    common_break_next_text(result, proc_literal.span).should eq("->(item : Int32) { next item }")
  end

  it "composes preceding local work with While, Case, If, and Next" do
    source = <<-CRYSTAL
      class BreakNextInterpolationFrameShape
        private def scan : Int32
          bytes = 1
          cursor = 0
          while cursor < 1
            case bytes
            when 0x23_u8
              if cursor + 2 < 1
                cursor += 3
                next
              end
            end
            cursor = cursor + 1
          end
          cursor
        end
      end
      CRYSTAL

    result = common_break_next_parse(source, "interpolation-frame-shape")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    loop = tree.nodes.find(&.kind.while?).not_nil!
    case_node = tree.nodes.find(&.kind.case?).not_nil!
    if_node = tree.nodes.find(&.kind.if?).not_nil!
    transfer = tree.nodes.find(&.kind.next?).not_nil!
    loop_body = tree.resolve(loop.children[1])
    loop_body.kind.expressions?.should be_true
    loop_statements = loop_body.children.map { |child| tree.resolve(child) }
    loop_statements.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::Case,
      AdamasV2::SyntaxNodeKind::Assign,
    ])
    loop_statements[0].ref.should eq(case_node.ref)
    case_children = case_node.children.map { |child| tree.resolve(child) }
    case_children.size.should eq(2)
    case_arm = case_children[1]
    case_arm.kind.when_arm?.should be_true
    arm_children = case_arm.children.map { |child| tree.resolve(child) }
    arm_children.size.should eq(2)
    arm_children[0].kind.when_header?.should be_true
    when_body = arm_children[1]
    when_body.kind.when_body?.should be_true
    when_body.children.size.should eq(1)
    when_control = tree.resolve(when_body.children.first)
    when_control.ref.should eq(if_node.ref)
    if_children = if_node.children.map { |child| tree.resolve(child) }
    if_children.size.should eq(3)
    if_body = if_children[1]
    if_body.kind.expressions?.should be_true
    if_statements = if_body.children.map { |child| tree.resolve(child) }
    if_statements.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::OpAssign,
      AdamasV2::SyntaxNodeKind::Next,
    ])
    if_statements[1].ref.should eq(transfer.ref)
    common_break_next_text(result, if_statements[0].span).should eq("cursor += 3")
    common_break_next_text(result, transfer.span).should eq("next")
  end

  it "rejects a leading transfer in Pin's value-required entries without publishing a tree" do
    {
      {"call-argument", "consume(break 1)\n", "break"},
      {"plain-assignment-rhs", "result = next 1\n", "next"},
      {"compound-assignment-rhs", "counter = 0\ncounter += next 1\n", "next"},
      {"index-argument", "items[break 1]\n", "break"},
      {"array-element", "[break 1]\n", "break"},
      {"hash-key", "{break 1 => 2}\n", "break"},
      {"postfix-condition", "break if next\n", "next"},
      {"receiver", "break.foo\n", "break"},
    }.each do |label, source, marker|
      common_break_next_expect_rejected(source, label, marker)
    end
  end
end
