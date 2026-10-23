require "../spec_helper"

private def common_case_parse(source : String, label : String) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-case-spec", "mem://common-case/#{label}", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def common_case_text(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def common_case_parent(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : AdamasV2::SyntaxNode?
  tree.nodes.find { |candidate| candidate.children.includes?(node.ref) }
end

private def common_case_nodes(tree : AdamasV2::SyntaxTree) : Array(AdamasV2::SyntaxNode)
  tree.nodes.select(&.kind.case?).sort_by(&.span.start_byte)
end

private def common_case_assert_transfer_ancestry!(
  tree : AdamasV2::SyntaxTree,
  case_node : AdamasV2::SyntaxNode,
  transfer : AdamasV2::SyntaxNode,
  label : String,
) : Nil
  current = transfer
  body = nil.as(AdamasV2::SyntaxNode?)
  while parent = common_case_parent(tree, current)
    if parent.kind == AdamasV2::SyntaxNodeKind::WhenBody
      body = parent
      break
    end
    current = parent
  end

  body = body.not_nil!
  arm = common_case_parent(tree, body).not_nil!
  arm.kind.should eq(AdamasV2::SyntaxNodeKind::WhenArm), label
  common_case_parent(tree, arm).not_nil!.ref.should eq(case_node.ref), label
end

