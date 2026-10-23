require "../spec_helper"

private def common_break_next_proc_extent_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-break-next-proc-extent", "mem://common-break-next-proc-extent/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def common_break_next_proc_extent_text(
  result : AdamasV2::ParseResult,
  span : AdamasV2::SourceSpan,
) : String
  span.validate_for!(result.revision)
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def common_break_next_proc_extent_statements(
  tree : AdamasV2::SyntaxTree,
  body : AdamasV2::SyntaxNode,
) : Array(AdamasV2::SyntaxNode)
  return [] of AdamasV2::SyntaxNode if body.children.empty?
  expression = tree.resolve(body.children.first)
  return expression.children.map { |child| tree.resolve(child) } if expression.kind.expressions?
  [expression]
end

describe "Common Break/Next expression boundaries" do
  it "validates adjacent transfer closers at the body tail and before a sibling" do
    source = "->(item : Int32) { next(item) }\n->(value : Int32) { next(value); value }\n"
    result = common_break_next_proc_extent_parse(source, "adjacent-tail-and-sibling")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    procs = tree.nodes.select(&.kind.proc_literal?).sort_by(&.span.start_byte)
    procs.size.should eq(2)

    first = procs[0]
    first_children = first.children.map { |ref| tree.resolve(ref) }
    first_body = first_children.last
    first_body.kind.proc_literal_body?.should be_true
    common_break_next_proc_extent_text(result, first_body.span).should eq("{ next(item) }")
    first_body.children.size.should eq(1)
    tail_transfer = tree.resolve(first_body.children.first)
    tail_transfer.kind.next?.should be_true
    common_break_next_proc_extent_text(result, tail_transfer.span).should eq("next(item")
    common_break_next_proc_extent_text(result, first.span).should eq("->(item : Int32) { next(item) }")

    second = procs[1]
    second_children = second.children.map { |ref| tree.resolve(ref) }
    second_body = second_children.last
    second_body.kind.proc_literal_body?.should be_true
    common_break_next_proc_extent_text(result, second_body.span).should eq("{ next(value); value }")
    second_body.children.size.should eq(2)
    sibling_transfer = tree.resolve(second_body.children[0])
    sibling_transfer.kind.next?.should be_true
    common_break_next_proc_extent_text(result, sibling_transfer.span).should eq("next(value")
    sibling_value = tree.resolve(second_body.children[1])
    sibling_value.kind.var?.should be_true
    sibling_value.name.should eq("value")
    common_break_next_proc_extent_text(result, sibling_value.span).should eq("value")
    common_break_next_proc_extent_text(result, second.span).should eq("->(value : Int32) { next(value); value }")
  end

  it "rejects direct transfers as ternary conditions" do
    {
      "break() ? 1 : 2",
      "next(1) ? 1 : 2",
    }.each_with_index do |source, index|
      result = common_break_next_proc_extent_parse(source, "ternary-condition-#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
    end
  end

  it "allows transfers in ternary arms" do
    source = "true ? break() : next(1)"
    result = common_break_next_proc_extent_parse(source, "ternary-transfer-arms")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    ternary = result.tree.not_nil!.nodes.find!(&.kind.ternary?)
    ternary.children.size.should eq(3)
    result.tree.not_nil!.resolve(ternary.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::Break)
    result.tree.not_nil!.resolve(ternary.children[2]).kind.should eq(AdamasV2::SyntaxNodeKind::Next)
  end

  it "rejects a direct transfer as a return payload" do
    source = "class ReturnTransfer\n  def run : Int32\n    return next 1\n  end\nend\n"
    result = common_break_next_proc_extent_parse(source, "return-transfer-payload")
    result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
    result.tree.should be_nil
  end

  it "propagates adjacent transfer extents through Assign and OpAssign before siblings" do
    source = <<-CR
      class TransferExtentAssignments
        def plain : Int32
          value = 1 + break(2)
          value
        end
        def compound : Int32
          value = 0
          value += 1 + next(2)
          value
        end
      end
      CR
    result = common_break_next_proc_extent_parse(source, "assignment-transfer-tail-siblings")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    bodies = tree.nodes.select(&.kind.method_body?).sort_by(&.span.start_byte)
    bodies.size.should eq(2)

    plain = common_break_next_proc_extent_statements(tree, bodies[0])
    plain.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::Assign,
      AdamasV2::SyntaxNodeKind::Var,
    ])
    plain_value = tree.resolve(plain[0].children.last)
    plain_value.kind.call?.should be_true
    plain_value.name.should eq("+")
    plain_transfer = tree.resolve(plain_value.children.last)
    plain_transfer.kind.break?.should be_true
    common_break_next_proc_extent_text(result, plain_transfer.span).should eq("break(2")
    plain_sibling = plain[1]
    plain_sibling.name.should eq("value")
    plain_sibling.span.start_byte.should be > plain_transfer.span.end_byte

    compound = common_break_next_proc_extent_statements(tree, bodies[1])
    compound.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::Assign,
      AdamasV2::SyntaxNodeKind::OpAssign,
      AdamasV2::SyntaxNodeKind::Var,
    ])
    compound_value = tree.resolve(compound[1].children.last)
    compound_value.kind.call?.should be_true
    compound_value.name.should eq("+")
    compound_transfer = tree.resolve(compound_value.children.last)
    compound_transfer.kind.next?.should be_true
    common_break_next_proc_extent_text(result, compound_transfer.span).should eq("next(2")
    compound[2].name.should eq("value")
    compound[2].span.start_byte.should be > compound_transfer.span.end_byte
  end

  it "propagates a transfer extent through a tail Return in a nominal method" do
    source = "class TransferExtentReturn\n  def run : Int32\n    return 1 + break(2)\n  end\nend\n"
    result = common_break_next_proc_extent_parse(source, "return-transfer-tail")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    method_body = tree.nodes.find!(&.kind.method_body?)
    statements = common_break_next_proc_extent_statements(tree, method_body)
    statements.size.should eq(1)
    return_node = statements.first
    return_node.kind.return?.should be_true
    returned_value = tree.resolve(return_node.children.first)
    returned_value.kind.call?.should be_true
    returned_value.name.should eq("+")
    transfer = tree.resolve(returned_value.children.last)
    transfer.kind.break?.should be_true
    common_break_next_proc_extent_text(result, transfer.span).should eq("break(2")
    common_break_next_proc_extent_text(result, return_node.span).should eq("return 1 + break(2")
  end

  it "propagates a nested adjacent transfer inside a non-adjacent Break payload" do
    source = "break 1 + next(2)\n3\n"
    result = common_break_next_proc_extent_parse(source, "nested-transfer-payload-sibling")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.expressions?.should be_true
    root.children.size.should eq(2)
    transfer = tree.resolve(root.children.first)
    transfer.kind.break?.should be_true
    payload = tree.resolve(transfer.children.first)
    payload.kind.call?.should be_true
    payload.name.should eq("+")
    nested_transfer = tree.resolve(payload.children.last)
    nested_transfer.kind.next?.should be_true
    common_break_next_proc_extent_text(result, nested_transfer.span).should eq("next(2")
    sibling = tree.resolve(root.children.last)
    sibling.kind.number_literal?.should be_true
    sibling.value.should eq("3")
    sibling.span.start_byte.should be > nested_transfer.span.end_byte
  end

  it "preserves physical siblings after postfix conditions and range RHS transfers" do
    {
      {"1 if true && next(2)\n3\n", "postfix-logical-transfer-sibling", "3"},
      {"1..2 + break(3)\n4\n", "range-transfer-sibling", "4"},
    }.each do |source, label, sibling_text|
      result = common_break_next_proc_extent_parse(source, label)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

      tree = result.tree.not_nil!
      root = tree.resolve(tree.root)
      root.kind.expressions?.should be_true
      root.children.size.should eq(2)
      expression = tree.resolve(root.children.first)
      expression.span.start_byte.should eq(0)
      sibling = tree.resolve(root.children.last)
      common_break_next_proc_extent_text(result, sibling.span).should eq(sibling_text)
      close_byte = source.index(')').not_nil!.to_i64
      sibling.span.start_byte.should be > close_byte
    end
  end

  it "advances call-block argument cursors over nested adjacent transfer closers" do
    cases = [
      {
        "single-call-argument",
        "consume(1 + break(2)) do\n  3\nend\n4\n",
        [AdamasV2::SyntaxNodeKind::Break],
      },
      {
        "multiple-call-arguments",
        "consume(1 + break(2), 2 + next(2)) do\n  3\nend\n4\n",
        [AdamasV2::SyntaxNodeKind::Break, AdamasV2::SyntaxNodeKind::Next],
      },
    ]

    cases.each do |label, source, transfer_kinds|
      result = common_break_next_proc_extent_parse(source, "call-block-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

      tree = result.tree.not_nil!
      root = tree.resolve(tree.root)
      root.kind.expressions?.should be_true
      root.children.size.should eq(2)
      wrapper = tree.resolve(root.children.first)
      wrapper.kind.call_with_block?.should be_true
      wrapper.children.size.should eq(2)

      call = tree.resolve(wrapper.children.first)
      call.kind.call?.should be_true
      call.name.should eq("consume")
      call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
      call.children.size.should eq(transfer_kinds.size)
      call.children.zip(transfer_kinds).each do |argument_ref, transfer_kind|
        argument = tree.resolve(argument_ref)
        argument.kind.call?.should be_true
        argument.name.should eq("+")
        transfer = tree.resolve(argument.children.last)
        transfer.kind.should eq(transfer_kind)
        expected_transfer_text = if transfer_kind == AdamasV2::SyntaxNodeKind::Break
                                   "break(2"
                                 else
                                   "next(2"
                                 end
        common_break_next_proc_extent_text(result, transfer.span).should eq(expected_transfer_text)
      end

      block = tree.resolve(wrapper.children.last)
      block.kind.block?.should be_true
      block.children.size.should eq(1)
      tree.resolve(block.children.first).value.should eq("3")

      sibling = tree.resolve(root.children.last)
      sibling.kind.number_literal?.should be_true
      sibling.value.should eq("4")
      sibling.span.start_byte.should be > wrapper.span.end_byte
    end
  end

  it "advances literal and expression-role cursors over adjacent transfer closers" do
    source = <<-CR
      class TransferContainerExtents
        def run : Int32
          array = [1 + break(2), 3]
          tuple = {1 + next(2), 3}
          hash = {1 + break(2) => 3}
          value = items[1 + break(2)]
          items[1 + next(2)] = 3
          1 + break(2)..3
          4
        end
      end
      CR
    result = common_break_next_proc_extent_parse(source, "literal-and-expression-role-cursors")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    method_body = tree.nodes.find!(&.kind.method_body?)
    statements = common_break_next_proc_extent_statements(tree, method_body)
    statements.size.should eq(7)
    statements.last.kind.number_literal?.should be_true
    statements.last.value.should eq("4")

    array = tree.resolve(statements[0].children.last)
    array.kind.should eq(AdamasV2::SyntaxNodeKind::NonemptyArrayLiteral)
    array.children.size.should eq(2)
    tuple = tree.resolve(statements[1].children.last)
    tuple.kind.should eq(AdamasV2::SyntaxNodeKind::TupleLiteral)
    tuple.children.size.should eq(2)

    transfers = tree.nodes.select { |node| node.kind.break? || node.kind.next? }
    transfers.size.should eq(6)
    transfers.each do |transfer|
      expected_text = transfer.kind.break? ? "break(2" : "next(2"
      common_break_next_proc_extent_text(result, transfer.span).should eq(expected_text)
    end
  end

  it "keeps signed-number operator branches narrow and source-bounded" do
    {
      {"break() +1", "+", AdamasV2::SyntaxNodeKind::Break, false},
      {"break() +1*2", "+", AdamasV2::SyntaxNodeKind::Break, true},
      {"break(1) +1", "+", AdamasV2::SyntaxNodeKind::Break, false},
      {"next() -1", "-", AdamasV2::SyntaxNodeKind::Next, false},
      {"return+1", "+", AdamasV2::SyntaxNodeKind::Return, false},
    }.each_with_index do |(source, operator, left_kind, product_rhs), index|
      result = common_break_next_proc_extent_parse(source, "signed-transfer-#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

      tree = result.tree.not_nil!
      tree.nodes.each { |node| node.span.validate_for!(result.revision) }
      expression = tree.resolve(tree.root)
      expression.kind.call?.should be_true
      expression.call_form.should eq(AdamasV2::CallForm::Operator)
      expression.name.should eq(operator)
      left = tree.resolve(expression.children.first)
      left.kind.should eq(left_kind)
      right = tree.resolve(expression.children.last)
      if product_rhs
        right.kind.call?.should be_true
        right.name.should eq("*")
      else
        right.kind.number_literal?.should be_true
      end
    end

    {
      "break() + 1",
      "break(1) + 1",
      "next() - 1",
    }.each_with_index do |source, index|
      result = common_break_next_proc_extent_parse(source, "spaced-transfer-sign-#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
      result.tree.should be_nil
    end
  end
  it "rejects a Return followed by a spaced binary value operator" do
    source = <<-CR
      class SpacedReturnBinaryValue
        def run
          return(1) + 2
        end
      end
    CR
    result = common_break_next_proc_extent_parse(source, "spaced-return-binary-value")
    result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
    result.tree.should be_nil
    result.root.should be_nil
  end
end
