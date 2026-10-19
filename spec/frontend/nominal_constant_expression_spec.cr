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