private def common_case_assert_shape!(revision : AdamasV2::SourceRevision, tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : Nil
  node.kind.should eq(AdamasV2::SyntaxNodeKind::Case)
  ending = node.end_span.not_nil!
  common_case_text(revision, ending).should eq("end")
  node.span.end_byte.should eq(ending.end_byte)
  common_case_text(revision, node.span).should start_with("case")

  children = node.children.map { |ref| tree.resolve(ref) }
  children.size.should be >= 3
  children.skip(1).each do |arm|
    if arm.kind == AdamasV2::SyntaxNodeKind::WhenArm
      arm_parts = arm.children.map { |ref| tree.resolve(ref) }
      arm_parts.size.should eq(2)
      header, body = arm_parts
      header.kind.should eq(AdamasV2::SyntaxNodeKind::WhenHeader)
      body.kind.should eq(AdamasV2::SyntaxNodeKind::WhenBody)
      common_case_text(revision, header.span).should start_with("when")
      body_nodes = body.children.map { |ref| tree.resolve(ref) }
      body_nodes.should_not be_empty
      body.span.start_byte.should eq(body_nodes.first.span.start_byte)
      body.span.end_byte.should eq(body_nodes.last.span.end_byte)
    else
      arm.kind.should eq(AdamasV2::SyntaxNodeKind::ElseArm)
      common_case_text(revision, arm.name_span.not_nil!).should eq("else")
      arm.children.should_not be_empty
    end
  end
end

private def common_case_assert_unsupported!(result : AdamasV2::ParseResult, label : String) : Nil
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{label}: #{result.issue.try(&.message)}"
  result.issue.should_not be_nil
  result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  result.tree.should be_nil
  result.root.should be_nil
end

describe "common Case grammar" do
  it "publishes a Case in an ordinary nominal method body with exact arms and end span" do
    source = "class Example\n  def choose(value)\n    case value\n    when 1\n      2\n    else\n      3\n    end\n  end\nend\n"
    revision, result = common_case_parse(source, "nominal-method")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    cases = common_case_nodes(tree)
    cases.size.should eq(1)
    case_node = cases.first
    common_case_assert_shape!(revision, tree, case_node)
    common_case_text(revision, case_node.span).should eq("case value\n    when 1\n      2\n    else\n      3\n    end")
    subject = tree.resolve(case_node.children.first)
    subject.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    subject.name.should eq("value")
    parent = common_case_parent(tree, case_node).not_nil!
    parent.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
  end

  it "keeps nested Case as the outer subject" do
    source = "case case value\nwhen 1\n  2\nelse\n  3\nend\nwhen 2\n  4\nelse\n  5\nend"
    revision, result = common_case_parse(source, "nested-subject")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    cases = common_case_nodes(tree)
    cases.size.should eq(2)
    outer, inner = cases
    common_case_assert_shape!(revision, tree, outer)
    common_case_assert_shape!(revision, tree, inner)
    common_case_text(revision, outer.span).should eq(source)
    common_case_text(revision, inner.span).should eq("case value\nwhen 1\n  2\nelse\n  3\nend")
    tree.resolve(outer.children.first).ref.should eq(inner.ref)
    common_case_parent(tree, inner).not_nil!.ref.should eq(outer.ref)
  end

  it "preserves a grouped nested Case in the outer subject slot" do
    source = "case (case value\nwhen 1\n  2\nelse\n  3\nend)\nwhen 2\n  4\nelse\n  5\nend"
    revision, result = common_case_parse(source, "grouped-subject")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    cases = common_case_nodes(tree)
    cases.size.should eq(2)
    outer, inner = cases
    common_case_assert_shape!(revision, tree, outer)
    common_case_assert_shape!(revision, tree, inner)
    group = tree.resolve(outer.children.first)
    group.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    common_case_text(revision, group.span).should eq("(case value\nwhen 1\n  2\nelse\n  3\nend)")
    group.children.size.should eq(1)
    tree.resolve(group.children.first).ref.should eq(inner.ref)
    common_case_parent(tree, group).not_nil!.ref.should eq(outer.ref)
    common_case_parent(tree, inner).not_nil!.ref.should eq(group.ref)
  end

  it "preserves a grouped Case as a direct call argument" do
    source = "consume((case value\nwhen 1\n  2\nelse\n  3\nend))"
    revision, result = common_case_parse(source, "grouped-call-argument")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    call = tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    common_case_text(revision, call.span).should eq(source)
    call.children.size.should eq(1)
    group = tree.resolve(call.children.first)
    group.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    common_case_text(revision, group.span).should eq("(case value\nwhen 1\n  2\nelse\n  3\nend)")
    group.children.size.should eq(1)
    case_node = tree.resolve(group.children.first)
    common_case_assert_shape!(revision, tree, case_node)
    common_case_parent(tree, group).not_nil!.ref.should eq(call.ref)
    common_case_parent(tree, case_node).not_nil!.ref.should eq(group.ref)
  end

  it "admits Case in a nominal method callback body under its actual Block" do
    source = "class Example\n  def visit(values)\n    values.each do |value|\n      case value\n      when 1\n        value\n      else\n        0\n      end\n    end\n  end\nend\n"
    revision, result = common_case_parse(source, "nominal-callback")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    cases = common_case_nodes(tree)
    cases.size.should eq(1)
    case_node = cases.first
    common_case_assert_shape!(revision, tree, case_node)
    common_case_text(revision, case_node.span).should eq("case value\n      when 1\n        value\n      else\n        0\n      end")
    block = common_case_parent(tree, case_node).not_nil!
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    wrapper = common_case_parent(tree, block).not_nil!
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    wrapper.children.size.should eq(2)
    call = tree.resolve(wrapper.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("each")
    tree.resolve(wrapper.children.last).ref.should eq(block.ref)
  end

  it "keeps the measured typed free-function Case route" do
    source = "def choose(value : Int32) : Int32\n  case value\n  when 1\n    2\n  else\n    3\n  end\nend\n"
    revision, result = common_case_parse(source, "typed-free-function")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    case_node = common_case_nodes(tree).first
    common_case_assert_shape!(revision, tree, case_node)
    common_case_text(revision, case_node.span).should eq("case value\n  when 1\n    2\n  else\n    3\n  end")
    function = tree.nodes.find(&.kind.function_def?).not_nil!
    function.span.start_byte.should eq(0)
    common_case_text(revision, function.span).should eq(source.chomp('\n'))
    ancestors = tree.nodes.select do |node|
      node.kind == AdamasV2::SyntaxNodeKind::FunctionBody &&
        node.span.start_byte <= case_node.span.start_byte && node.span.end_byte >= case_node.span.end_byte
    end
    ancestors.should_not be_empty
  end
end

describe "Case grammar boundaries" do
  it "publishes a top-level Case inside its callback block with the parameter binding" do
    source = "[1, 2].each do |item|\n  case item\n  when 1\n    item\n  else\n    0\n  end\nend\n"
    revision, result = common_case_parse(source, "top-level-callback")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    wrapper = tree.resolve(tree.root)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    wrapper.children.size.should eq(2)
    call = tree.resolve(wrapper.children[0])
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("each")
    block = tree.resolve(wrapper.children[1])
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.block_parameters.map(&.name).should eq(["item"])
    block.children.size.should eq(1)
    case_node = tree.resolve(block.children.first)
    common_case_assert_shape!(revision, tree, case_node)
    common_case_text(revision, case_node.span).should eq("case item\n  when 1\n    item\n  else\n    0\n  end")
    common_case_parent(tree, case_node).not_nil!.ref.should eq(block.ref)
    subject = tree.resolve(case_node.children.first)
    subject.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    subject.name.should eq("item")
    common_case_text(revision, subject.span).should eq("item")
  end

  it "publishes Case inside the shared untyped root method grammar" do
    source = "def choose(value)\n  case value\n  when 1\n    2\n  else\n    3\n  end\nend\n"
    revision, result = common_case_parse(source, "untyped-root-method")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    method = tree.resolve(tree.root)
    method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    method.name.should eq("choose")
    common_case_text(revision, method.span).should eq(source.chomp('\n'))
    method.children.size.should eq(2)

    signature = tree.resolve(method.children[0])
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.children.size.should eq(1)
    parameter = tree.resolve(signature.children.first)
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    parameter.name.should eq("value")
    common_case_text(revision, parameter.name_span.not_nil!).should eq("value")

    body = tree.resolve(method.children[1])
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    cases = common_case_nodes(tree)
    cases.size.should eq(1)
    case_node = cases.first
    common_case_assert_shape!(revision, tree, case_node)
    body.children.should eq([case_node.ref])
    common_case_parent(tree, case_node).not_nil!.ref.should eq(body.ref)
    subject = tree.resolve(case_node.children.first)
    subject.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    subject.name.should eq("value")
  end

  it "publishes Case-arm Break and Next as syntax without deciding their destinations" do
    sources = [
      {"top-level break", "break", "case 1\nwhen 1\n  break\nelse\n  0\nend\n"},
      {"top-level next", "next", "case 1\nwhen 1\n  next\nelse\n  0\nend\n"},
      {"free-function break", "break", "def visit(value : Int32) : Int32\n  case value\n  when 1\n    break\n  else\n    0\n  end\nend\n"},
      {"free-function next", "next", "def visit(value : Int32) : Int32\n  case value\n  when 1\n    next\n  else\n    0\n  end\nend\n"},
    ]

    sources.each do |label, token, source|
      revision, result = common_case_parse(source, "syntax-transfer-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      result.issue.should be_nil
      tree = result.tree.not_nil!
      case_nodes = common_case_nodes(tree)
      case_nodes.size.should eq(1), label
      case_node = case_nodes.first
      common_case_assert_shape!(revision, tree, case_node)
      start = source.index(token).not_nil!.to_i64
      transfer = tree.nodes.find do |node|
        (token == "break" ? node.kind.break? : node.kind.next?) && node.span.start_byte == start
      end.not_nil!
      common_case_text(revision, transfer.span).should eq(token), label
      common_case_assert_transfer_ancestry!(tree, case_node, transfer, label)
    end
  end

  it "rejects a CallWithBlock anywhere inside a Case subject without leaking a constructor error" do
    source = "class Example\n  def visit(value)\n    case (value.tap do\n      value\n    end)\n    when 1\n      2\n    else\n      3\n    end\n  end\nend\n"
    _, result = common_case_parse(source, "call-block-subject")
    common_case_assert_unsupported!(result, "CallWithBlock subject")
  end
end
