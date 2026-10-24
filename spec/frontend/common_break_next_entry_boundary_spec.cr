require "../spec_helper"

private def common_break_next_entry_boundary_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-break-next-entry-boundary", "mem://common-break-next-entry-boundary/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def common_break_next_entry_boundary_text(
  result : AdamasV2::ParseResult,
  span : AdamasV2::SourceSpan,
) : String
  span.validate_for!(result.revision)
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def common_break_next_entry_boundary_retype_node(
  node : AdamasV2::SyntaxNode,
  kind : AdamasV2::SyntaxNodeKind,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    kind,
    node.span,
    node.name,
    node.value,
    node.children,
    node.call_form,
    node.name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    node.end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span,
    node.multi_assignment_layout,
    node.external_parameter_name
  )
end

private def common_break_next_entry_boundary_rebuild_tree(
  tree : AdamasV2::SyntaxTree,
  &mutate : AdamasV2::SyntaxNode -> AdamasV2::SyntaxNode
) : AdamasV2::SyntaxTree
  nodes = tree.nodes.map { |node| yield node }
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

private def common_break_next_entry_boundary_rejected_at(
  source : String,
  label : String,
  marker : String,
) : Nil
  result = common_break_next_entry_boundary_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
  result.tree.should be_nil
  result.root.should be_nil
  issue = result.issue.not_nil!
  issue.range.should be_a(AdamasV2::SourceSpan)
  span = issue.range.as(AdamasV2::SourceSpan)
  span.validate_for!(result.revision)
  start_byte = source.index(marker).not_nil!.to_i64
  span.start_byte.should eq(start_byte)
  span.end_byte.should eq(start_byte + marker.bytesize.to_i64)
  common_break_next_entry_boundary_text(result, span).should eq(marker)
end

