require "../spec_helper"

private def nominal_constant_expression_result(source : String)
  unit = AdamasV2::SourceUnitKey.new("nominal-constant-expression-spec", "mem://nominal-constant-expression", "root")
  revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
  AdamasV2::Parser.new(revision).parse
end

private def nominal_constant_expression_text(span : AdamasV2::SourceSpan, revision : AdamasV2::SourceRevision) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

describe AdamasV2::Parser do
  it "publishes an arithmetic nominal constant RHS as an operator Call" do
    source = "class C\n  CHUNK = 8 * 1024\nend\n"
    result = nominal_constant_expression_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    owner = tree.resolve(tree.root)
    owner.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    body = tree.resolve(owner.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    body.children.size.should eq(1)

    assignment = tree.resolve(body.children.first)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    assignment.children.size.should eq(2)
    target = tree.resolve(assignment.children[0])
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    target.children.map { |ref| tree.resolve(ref).name.not_nil! }.should eq(["CHUNK"])
    nominal_constant_expression_text(target.span, result.revision).should eq("CHUNK")

    operator = tree.resolve(assignment.children[1])
    operator.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    operator.call_form.should eq(AdamasV2::CallForm::Operator)
    operator.name.should eq("*")
    operator.children.size.should eq(2)
    nominal_constant_expression_text(operator.span, result.revision).should eq("8 * 1024")
    nominal_constant_expression_text(operator.name_span.not_nil!, result.revision).should eq("*")

    left = tree.resolve(operator.children[0])
    left.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    nominal_constant_expression_text(left.span, result.revision).should eq("8")
    right = tree.resolve(operator.children[1])
    right.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    nominal_constant_expression_text(right.span, result.revision).should eq("1024")
  end

  it "publishes a direct nominal constant call RHS with its argument child" do
    source = "class C\n  VALUE = compute(1)\nend\n"
    result = nominal_constant_expression_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    owner = tree.resolve(tree.root)
    owner.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    body = tree.resolve(owner.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    body.children.size.should eq(1)

    assignment = tree.resolve(body.children.first)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    assignment.children.size.should eq(2)
    target = tree.resolve(assignment.children[0])
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    target.children.map { |ref| tree.resolve(ref).name.not_nil! }.should eq(["VALUE"])
    nominal_constant_expression_text(target.span, result.revision).should eq("VALUE")

    call = tree.resolve(assignment.children[1])
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    call.name.should eq("compute")
    call.children.size.should eq(1)
    nominal_constant_expression_text(call.span, result.revision).should eq("compute(1)")
    nominal_constant_expression_text(call.name_span.not_nil!, result.revision).should eq("compute")
    argument = tree.resolve(call.children.first)
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    nominal_constant_expression_text(argument.span, result.revision).should eq("1")
  end

  it "publishes a private nominal constant receiver call with its do block" do
    source = "module Base64\n" +
             "  private DECODE_TABLE = Array(UInt8).new(size: 256) do |i|\n" +
             "    case i.unsafe_chr\n" +
             "    when 'A'..'Z' then (i - 0x41).to_u8!\n" +
             "    when 'a'..'z' then (i - 0x47).to_u8!\n" +
             "    when '0'..'9' then (i + 0x04).to_u8!\n" +
             "    when '+', '-' then 0x3E_u8\n" +
             "    when '/', '_' then 0x3F_u8\n" +
             "    else               255_u8\n" +
             "    end\n" +
             "  end\n" +
             "end\n"
    result = nominal_constant_expression_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    owner = tree.resolve(tree.root)
    owner.kind.should eq(AdamasV2::SyntaxNodeKind::ModuleDef)
    body = tree.resolve(owner.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    body.children.size.should eq(1)

    visibility = tree.resolve(body.children.first)
    visibility.kind.should eq(AdamasV2::SyntaxNodeKind::VisibilityModifier)
    visibility.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
    visibility.span.start_byte.to_i.should eq(source.byte_index("private DECODE_TABLE"))
    visibility.span.end_byte.to_i.should eq(source.byte_index("\nend\n"))
    visibility.children.size.should eq(1)

    assignment = tree.resolve(visibility.children.first)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    assignment.children.size.should eq(2)
    target = tree.resolve(assignment.children[0])
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    target.children.map { |ref| tree.resolve(ref).name.not_nil! }.should eq(["DECODE_TABLE"])
    nominal_constant_expression_text(target.span, result.revision).should eq("DECODE_TABLE")

    attached = tree.resolve(assignment.children[1])
    attached.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    attached.children.size.should eq(2)
    attached.span.start_byte.to_i.should eq(source.byte_index("Array(UInt8)"))
    attached.span.end_byte.to_i.should eq(source.byte_index("\nend\n"))

    call = tree.resolve(attached.children[0])
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    call.name.should eq("new")
    call.children.size.should eq(2)
    nominal_constant_expression_text(call.span, result.revision).should eq("Array(UInt8).new(size: 256)")
    nominal_constant_expression_text(call.name_span.not_nil!, result.revision).should eq("new")
    tree.resolve(call.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::NamedArgument)

    block = tree.resolve(attached.children[1])
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.span.start_byte.to_i.should eq(source.byte_index("do |i|"))
    block.span.end_byte.to_i.should eq(source.byte_index("\nend\n"))
    block.block_parameters.map(&.name).should eq(["i"])
    block.children.size.should eq(1)
    tree.resolve(block.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Case)
    nominal_constant_expression_text(block.end_span.not_nil!, result.revision).should eq("end")
  end

  it "attaches a brace block to a visible nominal constant receiver call" do
    source = "module C\n" +
             "  VISIBLE = Builder.make(size: 1) { |item| item }\n" +
             "end\n"
    result = nominal_constant_expression_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    owner = tree.resolve(tree.root)
    owner.kind.should eq(AdamasV2::SyntaxNodeKind::ModuleDef)
    body = tree.resolve(owner.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    body.children.size.should eq(1)

    assignment = tree.resolve(body.children.first)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    target = tree.resolve(assignment.children[0])
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    target.children.map { |ref| tree.resolve(ref).name.not_nil! }.should eq(["VISIBLE"])

    attached = tree.resolve(assignment.children[1])
    attached.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    attached.children.size.should eq(2)
    attached.span.start_byte.to_i.should eq(source.byte_index("Builder.make"))
    attached.span.end_byte.to_i.should eq(source.byte_index("\nend\n"))

    call = tree.resolve(attached.children[0])
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    call.name.should eq("make")
    call.children.size.should eq(2)
    nominal_constant_expression_text(call.span, result.revision).should eq("Builder.make(size: 1)")
    nominal_constant_expression_text(call.name_span.not_nil!, result.revision).should eq("make")

    block = tree.resolve(attached.children[1])
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.block_parameters.map(&.name).should eq(["item"])
    block.children.size.should eq(1)
    item = tree.resolve(block.children.first)
    item.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    item.name.should eq("item")
    nominal_constant_expression_text(item.span, result.revision).should eq("item")
    nominal_constant_expression_text(block.end_span.not_nil!, result.revision).should eq("}")
  end

  it "keeps nested call-block parameters local to the value and restores the next sibling" do
    source = "module C\n" +
             "  private VALUE = Builder.make(size: 1) do |item|\n" +
             "    if item > 0\n" +
             "      Builder.consume(item) do |nested|\n" +
             "        nested + item\n" +
             "      end\n" +
             "    else\n" +
             "      item\n" +
             "    end\n" +
             "  end\n" +
             "  AFTER = item\n" +
             "end\n"
    result = nominal_constant_expression_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    owner = tree.resolve(tree.root)
    body = tree.resolve(owner.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    body.children.size.should eq(2)

    visibility = tree.resolve(body.children[0])
    visibility.kind.should eq(AdamasV2::SyntaxNodeKind::VisibilityModifier)
    visibility.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
    assignment = tree.resolve(visibility.children.first)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    outer = tree.resolve(assignment.children.last)
    outer.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    outer_call = tree.resolve(outer.children[0])
    outer_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    outer_call.name.should eq("make")
    outer_block = tree.resolve(outer.children[1])
    outer_block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    outer_block.block_parameters.map(&.name).should eq(["item"])
    outer_block.children.size.should eq(1)

    conditional = tree.resolve(outer_block.children.first)
    conditional.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    conditional.children.size.should eq(3)
    then_call_block = tree.resolve(conditional.children[1])
    then_call_block.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    nested_call = tree.resolve(then_call_block.children[0])
    nested_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    nested_call.name.should eq("consume")
    nested_block = tree.resolve(then_call_block.children[1])
    nested_block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    nested_block.block_parameters.map(&.name).should eq(["nested"])
    nested_block.children.size.should eq(1)
    sum = tree.resolve(nested_block.children.first)
    sum.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    sum.name.should eq("+")
    nested_value = tree.resolve(sum.children[0])
    nested_value.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    nested_value.name.should eq("nested")
    outer_value = tree.resolve(sum.children[1])
    outer_value.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    outer_value.name.should eq("item")

    after = tree.resolve(body.children[1])
    after.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    after_target = tree.resolve(after.children[0])
    after_target.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    after_target.children.map { |ref| tree.resolve(ref).name.not_nil! }.should eq(["AFTER"])
    after_value = tree.resolve(after.children[1])
    after_value.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    after_value.name.should eq("item")
    after_value.call_form.should eq(AdamasV2::CallForm::Implicit)
    after_value.children.should be_empty
  end

  it "continues a grouped block-call RHS through suffixes without inheriting outer locals" do
    grouped_source = "module C\n" +
                     "  VALUE = (Builder.make { |item| item }).size\n" +
                     "end\n"
    grouped = nominal_constant_expression_result(grouped_source)
    grouped.status.should eq(AdamasV2::ParseStatus::Complete), grouped.issue.try(&.message)
    grouped.issue.should be_nil

    grouped_tree = grouped.tree.not_nil!
    grouped_owner = grouped_tree.resolve(grouped_tree.root)
    grouped_body = grouped_tree.resolve(grouped_owner.children.last)
    grouped_assignment = grouped_tree.resolve(grouped_body.children.first)
    grouped_value = grouped_tree.resolve(grouped_assignment.children[1])
    grouped_value.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    grouped_value.name.should eq("size")
    grouped_value.call_form.should eq(AdamasV2::CallForm::Receiver)
    nominal_constant_expression_text(grouped_value.span, grouped.revision).should eq("(Builder.make { |item| item }).size")
    grouped_receiver = grouped_tree.resolve(grouped_value.children.first)
    grouped_receiver.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    attached = grouped_tree.resolve(grouped_receiver.children.first)
    attached.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    nominal_constant_expression_text(attached.span, grouped.revision).should eq("Builder.make { |item| item }")
    grouped_block = grouped_tree.resolve(attached.children[1])
    grouped_block.block_parameters.map(&.name).should eq(["item"])
    grouped_item = grouped_tree.resolve(grouped_block.children.first)
    grouped_item.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    grouped_item.name.should eq("item")

    ambient_source = "ambient = 7\n" +
                     "module C\n" +
                     "  VALUE = Builder.make(size: 1) do |item|\n" +
                     "    ambient\n" +
                     "  end\n" +
                     "end\n"
    ambient = nominal_constant_expression_result(ambient_source)
    ambient.status.should eq(AdamasV2::ParseStatus::Complete), ambient.issue.try(&.message)
    ambient.issue.should be_nil

    ambient_tree = ambient.tree.not_nil!
    ambient_root = ambient_tree.resolve(ambient_tree.root)
    ambient_root.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    ambient_root.children.size.should eq(2)
    ambient_owner = ambient_tree.resolve(ambient_root.children[1])
    ambient_owner.kind.should eq(AdamasV2::SyntaxNodeKind::ModuleDef)
    ambient_body = ambient_tree.resolve(ambient_owner.children.last)
    ambient_assignment = ambient_tree.resolve(ambient_body.children.first)
    ambient_block_call = ambient_tree.resolve(ambient_assignment.children.last)
    ambient_block_call.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    ambient_block = ambient_tree.resolve(ambient_block_call.children.last)
    ambient_block.block_parameters.map(&.name).should eq(["item"])
    ambient_value = ambient_tree.resolve(ambient_block.children.first)
    ambient_value.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    ambient_value.name.should eq("ambient")
    ambient_value.call_form.should eq(AdamasV2::CallForm::Implicit)
    ambient_value.children.should be_empty
  end

  it "does not publish a constant value when its attached do block is unterminated" do
    source = "module C\n" +
             "  VALUE = Builder.make(size: 1) do |item|\n" +
             "    item\n" +
             "end\n"
    result = nominal_constant_expression_result(source)
    result.status.should_not eq(AdamasV2::ParseStatus::Complete)
    result.tree.should be_nil
    result.issue.should_not be_nil
  end

  it "retains nominal assignment target and RHS layout guards" do
    typed = nominal_constant_expression_result("class C\n  CHUNK : Int32 = 1\nend\n")
    typed.status.should eq(AdamasV2::ParseStatus::Rejected)
    typed.tree.should be_nil
    typed_issue = typed.issue.not_nil!
    typed_issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
    nominal_constant_expression_text(typed_issue.range.as(AdamasV2::SourceSpan), typed.revision).should eq(":")

    compound = nominal_constant_expression_result("class C\n  CHUNK += 1\nend\n")
    compound.status.should eq(AdamasV2::ParseStatus::Rejected)
    compound.tree.should be_nil
    compound_issue = compound.issue.not_nil!
    compound_issue.code.should eq(AdamasV2::ParseIssueCode::InvalidAssignmentTarget)
    nominal_constant_expression_text(compound_issue.range.as(AdamasV2::SourceSpan), compound.revision).should eq("+=")

    line_break = nominal_constant_expression_result("class C\n  CHUNK =\n    8\nend\n")
    line_break.status.should eq(AdamasV2::ParseStatus::Unsupported)
    line_break.tree.should be_nil
    line_break_issue = line_break.issue.not_nil!
    line_break_issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    line_break_issue.message.should eq("nominal constant assignment value must follow '=' on the same line")
  end

  it "rejects a missing nominal constant RHS at the declaration terminator" do
    source = "class C\n  CHUNK =\nend\n"
    result = nominal_constant_expression_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.tree.should be_nil
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression)
    nominal_constant_expression_text(issue.range.as(AdamasV2::SourceSpan), result.revision).should eq("=")
  end
end
