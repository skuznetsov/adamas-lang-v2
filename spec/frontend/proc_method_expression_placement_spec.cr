require "../spec_helper"

private def proc_method_placement_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("proc-method-placement", "mem://proc-method-placement/source", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def proc_method_placement_var(tree : AdamasV2::SyntaxTree, name : String) : AdamasV2::SyntaxNode
  tree.nodes.find { |node| node.kind.var? && node.name == name }.not_nil!
end

private def proc_method_placement_proc(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxNode
  tree.nodes.find(&.kind.proc_literal?).not_nil!
end

private def proc_method_placement_child(
  tree : AdamasV2::SyntaxTree,
  node : AdamasV2::SyntaxNode,
  slot : Int32,
) : AdamasV2::SyntaxNode
  tree.resolve(node.children[slot])
end

private def proc_method_placement_text(
  tree : AdamasV2::SyntaxTree,
  span : AdamasV2::SourceSpan,
) : String
  String.new(tree.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

describe "Proc literals as method expression values" do
  it "admits a root assignment value and binds its Proc parameter" do
    source = "value = ->(seed : Int32) { seed }\nvalue"
    result = proc_method_placement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    assignment = tree.nodes.find(&.kind.assign?).not_nil!
    assignment.children.size.should eq(2)
    proc = tree.resolve(assignment.children[1])
    proc.kind.proc_literal?.should be_true
    body = proc_method_placement_child(tree, proc, proc.children.size - 1)
    body.kind.proc_literal_body?.should be_true
    proc_method_placement_var(tree, "seed").span.start_byte.should eq(body.children.map { |ref| tree.resolve(ref).span.start_byte }.min)
  end

  it "admits a method assignment value and preserves a captured parameter binding" do
    source = "def run(seed : Int32)\n  value = ->(item : Int32) { seed + item }\n  value\nend"
    result = proc_method_placement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    assignment = tree.nodes.find(&.kind.assign?).not_nil!
    proc = tree.resolve(assignment.children[1])
    proc.kind.proc_literal?.should be_true
    body = proc_method_placement_child(tree, proc, proc.children.size - 1)
    expression = tree.resolve(body.children.first)
    expression.call_form.should eq(AdamasV2::CallForm::Operator)
    expression.name.should eq("+")
    expression.children.map { |ref| tree.resolve(ref).name }.should eq(["seed", "item"])
    expression.children.each { |ref| tree.resolve(ref).kind.var?.should be_true }
  end

  it "uses the typed root callable body as the same Proc expression owner" do
    source = "def run(seed : Int32) : Int32\n  consume(->(item : Int32) { seed + item })\nend"
    result = proc_method_placement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    function = tree.nodes.find(&.kind.function_def?).not_nil!
    body = tree.resolve(function.children.last)
    body.kind.function_body?.should be_true
    call = tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    proc = tree.nodes.find(&.kind.proc_literal?).not_nil!
    tree.resolve(call.children.first).ref.should eq(proc.ref)
    expression = tree.resolve(tree.resolve(proc.children.last).children.first)
    expression.name.should eq("+")
    expression.children.map { |ref| tree.resolve(ref).name }.should eq(["seed", "item"])
    expression.children.each { |ref| tree.resolve(ref).kind.var?.should be_true }
  end

  it "admits a grouped method assignment without changing the expression-parent chain" do
    source = "def run(seed : Int32)\n  value = (->(item : Int32) { seed + item })\n  value\nend"
    result = proc_method_placement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    assignment = tree.nodes.find(&.kind.assign?).not_nil!
    group = tree.resolve(assignment.children[1])
    group.kind.expressions_paren?.should be_true
    group.children.size.should eq(1)
    tree.resolve(group.children.first).kind.proc_literal?.should be_true
    proc_method_placement_var(tree, "seed").kind.var?.should be_true
  end

  it "admits a Proc through a grouped ordinary call argument" do
    source = "consume((->(item : Int32) { item }))"
    result = proc_method_placement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    call = tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    group = tree.resolve(call.children.first)
    group.kind.expressions_paren?.should be_true
    proc = tree.resolve(group.children.first)
    proc.kind.proc_literal?.should be_true
    proc_method_placement_child(tree, proc, proc.children.size - 1).kind.proc_literal_body?.should be_true
  end

  it "admits a Proc as the receiver of an ordinary call" do
    source = "->(item : Int32) { item }.call(7)"
    result = proc_method_placement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    call = tree.nodes.find { |node| node.kind.call? && node.call_form == AdamasV2::CallForm::ReceiverParenthesized }.not_nil!
    call.children.size.should eq(2)
    proc = tree.resolve(call.children.first)
    proc.kind.proc_literal?.should be_true
    body = proc_method_placement_child(tree, proc, proc.children.size - 1)
    tree.resolve(body.children.first).name.should eq("item")
  end

  it "admits a Proc as a source-owned named argument value" do
    source = "consume(callback: ->(item : Int32) { item })"
    result = proc_method_placement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    argument = tree.nodes.find { |node| node.kind.named_argument? && node.name == "callback" }.not_nil!
    proc = tree.resolve(argument.children.first)
    proc.kind.proc_literal?.should be_true
    tree.resolve(proc_method_placement_child(tree, proc, proc.children.size - 1).children.first).name.should eq("item")
  end

  it "walks an ordinary statement sequence inside a conditional branch" do
    source = "def run(flag : Bool)\n  if flag\n    seen = 1\n    ->(item : Int32) { item }\n  else\n    0\n  end\nend"
    result = proc_method_placement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    conditional = tree.nodes.find(&.kind.if?).not_nil!
    branch = tree.resolve(conditional.children[1])
    branch.kind.expressions?.should be_true
    branch.children.size.should eq(2)
    tree.resolve(branch.children.first).kind.assign?.should be_true
    tree.resolve(branch.children.last).kind.proc_literal?.should be_true
  end

  it "admits a Proc returned from a method without changing its return edge" do
    source = "def run(seed : Int32)\n  return ->(item : Int32) { seed + item }\nend"
    result = proc_method_placement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    method_body = tree.resolve(method.children.last)
    body_expression = tree.resolve(method_body.children.first)
    transfer = if body_expression.kind.expressions?
                 tree.resolve(body_expression.children.first)
               else
                 body_expression
               end
    transfer.kind.return?.should be_true
    proc = tree.resolve(transfer.children.first)
    proc.kind.proc_literal?.should be_true
    value = tree.resolve(proc_method_placement_child(tree, proc, proc.children.size - 1).children.first)
    value.kind.call?.should be_true
    value.children.map { |ref| tree.resolve(ref).name }.should eq(["seed", "item"])
  end

  it "admits a Proc as an ordinary conditional branch value" do
    source = "def run(flag : Bool)\n  if flag\n    ->(item : Int32) { item }\n  else\n    0\n  end\nend"
    result = proc_method_placement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    conditional = tree.nodes.find(&.kind.if?).not_nil!
    branch = tree.resolve(conditional.children[1])
    branch.kind.proc_literal?.should be_true
    proc_method_placement_child(tree, branch, branch.children.size - 1).kind.proc_literal_body?.should be_true
  end

  it "allows a Proc parameter to shadow a method parameter inside its body" do
    source = "def run(value : Int32)\n  proc_value = ->(value : Int32) { value }\n  proc_value\nend"
    result = proc_method_placement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    proc = proc_method_placement_proc(tree)
    parameter = proc.children[1].try { |ref| tree.resolve(ref) }
    parameter.kind.proc_literal_parameter?.should be_true
    parameter.name.should eq("value")
    body = proc_method_placement_child(tree, proc, proc.children.size - 1)
    value = tree.resolve(body.children.first)
    value.kind.var?.should be_true
    value.name.should eq("value")
  end

  it "captures a method local assigned before the Proc expression" do
    source = "def run(seed : Int32)\n  captured = seed\n  proc_value = ->(item : Int32) { captured + item }\n  proc_value\nend"
    result = proc_method_placement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    proc = proc_method_placement_proc(tree)
    body = proc_method_placement_child(tree, proc, proc.children.size - 1)
    expression = tree.resolve(body.children.first)
    expression.children.map { |ref| tree.resolve(ref).name }.should eq(["captured", "item"])
    expression.children.each { |ref| tree.resolve(ref).kind.var?.should be_true }
  end

  it "composes nested method assignments around a Proc value" do
    source = "def run(seed : Int32)\n  outer = inner = ->(item : Int32) { seed + item }\n  outer\nend"
    result = proc_method_placement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    assignments = tree.nodes.select(&.kind.assign?)
    assignments.size.should eq(2)
    outer = assignments.find { |node| tree.resolve(node.children.first).name == "outer" }.not_nil!
    inner_assignment = tree.resolve(outer.children.last)
    inner_assignment.kind.assign?.should be_true
    tree.resolve(inner_assignment.children.last).kind.proc_literal?.should be_true
    proc_method_placement_var(tree, "seed").kind.var?.should be_true
  end

  it "admits a nested Proc value in a method assignment and preserves captures" do
    source = "def run(seed : Int32)\n  value = ->(item : Int32) { ->(inner : Int32) { seed + item + inner } }\n  value\nend"
    result = proc_method_placement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    assignment = tree.nodes.find do |node|
      node.kind.assign? && tree.resolve(node.children.first).name == "value"
    end.not_nil!
    outer_proc = tree.resolve(assignment.children.last)
    outer_proc.kind.proc_literal?.should be_true
    proc_method_placement_text(tree, outer_proc.span).should eq(
      "->(item : Int32) { ->(inner : Int32) { seed + item + inner } }"
    )
    outer_proc.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq([
      "ProcLiteralArrow", "ProcLiteralParameter", "ProcLiteralBody",
    ])
    outer_parameter = tree.resolve(outer_proc.children[1])
    outer_parameter.name.should eq("item")
    outer_body = tree.resolve(outer_proc.children.last)
    outer_body.children.size.should eq(1)

    inner_proc = tree.resolve(outer_body.children.first)
    inner_proc.kind.proc_literal?.should be_true
    proc_method_placement_text(tree, inner_proc.span).should eq(
      "->(inner : Int32) { seed + item + inner }"
    )
    inner_parameter = tree.resolve(inner_proc.children[1])
    inner_parameter.name.should eq("inner")
    inner_body = tree.resolve(inner_proc.children.last)
    proc_method_placement_text(tree, inner_body.span).should eq("{ seed + item + inner }")
    captured_reads = tree.nodes.select do |node|
      node.kind.var? && node.span.start_byte >= inner_body.span.start_byte &&
        node.span.end_byte <= inner_body.span.end_byte
    end.sort_by(&.span.start_byte)
    captured_reads.map(&.name).should eq(["seed", "item", "inner"])
    captured_reads.each do |read|
      proc_method_placement_text(tree, read.span).should eq(read.name.not_nil!)
    end
  end
end