describe "common Break/Next entry boundaries" do
  it "keeps logical RHS transfers in And and Or operand slots" do
    source = "true && break 2\nfalse || next 1\n"
    result = common_break_next_entry_boundary_parse(source, "logical-rhs")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    and_node = tree.nodes.find(&.kind.and?).not_nil!
    and_node.children.size.should eq(2)
    and_left = tree.resolve(and_node.children.first)
    and_left.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    and_right = tree.resolve(and_node.children.last)
    and_right.kind.should eq(AdamasV2::SyntaxNodeKind::Break)
    and_right.children.size.should eq(1)
    common_break_next_entry_boundary_text(result, and_right.span).should eq("break 2")
    common_break_next_entry_boundary_text(result, and_node.span).should eq("true && break 2")

    or_node = tree.nodes.find(&.kind.or?).not_nil!
    or_node.children.size.should eq(2)
    or_left = tree.resolve(or_node.children.first)
    or_left.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    or_right = tree.resolve(or_node.children.last)
    or_right.kind.should eq(AdamasV2::SyntaxNodeKind::Next)
    or_right.children.size.should eq(1)
    common_break_next_entry_boundary_text(result, or_right.span).should eq("next 1")
    common_break_next_entry_boundary_text(result, or_node.span).should eq("false || next 1")
  end

  it "preserves excluded closing delimiters and the following root sibling" do
    source = "break()\nnext(1)\n1\n"
    result = common_break_next_entry_boundary_parse(source, "call-delimiter-siblings")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    root.children.size.should eq(3)
    break_node = tree.resolve(root.children[0])
    break_node.kind.should eq(AdamasV2::SyntaxNodeKind::Break)
    break_node.children.should be_empty
    common_break_next_entry_boundary_text(result, break_node.span).should eq("break")

    next_node = tree.resolve(root.children[1])
    next_node.kind.should eq(AdamasV2::SyntaxNodeKind::Next)
    next_node.children.size.should eq(1)
    common_break_next_entry_boundary_text(result, next_node.span).should eq("next(1")
    next_value = tree.resolve(next_node.children.first)
    next_value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    common_break_next_entry_boundary_text(result, next_value.span).should eq("1")

    sibling = tree.resolve(root.children[2])
    sibling.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    common_break_next_entry_boundary_text(result, sibling.span).should eq("1")
  end

  it "keeps postfix control outside adjacent payload and empty-call delimiters" do
    source = "break(1) if ready?\nnext() unless done?\n"
    result = common_break_next_entry_boundary_parse(source, "postfix-after-delimiter")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    if_node = tree.nodes.find(&.kind.if?).not_nil!
    if_node.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    if_body = tree.resolve(if_node.children[1])
    if_body.kind.should eq(AdamasV2::SyntaxNodeKind::Break)
    if_body.children.size.should eq(1)
    common_break_next_entry_boundary_text(result, if_body.span).should eq("break(1")
    common_break_next_entry_boundary_text(result, if_node.span).should eq("break(1) if ready?")
    tree.resolve(if_node.children[0]).name.should eq("ready?")

    unless_node = tree.nodes.find(&.kind.unless?).not_nil!
    unless_node.kind.should eq(AdamasV2::SyntaxNodeKind::Unless)
    unless_body = tree.resolve(unless_node.children[1])
    unless_body.kind.should eq(AdamasV2::SyntaxNodeKind::Next)
    unless_body.children.should be_empty
    common_break_next_entry_boundary_text(result, unless_body.span).should eq("next")
    common_break_next_entry_boundary_text(result, unless_node.span).should eq("next() unless done?")
    tree.resolve(unless_node.children[0]).name.should eq("done?")
  end

  it "authenticates a postfix transfer after its consumed close and rejects a forged keyword" do
    source = "break(1) if ready?\n"
    result = common_break_next_entry_boundary_parse(source, "consumed-close-postfix")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    control = tree.nodes.find(&.kind.if?).not_nil!
    body = tree.resolve(control.children[1])
    body.kind.should eq(AdamasV2::SyntaxNodeKind::Break)
    common_break_next_entry_boundary_text(result, body.span).should eq("break(1")
    source.byte_at(body.span.end_byte.to_i).should eq(')'.ord.to_u8)
    common_break_next_entry_boundary_text(result, control.span).should eq("break(1) if ready?")

    AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, tree.nodes).root.should eq(tree.root)
    error = expect_raises(ArgumentError) do
      common_break_next_entry_boundary_rebuild_tree(tree) do |node|
        if node.ref == control.ref
          common_break_next_entry_boundary_retype_node(node, AdamasV2::SyntaxNodeKind::Unless)
        else
          node
        end
      end
    end
    error.message.not_nil!.should contain("requires a validated postfix or legacy block layout")
  end

  it "rejects a transfer wrapped by postfix control inside a call argument" do
    common_break_next_entry_boundary_rejected_at(
      "consume(break if ready?)\n",
      "postfix-condition-in-call",
      "break"
    )
  end

  it "rejects a transfer as compound RHS while retaining ordinary newline RHS parsing" do
    positive_source = "counter = [] of Int32\ncounter +=\n  [] of Int32\n"
    positive = common_break_next_entry_boundary_parse(positive_source, "compound-newline-positive")
    positive.status.should eq(AdamasV2::ParseStatus::Complete), positive.issue.try(&.message)
    positive_tree = positive.tree.not_nil!
    positive_write = positive_tree.nodes.find(&.kind.op_assign?).not_nil!
    positive_target = positive_tree.resolve(positive_write.children.first)
    positive_target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    positive_value = positive_tree.resolve(positive_write.children.last)
    positive_value.kind.should eq(AdamasV2::SyntaxNodeKind::ArrayLiteral)
    common_break_next_entry_boundary_text(positive, positive_write.span).should eq("counter +=\n  [] of Int32")
    common_break_next_entry_boundary_text(positive, positive_value.span).should eq("[] of Int32")

    negative_source = "class CompoundTransferRhs\n  def update : Int32\n    counter = 0\n    counter +=\n      next 1\n    counter\n  end\nend\n"
    common_break_next_entry_boundary_rejected_at(negative_source, "compound-transfer-rhs", "next")
  end

  it "rejects a direct Break signed transfer in a typed local initializer" do
    common_break_next_entry_boundary_rejected_at(
      "class TypedLocalBreakTransferProbe\n  def run\n    value : Int32 = break+1\n  end\nend\n",
      "typed-local-break-signed-transfer",
      "break"
    )
  end

  it "rejects a direct Next signed transfer in a typed local initializer" do
    common_break_next_entry_boundary_rejected_at(
      "class TypedLocalNextTransferProbe\n  def run\n    value : Int32 = next-1\n  end\nend\n",
      "typed-local-next-signed-transfer",
      "next"
    )
  end

  it "admits a grouped signed transfer in a typed local initializer" do
    source = "class TypedLocalGroupedTransferProbe\n  def run\n    value : Int32 = (break+1)\n  end\nend\n"
    result = common_break_next_entry_boundary_parse(source, "typed-local-grouped-signed-transfer")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "run" }.not_nil!
    method.children.size.should eq(2)
    signature = tree.resolve(method.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    body = tree.resolve(method.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    declaration = tree.nodes.find(&.kind.typed_local_declaration?).not_nil!
    body.children.should eq([declaration.ref])
    declaration.children.size.should eq(3)
    target = tree.resolve(declaration.children[0])
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("value")
    type = tree.resolve(declaration.children[1])
    type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    common_break_next_entry_boundary_text(result, type.span).should eq("Int32")
    common_break_next_entry_boundary_text(result, declaration.span).should eq("value : Int32 = (break+1)")

    grouped = tree.resolve(declaration.children[2])
    grouped.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    common_break_next_entry_boundary_text(result, grouped.span).should eq("(break+1)")
    grouped.children.size.should eq(1)
    operator = tree.resolve(grouped.children.first)
    operator.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    operator.name.should eq("+")
    common_break_next_entry_boundary_text(result, operator.span).should eq("break+1")
    operator.children.size.should eq(2)
    transfer = tree.resolve(operator.children[0])
    transfer.kind.should eq(AdamasV2::SyntaxNodeKind::Break)
    transfer.children.should be_empty
    common_break_next_entry_boundary_text(result, transfer.span).should eq("break")
    number = tree.resolve(operator.children[1])
    number.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    common_break_next_entry_boundary_text(result, number.span).should eq("1")
  end

  it "rejects a Break as the first tuple literal element" do
    source = "class TupleFirstBreakTransferProbe\n  def run\n    {break+1, 2}\n  end\nend\n"
    common_break_next_entry_boundary_rejected_at(source, "tuple-first-break-transfer", "break")
  end

  it "rejects a Next in a later tuple literal element" do
    source = "class TupleLaterNextTransferProbe\n  def run\n    {1, next-2}\n  end\nend\n"
    common_break_next_entry_boundary_rejected_at(source, "tuple-later-next-transfer", "next")
  end

  it "admits grouped signed transfers as tuple literal elements" do
    source = "class TupleGroupedTransfersProbe\n  def run\n    {(break+1), (next-2)}\n  end\nend\n"
    result = common_break_next_entry_boundary_parse(source, "tuple-grouped-signed-transfers")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    tuple = tree.nodes.find(&.kind.tuple_literal?).not_nil!
    tuple.children.size.should eq(2)
    common_break_next_entry_boundary_text(result, tuple.span).should eq("{(break+1), (next-2)}")

    [
      {AdamasV2::SyntaxNodeKind::Break, "+", "break+1", "(break+1)", "break", "1"},
      {AdamasV2::SyntaxNodeKind::Next, "-", "next-2", "(next-2)", "next", "2"},
    ].each_with_index do |(transfer_kind, operator_name, operator_source, group_source, keyword_source, number_source), index|
      grouped = tree.resolve(tuple.children[index])
      grouped.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
      common_break_next_entry_boundary_text(result, grouped.span).should eq(group_source)
      grouped.children.size.should eq(1)
      operator = tree.resolve(grouped.children.first)
      operator.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      operator.name.should eq(operator_name)
      common_break_next_entry_boundary_text(result, operator.span).should eq(operator_source)
      operator.children.size.should eq(2)
      transfer = tree.resolve(operator.children.first)
      transfer.kind.should eq(transfer_kind)
      transfer.children.should be_empty
      common_break_next_entry_boundary_text(result, transfer.span).should eq(keyword_source)
      number = tree.resolve(operator.children.last)
      number.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      common_break_next_entry_boundary_text(result, number.span).should eq(number_source)
    end
  end

  it "rejects a transfer in a Case subject" do
    source = "case break+1\nwhen 1\n  1\nend\n"
    common_break_next_entry_boundary_rejected_at(source, "case-subject-break-transfer", "break")
  end

  it "rejects a transfer in the first When condition" do
    source = "case 1\nwhen next-2\n  1\nend\n"
    common_break_next_entry_boundary_rejected_at(source, "when-first-next-transfer", "next")
  end

  it "rejects a transfer in a later When condition" do
    source = "case 1\nwhen 1, break+1\n  1\nend\n"
    common_break_next_entry_boundary_rejected_at(source, "when-later-break-transfer", "break")
  end

  it "rejects a transfer in the root prefix If condition" do
    source = "if break+1\n  1\nend\n"
    common_break_next_entry_boundary_rejected_at(source, "root-prefix-if-break-condition", "break")
  end

  it "rejects a transfer in the root prefix Elsif condition" do
    source = "if true\n  1\nelsif next-2\n  2\nend\n"
    common_break_next_entry_boundary_rejected_at(source, "root-prefix-elsif-next-condition", "next")
  end

  it "rejects a transfer in the root While condition" do
    source = "while break+1\n  1\nend\n"
    common_break_next_entry_boundary_rejected_at(source, "root-while-break-condition", "break")
  end

  it "admits grouped transfers in Case subjects and When conditions" do
    source = "case (break+1)\nwhen (next-2), (break+3)\n  1\nend\n"
    result = common_break_next_entry_boundary_parse(source, "grouped-case-condition-transfers")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    case_node = tree.nodes.find(&.kind.case?).not_nil!
    subject = tree.resolve(case_node.children.first)
    subject.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    common_break_next_entry_boundary_text(result, subject.span).should eq("(break+1)")
    arm = tree.resolve(case_node.children[1])
    arm.kind.should eq(AdamasV2::SyntaxNodeKind::WhenArm)
    header = tree.resolve(arm.children.first)
    header.kind.should eq(AdamasV2::SyntaxNodeKind::WhenHeader)
    header.children.size.should eq(2)
    first_condition = tree.resolve(header.children[0])
    second_condition = tree.resolve(header.children[1])
    first_condition.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    second_condition.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    common_break_next_entry_boundary_text(result, first_condition.span).should eq("(next-2)")
    common_break_next_entry_boundary_text(result, second_condition.span).should eq("(break+3)")
  end

  it "admits grouped transfers in root prefix If and Elsif conditions" do
    source = "if (break+1)\n  1\nelsif (next-2)\n  2\nend\n"
    result = common_break_next_entry_boundary_parse(source, "grouped-root-prefix-if-elsif-transfers")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    root_if = tree.nodes.find do |node|
      node.kind.if? && common_break_next_entry_boundary_text(result, node.span).starts_with?("if ")
    end.not_nil!
    root_condition = tree.resolve(root_if.children[0])
    root_condition.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    common_break_next_entry_boundary_text(result, root_condition.span).should eq("(break+1)")
    elsif_if = tree.resolve(root_if.children[2])
    elsif_if.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    common_break_next_entry_boundary_text(result, elsif_if.span).should start_with("elsif ")
    elsif_condition = tree.resolve(elsif_if.children[0])
    elsif_condition.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    common_break_next_entry_boundary_text(result, elsif_condition.span).should eq("(next-2)")
  end

  it "admits a grouped transfer in the root While condition" do
    source = "while (break+1)\n  1\nend\n"
    result = common_break_next_entry_boundary_parse(source, "grouped-root-while-transfer")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    while_node = tree.nodes.find(&.kind.while?).not_nil!
    condition = tree.resolve(while_node.children.first)
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    common_break_next_entry_boundary_text(result, condition.span).should eq("(break+1)")
  end

  it "rejects a Break in a typed property initializer" do
    source = "class TypedPropertyBreakTransferProbe\n  property value : Int32 = break+1\nend\n"
    common_break_next_entry_boundary_rejected_at(source, "typed-property-break-transfer", "break")
  end

  it "rejects a Next in an untyped property initializer" do
    source = "class UntypedPropertyNextTransferProbe\n  property value = next 1\nend\n"
    common_break_next_entry_boundary_rejected_at(source, "untyped-property-next-transfer", "next")
  end

  it "rejects a Break in a nominal constant initializer" do
    source = "class NominalConstantBreakTransferProbe\n  Value = break 1\nend\n"
    common_break_next_entry_boundary_rejected_at(source, "nominal-constant-break-transfer", "break")
  end

  it "keeps CVar initializer transfer rejection" do
    source = "class CVarNextTransferProbe\n  @@value = next 1\nend\n"
    common_break_next_entry_boundary_rejected_at(source, "cvar-next-transfer-preservation", "next")
  end
end
