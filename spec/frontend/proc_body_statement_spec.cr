require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def proc_body_statement_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("proc-body-statement", "mem://proc-body-statement/spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def proc_body_statement_text(
  result : AdamasV2::ParseResult,
  span : AdamasV2::SourceSpan,
) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def proc_body_statement_outer_literal(
  tree : AdamasV2::SyntaxTree,
  node : AdamasV2::SyntaxNode,
) : AdamasV2::SyntaxNode?
  return node if node.kind.proc_literal?

  node.children.each do |child_ref|
    found = proc_body_statement_outer_literal(tree, tree.resolve(child_ref))
    return found unless found.nil?
  end

  nil
end

private def proc_body_statement_body(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxNode
  literal = proc_body_statement_outer_literal(tree, tree.resolve(tree.root)).not_nil!
  tree.resolve(literal.children.last)
end

private def proc_body_statement_replace_node(
  node : AdamasV2::SyntaxNode,
  kind : AdamasV2::SyntaxNodeKind,
  children : Array(AdamasV2::NodeRef),
  call_form : AdamasV2::CallForm?,
  name_span : AdamasV2::SourceSpan?,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    kind,
    node.span,
    node.name,
    node.value,
    children,
    call_form,
    name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    node.end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span
  )
end

private def proc_body_statement_rebuild_tree(
  tree : AdamasV2::SyntaxTree,
  label : String,
  &mutate : AdamasV2::SyntaxNode -> AdamasV2::SyntaxNode
) : AdamasV2::SyntaxTree
  arena = AdamasV2::ArenaId.create(tree.revision, label)
  nodes = tree.nodes.map do |node|
    ref = AdamasV2::NodeRef.new(arena, node.ref.index)
    children = node.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
    rebuilt = AdamasV2::SyntaxNode.new(
      ref,
      node.kind,
      node.span,
      node.name,
      node.value,
      children,
      node.call_form,
      node.name_span,
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span,
      node.integer_literal,
      node.block_parameters,
      node.header_span
    )
    yield rebuilt
  end
  root = AdamasV2::NodeRef.new(arena, tree.root.index)
  AdamasV2::SyntaxTree.new(tree.revision, arena, root, nodes)
end

private def proc_body_statement_rebind_tree(
  tree : AdamasV2::SyntaxTree,
  source : String,
  label : String,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, label)
  nodes = tree.nodes.map do |node|
    ref = AdamasV2::NodeRef.new(arena, node.ref.index)
    span = AdamasV2::SourceSpan.new(revision, node.span.start_byte, node.span.end_byte)
    children = node.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
    AdamasV2::SyntaxNode.new(
      ref,
      node.kind,
      span,
      node.name,
      node.value,
      children,
      node.call_form,
      node.name_span.try { |name_span| AdamasV2::SourceSpan.new(revision, name_span.start_byte, name_span.end_byte) },
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span.try { |end_span| AdamasV2::SourceSpan.new(revision, end_span.start_byte, end_span.end_byte) },
      node.integer_literal,
      node.block_parameters.map do |parameter|
        AdamasV2::BlockParameterMetadata.new(
          parameter.name,
          AdamasV2::SourceSpan.new(revision, parameter.name_span.start_byte, parameter.name_span.end_byte)
        )
      end,
      node.header_span.try { |header_span| AdamasV2::SourceSpan.new(revision, header_span.start_byte, header_span.end_byte) }
    )
  end
  root = AdamasV2::NodeRef.new(arena, tree.root.index)
  AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
end

private def proc_body_statement_parse_source(parameter : String, body : String) : String
  "->(#{parameter}) { #{body} }"
end

private def proc_body_statement_expect_unsupported(source : String) : AdamasV2::ParseResult
  result = proc_body_statement_parse(source)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{source}: #{result.issue.try(&.message)}"
  result.tree.should be_nil
  result.root.should be_nil
  issue = result.issue.not_nil!
  issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  span = issue.range.as(AdamasV2::SourceSpan)
  span.validate_for!(result.revision)
  span.end_byte.should be > span.start_byte
  result
end

private def proc_body_statement_expect_expression(
  label : String,
  source : String,
  expected_kind : String,
) : AdamasV2::SyntaxNode
  result = proc_body_statement_parse(source)
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
  tree = result.tree.not_nil!
  body = proc_body_statement_body(tree)
  body.children.size.should eq(1), label
  expression = tree.resolve(body.children.first)
  expression.kind.to_s.should eq(expected_kind), label
  expression
end

private def proc_body_statement_expect_call(
  label : String,
  source : String,
  expected_form : AdamasV2::CallForm,
  expected_children : Int32,
) : AdamasV2::SyntaxNode
  expression = proc_body_statement_expect_expression(label, source, "Call")
  expression.call_form.should eq(expected_form), label
  expression.children.size.should eq(expected_children), label
  expression
end

describe "bounded typed Proc body statements" do
  it "publishes multiline statements as direct ordered body children with exact spans" do
    source = "->(seed : Int32) {\n  local = seed\n  local = local + 1\n  local\n}"
    result = proc_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    body = proc_body_statement_body(tree)
    body.children.size.should eq(3)
    proc_body_statement_text(result, body.span).should eq("{\n  local = seed\n  local = local + 1\n  local\n}")

    statements = body.children.map { |ref| tree.resolve(ref) }
    statements.map(&.kind.to_s).should eq(["Assign", "Assign", "Var"])
    statements.map { |node| proc_body_statement_text(result, node.span) }.should eq([
      "local = seed",
      "local = local + 1",
      "local",
    ])

    first_target = tree.resolve(statements[0].children.first)
    first_value = tree.resolve(statements[0].children.last)
    first_target.kind.var?.should be_true
    first_target.name.should eq("local")
    first_value.kind.var?.should be_true
    first_value.name.should eq("seed")

    second_value = tree.resolve(statements[1].children.last)
    second_value.kind.call?.should be_true
    second_value.call_form.should eq(AdamasV2::CallForm::Operator)
    second_value.name.should eq("+")
    second_value.children.map { |ref| tree.resolve(ref).name }.should eq(["local", nil])
    statements.last.kind.var?.should be_true
    statements.last.name.should eq("local")
  end

  it "admits an empty braced body with zero children and an exact delimiter span" do
    ["->(value : Int32) {}", "->(value : Int32) { # empty\r\n}"].each do |source|
      result = proc_body_statement_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      body = proc_body_statement_body(tree)
      body.children.should be_empty
      body_start = source.index('{').not_nil!
      body_end = source.rindex('}').not_nil! + 1
      body.span.start_byte.should eq(body_start.to_i64)
      body.span.end_byte.should eq(body_end.to_i64)
      proc_body_statement_text(result, body.span).should eq(source[body_start...body_end])
    end
  end

  it "admits measured do/end Proc bodies as direct ordered statements" do
    cases = [
      {"inline", "->(x : Int32) do x end\n", ["Var"] of String},
      {"multiple", "->(x : Int32) do\n  value = x\n  value\nend\n", ["Assign", "Var"] of String},
      {"after newline", "->(x : Int32)\ndo\n  x\nend\n", ["Var"] of String},
      {"after comment", "->(x : Int32) # body follows\ndo\n  x\nend\n", ["Var"] of String},
      {"CRLF", "->(x : Int32)\r\ndo\r\n  x\r\nend\r\n", ["Var"] of String},
    ]

    cases.each do |label, source, expected_kinds|
      result = proc_body_statement_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      body = proc_body_statement_body(tree)
      body.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(expected_kinds), label
      body_start = source.index("do").not_nil!
      body_end = source.rindex("end").not_nil! + "end".bytesize
      body.span.start_byte.should eq(body_start.to_i64), label
      body.span.end_byte.should eq(body_end.to_i64), label
      proc_body_statement_text(result, body.span).should eq(source[body_start...body_end]), label
      body.children.each do |ref|
        child = tree.resolve(ref)
        child.span.start_byte.should be >= body.span.start_byte + 2, label
        child.span.end_byte.should be <= body.span.end_byte - 3, label
      end
    end
  end

  it "keeps nested condition terminators and following outer statements outside a Proc body" do
    do_source = <<-CR
      consume(->(seed : Int32) do
        value = if seed > 0
          seed
        else
          0
        end
        value
      end)
      1
    CR
    result = proc_body_statement_parse(do_source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    body = proc_body_statement_body(tree)
    body.children.size.should eq(2)
    assignment = tree.resolve(body.children.first)
    assignment.kind.assign?.should be_true
    tree.resolve(assignment.children[1]).kind.if?.should be_true
    tree.resolve(body.children.last).kind.var?.should be_true
    body_text = proc_body_statement_text(result, body.span)
    body_text.should contain("value = if seed > 0")
    body_text.should_not contain("consume")
    body.span.end_byte.should be < do_source.rindex("1").not_nil!.to_i64
    do_outer_one_start = do_source.rindex("1").not_nil!.to_i64
    do_outer_one = tree.nodes.find do |node|
      node.span.start_byte == do_outer_one_start && node.span.end_byte == do_outer_one_start + 1
    end.not_nil!
    tree.resolve(do_outer_one.ref).kind.number_literal?.should be_true
    proc_body_statement_text(result, do_outer_one.span).should eq("1")

    # Same assignment/conditional under the already admitted braced delimiter
    # isolates statement ownership from the new do/end boundary.
    brace_source = <<-CR
      consume(->(seed : Int32) {
        value = if seed > 0
          seed
        else
          0
        end
        value
      })
      1
    CR
    brace_result = proc_body_statement_parse(brace_source)
    brace_result.status.should eq(AdamasV2::ParseStatus::Complete), brace_result.issue.try(&.message)
    brace_tree = brace_result.tree.not_nil!
    brace_body = proc_body_statement_body(brace_tree)
    brace_body.children.size.should eq(2)
    brace_assignment = brace_tree.resolve(brace_body.children.first)
    brace_assignment.kind.assign?.should be_true
    brace_tree.resolve(brace_assignment.children[1]).kind.if?.should be_true
    brace_tree.resolve(brace_body.children.last).kind.var?.should be_true
    brace_body.span.end_byte.should be < brace_source.rindex("1").not_nil!.to_i64
    brace_outer_one_start = brace_source.rindex("1").not_nil!.to_i64
    brace_outer_one = brace_tree.nodes.find do |node|
      node.span.start_byte == brace_outer_one_start && node.span.end_byte == brace_outer_one_start + 1
    end.not_nil!
    brace_tree.resolve(brace_outer_one.ref).kind.number_literal?.should be_true
    proc_body_statement_text(brace_result, brace_outer_one.span).should eq("1")
  end

  it "admits a prefix If as a direct Proc body statement under both delimiters" do
    simple = proc_body_statement_parse("->(flag : Bool, value : Int32) { value }")
    simple.status.should eq(AdamasV2::ParseStatus::Complete), simple.issue.try(&.message)

    sources = [
      "->(flag : Bool, value : Int32) do\n  if flag\n    value\n  else\n    0\n  end\nend\n",
      "->(flag : Bool, value : Int32) {\n  if flag\n    value\n  else\n    0\n  end\n}\n",
    ]
    sources.each do |source|
      result = proc_body_statement_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      body = proc_body_statement_body(tree)
      body.children.size.should eq(1)
      conditional = tree.resolve(body.children.first)
      conditional.kind.if?.should be_true
      conditional.children.size.should eq(3)
      condition = tree.resolve(conditional.children[0])
      condition.kind.var?.should be_true
      condition.name.should eq("flag")
      proc_body_statement_text(result, condition.span).should eq("flag")
      value = tree.resolve(conditional.children[1])
      value.kind.var?.should be_true
      value.name.should eq("value")
      proc_body_statement_text(result, conditional.span).should contain("if flag")
      proc_body_statement_text(result, conditional.span).should contain("end")
    end
  end

  it "admits a prefix Unless as a direct Proc body statement" do
    source = "->(flag : Bool, value : Int32) { unless flag\n  value\nelse\n  0\nend }"
    result = proc_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    body = proc_body_statement_body(tree)
    body.children.size.should eq(1)
    conditional = tree.resolve(body.children.first)
    conditional.kind.unless?.should be_true
    condition = tree.resolve(conditional.children.first)
    condition.kind.var?.should be_true
    condition.name.should eq("flag")
    proc_body_statement_text(result, conditional.span).should eq("unless flag\n  value\nelse\n  0\nend")
  end

  it "keeps the same method-owned Proc admitted when a prefix If condition is a local assignment" do
    baseline_source = <<-CR
      class ProcConditionalAssignmentIf
        def run(flag : Bool, seed : Int32)
          continuation = ->(value : Int32) {
            if flag
              local
            else
              seed
            end
          }
        end
      end
    CR
    baseline = proc_body_statement_parse(baseline_source)
    baseline.status.should eq(AdamasV2::ParseStatus::Complete), baseline.issue.try(&.message)
    baseline_tree = baseline.tree.not_nil!
    baseline_if = baseline_tree.resolve(proc_body_statement_body(baseline_tree).children.first)
    baseline_if.kind.if?.should be_true
    baseline_condition = baseline_tree.resolve(baseline_if.children.first)
    baseline_condition.kind.var?.should be_true
    baseline_condition.name.should eq("flag")
    baseline_true = baseline_tree.resolve(baseline_if.children[1])
    baseline_true.kind.call?.should be_true
    baseline_true.call_form.should eq(AdamasV2::CallForm::Implicit)
    baseline_true.name.should eq("local")
    baseline_true.children.should be_empty

    source = <<-CR
      class ProcConditionalAssignmentIf
        def run(flag : Bool, seed : Int32)
          continuation = ->(value : Int32) {
            if local = flag
              local
            else
              seed
            end
          }
        end
      end
    CR
    result = proc_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    body = proc_body_statement_body(tree)
    body.children.size.should eq(1)
    conditional = tree.resolve(body.children.first)
    conditional.kind.if?.should be_true
    condition = tree.resolve(conditional.children.first)
    condition.kind.assign?.should be_true
    condition.children.size.should eq(2)
    target = tree.resolve(condition.children[0])
    target.kind.var?.should be_true
    target.name.should eq("local")
    target_start = source.index("local = flag").not_nil!.to_i64
    target.span.start_byte.should eq(target_start)
    proc_body_statement_text(result, target.span).should eq("local")
    value = tree.resolve(condition.children[1])
    value.kind.var?.should be_true
    value.name.should eq("flag")
    flag_start = target_start + "local = ".bytesize
    value.span.start_byte.should eq(flag_start)
    proc_body_statement_text(result, value.span).should eq("flag")
    proc_body_statement_text(result, condition.span).should eq("local = flag")
    true_value = tree.resolve(conditional.children[1])
    true_value.kind.var?.should be_true
    true_value.name.should eq("local")
    false_value = tree.resolve(conditional.children[2])
    false_value.kind.var?.should be_true
    false_value.name.should eq("seed")
  end

  it "admits a local assignment condition in a method-owned Proc Unless" do
    baseline_source = <<-CR
      class ProcConditionalAssignmentUnless
        def run(flag : Bool, seed : Int32)
          continuation = ->(value : Int32) {
            unless flag
              seed
            else
              local
            end
          }
        end
      end
    CR
    baseline = proc_body_statement_parse(baseline_source)
    baseline.status.should eq(AdamasV2::ParseStatus::Complete), baseline.issue.try(&.message)
    baseline_tree = baseline.tree.not_nil!
    baseline_unless = baseline_tree.resolve(proc_body_statement_body(baseline_tree).children.first)
    baseline_unless.kind.unless?.should be_true
    baseline_condition = baseline_tree.resolve(baseline_unless.children.first)
    baseline_condition.kind.var?.should be_true
    baseline_condition.name.should eq("flag")
    baseline_else = baseline_tree.resolve(baseline_unless.children[2])
    baseline_else.kind.call?.should be_true
    baseline_else.call_form.should eq(AdamasV2::CallForm::Implicit)
    baseline_else.name.should eq("local")

    source = <<-CR
      class ProcConditionalAssignmentUnless
        def run(flag : Bool, seed : Int32)
          continuation = ->(value : Int32) {
            unless local = flag
              seed
            else
              local
            end
          }
        end
      end
    CR
    result = proc_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    body = proc_body_statement_body(tree)
    body.children.size.should eq(1)
    conditional = tree.resolve(body.children.first)
    conditional.kind.unless?.should be_true
    condition = tree.resolve(conditional.children.first)
    condition.kind.assign?.should be_true
    condition.children.size.should eq(2)
    target = tree.resolve(condition.children[0])
    target.kind.var?.should be_true
    target.name.should eq("local")
    proc_body_statement_text(result, target.span).should eq("local")
    value = tree.resolve(condition.children[1])
    value.kind.var?.should be_true
    value.name.should eq("flag")
    proc_body_statement_text(result, value.span).should eq("flag")
    proc_body_statement_text(result, condition.span).should eq("local = flag")
    body_value = tree.resolve(conditional.children[1])
    body_value.kind.var?.should be_true
    body_value.name.should eq("seed")
    else_value = tree.resolve(conditional.children[2])
    else_value.kind.var?.should be_true
    else_value.name.should eq("local")
  end

  it "admits empty and sequence branches in a Proc-body prefix If" do
    source = "->(flag : Bool, value : Int32) { if flag\n value\n 0\nelse\nend }"
    result = proc_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    conditional = tree.resolve(proc_body_statement_body(tree).children.first)
    conditional.kind.if?.should be_true
    true_branch = tree.resolve(conditional.children[1])
    true_branch.kind.expressions?.should be_true
    true_branch.children.size.should eq(2)
    first = tree.resolve(true_branch.children[0])
    first.kind.var?.should be_true
    first.name.should eq("value")
    proc_body_statement_text(result, first.span).should eq("value")
    second = tree.resolve(true_branch.children[1])
    second.kind.number_literal?.should be_true
    proc_body_statement_text(result, second.span).should eq("0")
    false_branch = tree.resolve(conditional.children[2])
    false_branch.kind.nop?.should be_true
    proc_body_statement_text(result, false_branch.span).should eq("")
  end

  it "keeps implicit Proc rescue syntax unsupported" do
    proc_body_statement_expect_unsupported(
      "->(value : Int32) do\n  value\nrescue\n  0\nend\n"
    )
  end

  it "restores Proc parameter and local scope after a do/end body" do
    source = <<-CR
      class ProcBodyDoScope
        def run(outer : Int32)
          outer = 1
          ->(proc_only : Int32) do
            proc_only = proc_only + outer
            inside_only = proc_only
            inside_only
          end
          outer
          proc_only
          inside_only
        end
      end
    CR
    result = proc_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    proc_body = tree.nodes.find(&.kind.proc_literal_body?).not_nil!
    proc_body.children.size.should eq(3)
    parameter_assignment = tree.resolve(proc_body.children.first)
    parameter_assignment.kind.assign?.should be_true
    tree.resolve(parameter_assignment.children.first).name.should eq("proc_only")
    parameter_read = tree.resolve(tree.resolve(parameter_assignment.children.last).children.first)
    parameter_read.kind.var?.should be_true
    parameter_read.name.should eq("proc_only")
    captured_read = tree.resolve(tree.resolve(parameter_assignment.children.last).children.last)
    captured_read.kind.var?.should be_true
    captured_read.name.should eq("outer")

    local_assignment = tree.resolve(proc_body.children[1])
    local_assignment.kind.assign?.should be_true
    tree.resolve(local_assignment.children.first).name.should eq("inside_only")
    local_read = tree.resolve(local_assignment.children.last)
    local_read.kind.var?.should be_true
    local_read.name.should eq("proc_only")
    tree.resolve(proc_body.children.last).kind.var?.should be_true
    tree.resolve(proc_body.children.last).name.should eq("inside_only")

    proc_only_read_start = source.index("proc_only = proc_only + outer").not_nil!.to_i64 + "proc_only = ".bytesize
    proc_only_read = tree.nodes.find do |node|
      node.span.start_byte == proc_only_read_start
    end.not_nil!
    proc_only_read.kind.var?.should be_true
    proc_only_read.name.should eq("proc_only")

    inside_after_start = source.rindex("inside_only").not_nil!.to_i64
    inside_after = tree.nodes.find do |node|
      node.span.start_byte == inside_after_start && node.span.end_byte == inside_after_start + "inside_only".bytesize
    end.not_nil!
    inside_after.kind.call?.should be_true
    inside_after.call_form.should eq(AdamasV2::CallForm::Implicit)
    inside_after.children.should be_empty

    proc_only_after_start = source.rindex("proc_only").not_nil!.to_i64
    proc_only_after = tree.nodes.find do |node|
      node.span.start_byte == proc_only_after_start && node.span.end_byte == proc_only_after_start + "proc_only".bytesize
    end.not_nil!
    proc_only_after.kind.call?.should be_true
    proc_only_after.call_form.should eq(AdamasV2::CallForm::Implicit)
    proc_only_after.children.should be_empty

    outer_after_start = source.rindex("outer").not_nil!.to_i64
    outer_after = tree.nodes.find do |node|
      node.span.start_byte == outer_after_start && node.span.end_byte == outer_after_start + "outer".bytesize
    end.not_nil!
    outer_after.kind.var?.should be_true
    outer_after.name.should eq("outer")
  end

  it "does not publish a do/end Proc tree when its closing delimiter is absent or mismatched" do
    [
      "->(seed : Int32) do\n  seed\n",
      "->(seed : Int32) do\n  seed\n}\n",
    ].each do |source|
      result = proc_body_statement_parse(source)
      result.status.should_not eq(AdamasV2::ParseStatus::Complete)
      result.tree.should be_nil
      result.root.should be_nil
    end
  end

  it "rejects same-width source rebinding of either do/end delimiter" do
    source = "->(seed : Int32) do\n  seed\nend\n"
    parsed = proc_body_statement_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!

    [
      {"forged-proc-do-keyword", source.sub("do\n", "if\n")},
      {"forged-proc-end-keyword", source.sub("\nend\n", "\nfun\n")},
    ].each do |label, rebound_source|
      rebound_source.bytesize.should eq(source.bytesize)
      error = expect_raises(ArgumentError) do
        proc_body_statement_rebind_tree(tree, rebound_source, label)
      end
      error.message.not_nil!.should contain("ProcLiteralBody requires ordered source-owned statements inside exact delimiters")
    end
  end

  it "keeps captured locals visible while restoring Proc-local names afterward" do
    source = <<-CR
      class ProcBodyCapture
        def run(outer : Int32)
          outer = 1
          ->(value : Int32) {
            outer = outer + value
            local = outer
            local
          }
          outer
          local
        end
      end
    CR
    result = proc_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    body = proc_body_statement_body(tree)
    body.children.size.should eq(3)
    captured_assignment = tree.resolve(body.children.first)
    captured_target = tree.resolve(captured_assignment.children.first)
    captured_value = tree.resolve(tree.resolve(captured_assignment.children.last).children.first)
    captured_target.kind.var?.should be_true
    captured_target.name.should eq("outer")
    captured_value.kind.var?.should be_true
    captured_value.name.should eq("outer")

    final_outer_start = source.rindex("outer").not_nil!.to_i64
    final_outer = tree.nodes.find do |node|
      node.span.start_byte == final_outer_start && node.span.end_byte == final_outer_start + "outer".bytesize.to_i64
    end.not_nil!
    final_outer.kind.var?.should be_true

    final_local_start = source.rindex("local").not_nil!.to_i64
    final_local = tree.nodes.find do |node|
      node.span.start_byte == final_local_start && node.span.end_byte == final_local_start + "local".bytesize.to_i64
    end.not_nil!
    final_local.kind.call?.should be_true
    final_local.call_form.should eq(AdamasV2::CallForm::Implicit)
    final_local.children.should be_empty
  end

  it "captures source-visible locals from root and nominal bodies" do
    sources = [
      {"root", "outer = 1\n->(unused : Int32) { outer = outer + 1; outer }\nouter\n"},
    ]
    nominal_source = <<-CR
      class ProcBodyNominalCapture
        outer = 1
        ->(unused : Int32) { outer = outer + 1; outer }
        outer
      end
      CR
    sources << {"nominal", nominal_source}

    sources.each do |entry|
      label = entry[0]
      source = entry[1]
      result = proc_body_statement_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      body = proc_body_statement_body(tree)
      body.children.size.should eq(2), label

      assignment = tree.resolve(body.children.first)
      assignment.kind.assign?.should be_true, label
      target = tree.resolve(assignment.children.first)
      target.kind.var?.should be_true, label
      target.name.should eq("outer"), label
      increment = tree.resolve(assignment.children.last)
      increment.kind.call?.should be_true, label
      increment.call_form.should eq(AdamasV2::CallForm::Operator), label
      captured = tree.resolve(increment.children.first)
      captured.kind.var?.should be_true, label
      captured.name.should eq("outer"), label
      final_body_read = tree.resolve(body.children.last)
      final_body_read.kind.var?.should be_true, label
      final_body_read.name.should eq("outer"), label

      after_proc_start = source.rindex("outer").not_nil!.to_i64
      after_proc = tree.nodes.find do |node|
        node.span.start_byte == after_proc_start && node.span.end_byte == after_proc_start + "outer".bytesize.to_i64
      end.not_nil!
      after_proc.kind.var?.should be_true, label
      after_proc.name.should eq("outer"), label
    end
  end

  it "captures outer locals in a zero-formal Proc and does not leak its new locals" do
    source = <<-CR
      class ProcZeroFormalBinding
        def run(seed : Int32)
          captured = seed
          callback = -> { local_only = captured; local_only }
          captured
          local_only
        end
      end
    CR
    result = proc_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    literal = tree.nodes.find(&.kind.proc_literal?).not_nil!
    literal_children = literal.children.map { |ref| tree.resolve(ref) }
    literal_children.map(&.kind.to_s).should eq(["ProcLiteralArrow", "ProcLiteralBody"])

    proc_body = literal_children.last
    proc_body.children.size.should eq(2)
    assignment = tree.resolve(proc_body.children.first)
    assignment.kind.assign?.should be_true
    local_target = tree.resolve(assignment.children.first)
    local_target.kind.var?.should be_true
    local_target.name.should eq("local_only")
    captured_value = tree.resolve(assignment.children.last)
    captured_value.kind.var?.should be_true
    captured_value.name.should eq("captured")
    proc_body_statement_text(result, captured_value.span).should eq("captured")

    body_local_read = tree.resolve(proc_body.children.last)
    body_local_read.kind.var?.should be_true
    body_local_read.name.should eq("local_only")
    body_local_read_start = source.index("local_only }").not_nil!.to_i64
    body_local_read.span.start_byte.should eq(body_local_read_start)
    body_local_read.span.end_byte.should eq(body_local_read_start + "local_only".bytesize)

    restored_capture_start = source.rindex("captured").not_nil!.to_i64
    restored_capture = tree.nodes.find { |node| node.span.start_byte == restored_capture_start }.not_nil!
    restored_capture.kind.var?.should be_true
    restored_capture.name.should eq("captured")

    outside_local_start = source.rindex("local_only").not_nil!.to_i64
    outside_local = tree.nodes.find { |node| node.span.start_byte == outside_local_start }.not_nil!
    outside_local.kind.call?.should be_true
    outside_local.call_form.should eq(AdamasV2::CallForm::Implicit)
    outside_local.name.should eq("local_only")
    outside_local.children.should be_empty
  end

  it "admits an identifier-key named call argument in a zero-formal Proc body" do
    source = "-> { consume(value: 1) }"
    result = proc_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    literal = tree.nodes.find(&.kind.proc_literal?).not_nil!
    literal_children = literal.children.map { |ref| tree.resolve(ref) }
    literal_children.map(&.kind.to_s).should eq(["ProcLiteralArrow", "ProcLiteralBody"])

    body = literal_children.last
    proc_body_statement_text(result, body.span).should eq("{ consume(value: 1) }")
    body.children.size.should eq(1)
    call = tree.resolve(body.children.first)
    call.kind.call?.should be_true
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    call.name.should eq("consume")
    call.children.size.should eq(1)

    argument = tree.resolve(call.children.first)
    argument.kind.named_argument?.should be_true
    argument.name.should eq("value")
    tree.named_call_argument_member?(argument.ref).should be_true
    proc_body_statement_text(result, argument.span).should eq("value: 1")
    value = tree.resolve(argument.children.first)
    value.kind.number_literal?.should be_true
    proc_body_statement_text(result, value.span).should eq("1")
  end

  it "does not let a forged zero-formal Proc hide a source-owned typed formal" do
    source = <<-CR
      class ProcOmittedFormalForgery
        def run
          callback = ->(item : Int32) { 1 }
          callback
        end
      end
    CR
    parsed = proc_body_statement_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    literal = tree.nodes.find(&.kind.proc_literal?).not_nil!
    original_children = literal.children.map { |ref| tree.resolve(ref) }
    original_children.map(&.kind.to_s).should eq([
      "ProcLiteralArrow",
      "ProcLiteralParameter",
      "ProcLiteralBody",
    ])

    unchanged = SyntaxTreeMutationHelpers.rebase_reachable(tree, "proc-preserved-typed-formal") { |node| node }
    unchanged_literal = unchanged.nodes.find(&.kind.proc_literal?).not_nil!
    unchanged_literal.children.map { |ref| unchanged.resolve(ref).kind.to_s }.should eq([
      "ProcLiteralArrow",
      "ProcLiteralParameter",
      "ProcLiteralBody",
    ])

    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "proc-dropped-source-formal") do |node|
        if node.ref.index == literal.ref.index
          retained = node.children.reject do |child|
            tree.nodes[child.index.to_i].kind.to_s == "ProcLiteralParameter"
          end
          retained.map { |child| tree.nodes[child.index.to_i].kind.to_s }.should eq([
            "ProcLiteralArrow",
            "ProcLiteralBody",
          ])
          proc_body_statement_replace_node(
            node,
            node.kind,
            retained,
            node.call_form,
            node.name_span
          )
        else
          node
        end
      end
    end
    error.message.not_nil!.should eq("ProcLiteral requires an exact arrow, optional typed parameters, and an ordered delimited body")
  end

  it "allows a Proc parameter to shadow an outer name and restores parameter scope" do
    source = <<-CR
      class ProcBodyParameterShadow
        def run(outer : Int32)
          outer = 1
          ->(outer : Int32) { outer = outer + 1; outer }
          ->(proc_only : Int32) { proc_only = proc_only + 1; proc_only }
          outer
          proc_only
        end
      end
    CR
    result = proc_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    bodies = tree.nodes.select(&.kind.proc_literal_body?)
    bodies.size.should eq(2)
    bodies.each do |body|
      body.children.size.should eq(2)
      assignment = tree.resolve(body.children.first)
      target = tree.resolve(assignment.children.first)
      target.kind.var?.should be_true
      value = tree.resolve(assignment.children.last)
      value.kind.call?.should be_true
      value.call_form.should eq(AdamasV2::CallForm::Operator)
      tree.resolve(value.children.first).kind.var?.should be_true
      tree.resolve(body.children.last).kind.var?.should be_true
    end

    outer_start = source.rindex("outer").not_nil!.to_i64
    outer_after_proc = tree.nodes.find do |node|
      node.span.start_byte == outer_start && node.kind.var?
    end.not_nil!
    outer_after_proc.name.should eq("outer")

    proc_only_start = source.rindex("proc_only").not_nil!.to_i64
    proc_only_after = tree.nodes.find do |node|
      node.span.start_byte == proc_only_start
    end.not_nil!
    proc_only_after.kind.call?.should be_true
    proc_only_after.call_form.should eq(AdamasV2::CallForm::Implicit)
  end

  it "tracks bindings in source order, permits a prebound self-read, and rejects fresh self-initialization" do
    source = proc_body_statement_parse_source(
      "seed : Int32",
      "future; ready = seed; ready = ready; future = ready; ready"
    )
    result = proc_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    body = proc_body_statement_body(tree)
    body.children.size.should eq(5)
    first_future = tree.resolve(body.children.first)
    first_future.kind.call?.should be_true
    first_future.call_form.should eq(AdamasV2::CallForm::Implicit)
    first_future.children.should be_empty
    tree.resolve(body.children[2]).kind.assign?.should be_true
    future_assignment = tree.resolve(body.children[3])
    future_assignment.kind.assign?.should be_true
    future_target = tree.resolve(future_assignment.children.first)
    future_target.kind.var?.should be_true
    future_target.name.should eq("future")
    tree.resolve(body.children.last).kind.var?.should be_true
    tree.resolve(body.children.last).name.should eq("ready")

    fresh = proc_body_statement_parse(
      proc_body_statement_parse_source("seed : Int32", "fresh = fresh")
    )
    fresh.status.should eq(AdamasV2::ParseStatus::Rejected), fresh.issue.try(&.message)
    fresh.tree.should be_nil
    fresh.root.should be_nil
    fresh.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::SelfInitialization)
  end

  it "does not capture a later enclosing binding before its source declaration" do
    source = <<-CR
      class ProcBodyFutureCapture
        def run
          ->(unused : Int32) { future }
          future = 1
          future
        end
      end
    CR
    result = proc_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    body = proc_body_statement_body(tree)
    body.children.size.should eq(1)
    future_read = tree.resolve(body.children.first)
    future_read.kind.call?.should be_true
    future_read.call_form.should eq(AdamasV2::CallForm::Implicit)
    future_read.name.should eq("future")
    future_read.children.should be_empty

    after_proc_start = source.rindex("future").not_nil!.to_i64
    after_proc = tree.nodes.find { |node| node.span.start_byte == after_proc_start }.not_nil!
    after_proc.kind.var?.should be_true
    after_proc.name.should eq("future")
  end

  it "rejects a forged Proc local read in a method before its later declaration" do
    source = "def run\n  callback = ->(item : Int32) { future }\n  future = 1\n  callback\nend"
    result = proc_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    future_start = source.index("future").not_nil!.to_i64
    future_read = tree.nodes.find do |node|
      node.kind.call? && node.call_form == AdamasV2::CallForm::Implicit &&
        node.name == "future" && node.span.start_byte == future_start
    end.not_nil!
    future_read.span.end_byte.should eq(future_start + "future".bytesize)

    error = expect_raises(ArgumentError) do
      proc_body_statement_rebuild_tree(tree, "forged-method-proc-unbound-var") do |node|
        if node.ref.index == future_read.ref.index
          proc_body_statement_replace_node(
            node,
            AdamasV2::SyntaxNodeKind::Var,
            [] of AdamasV2::NodeRef,
            nil,
            nil
          )
        else
          node
        end
      end
    end
    error.message.not_nil!.should contain("Proc body binding")
    error.message.not_nil!.should contain("unbound local future")
  end

  it "rejects forged local-read classifications and assignment slot swaps" do
    source = "->(seed : Int32) { local = seed; local; future; future = seed }"
    parsed = proc_body_statement_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!

    local_start = source.rindex("local").not_nil!.to_i64
    local_read = tree.nodes.find do |node|
      node.kind.var? && node.name == "local" && node.span.start_byte == local_start
    end.not_nil!
    error = expect_raises(ArgumentError) do
      proc_body_statement_rebuild_tree(tree, "forged-proc-bound-call") do |node|
        if node.ref.index == local_read.ref.index
          proc_body_statement_replace_node(
            node,
            AdamasV2::SyntaxNodeKind::Call,
            ([] of AdamasV2::NodeRef),
            AdamasV2::CallForm::Implicit,
            node.span
          )
        else
          node
        end
      end
    end
    error.message.not_nil!.should contain("Proc body binding")

    future_start = source.index("future").not_nil!.to_i64
    future_call = tree.nodes.find do |node|
      node.kind.call? && node.call_form == AdamasV2::CallForm::Implicit &&
        node.name == "future" && node.span.start_byte == future_start
    end.not_nil!
    error = expect_raises(ArgumentError) do
      proc_body_statement_rebuild_tree(tree, "forged-proc-unbound-var") do |node|
        if node.ref.index == future_call.ref.index
          proc_body_statement_replace_node(
            node,
            AdamasV2::SyntaxNodeKind::Var,
            [] of AdamasV2::NodeRef,
            nil,
            nil
          )
        else
          node
        end
      end
    end
    error.message.not_nil!.should contain("Proc body binding")

    assignment = tree.resolve(proc_body_statement_body(tree).children.first)
    assignment.kind.assign?.should be_true
    error = expect_raises(ArgumentError) do
      proc_body_statement_rebuild_tree(tree, "forged-proc-assignment-slots") do |node|
        if node.ref.index == assignment.ref.index
          proc_body_statement_replace_node(
            node,
            node.kind,
            node.children.reverse,
            node.call_form,
            node.name_span
          )
        else
          node
        end
      end
    end
    error.message.not_nil!.should_not be_empty
  end

  it "authenticates body separators and identifier bytes against the source revision" do
    source = "->(seed : Int32) { local = seed\nlocal }"
    parsed = proc_body_statement_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!

    missing_separator = source.sub("seed\nlocal", "seed local")
    missing_separator.bytesize.should eq(source.bytesize)
    error = expect_raises(ArgumentError) do
      proc_body_statement_rebind_tree(tree, missing_separator, "forged-proc-body-gap")
    end
    error.message.not_nil!.should_not be_empty

    renamed_identifier = source.sub("local }", "other }")
    renamed_identifier.bytesize.should eq(source.bytesize)
    error = expect_raises(ArgumentError) do
      proc_body_statement_rebind_tree(tree, renamed_identifier, "forged-proc-body-name")
    end
    error.message.not_nil!.should_not be_empty
  end

  it "rejects comments that hide a body child or the closing brace" do
    source = "->(seed : Int32) { seed }"
    parsed = proc_body_statement_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!

    hidden_child = source.sub("{ seed", "{#seed")
    hidden_child.bytesize.should eq(source.bytesize)
    error = expect_raises(ArgumentError) do
      proc_body_statement_rebind_tree(tree, hidden_child, "forged-proc-body-comment-child")
    end
    error.message.not_nil!.should_not be_empty

    hidden_closer = source.sub("seed }", "seed#}")
    hidden_closer.bytesize.should eq(source.bytesize)
    error = expect_raises(ArgumentError) do
      proc_body_statement_rebind_tree(tree, hidden_closer, "forged-proc-body-comment-close")
    end
    error.message.not_nil!.should_not be_empty
  end

  it "rejects a same-width comment that hides a Proc body child before a visible closing brace" do
    {"LF" => "\n", "CRLF" => "\r\n"}.each do |label, newline|
      source = "->(seed : Int32) { seed#{newline}}"
      parsed = proc_body_statement_parse(source)
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{parsed.issue.try(&.message)}"
      tree = parsed.tree.not_nil!

      unchanged = proc_body_statement_rebind_tree(tree, source, "proc-body-comment-visible-#{label}")
      proc_body_statement_body(unchanged).children.size.should eq(1), label

      hidden_child = source.sub("{ seed#{newline}}", "{#seed#{newline}}")
      hidden_child.bytesize.should eq(source.bytesize), label
      fresh = proc_body_statement_parse(hidden_child)
      fresh.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{fresh.issue.try(&.message)}"
      proc_body_statement_body(fresh.tree.not_nil!).children.size.should eq(0), label

      error = expect_raises(ArgumentError) do
        proc_body_statement_rebind_tree(tree, hidden_child, "proc-body-comment-hidden-#{label}")
      end
      error.message.not_nil!.should_not be_empty
    end
  end

  it "does not publish a Proc tree with a missing closing brace" do
    result = proc_body_statement_parse("->(seed : Int32) { local = seed\nlocal")
    result.status.should_not eq(AdamasV2::ParseStatus::Complete)
    result.tree.should be_nil
    result.root.should be_nil
  end

  it "supports LF, CRLF, semicolon, and comment-separated statement layouts" do
    trailing_semicolon_source = "->(value : Int32) { value; }"
    trailing_semicolon_result = proc_body_statement_parse(trailing_semicolon_source)
    trailing_semicolon_result.status.should eq(AdamasV2::ParseStatus::Complete), trailing_semicolon_result.issue.try(&.message)
    trailing_semicolon_body = proc_body_statement_body(trailing_semicolon_result.tree.not_nil!)
    trailing_semicolon_body.children.size.should eq(1)
    trailing_semicolon_result.tree.not_nil!.resolve(trailing_semicolon_body.children.first).kind.var?.should be_true

    lf_source = "->(value : Int32) {\n  first = value # first statement\n  first; # semicolon\n  first\n}"
    lf_result = proc_body_statement_parse(lf_source)
    lf_result.status.should eq(AdamasV2::ParseStatus::Complete), lf_result.issue.try(&.message)
    lf_body = proc_body_statement_body(lf_result.tree.not_nil!)
    lf_body.children.size.should eq(3)

    crlf_source = "->(value : Int32) {\r\n  first = value\r\n  first\r\n}"
    crlf_result = proc_body_statement_parse(crlf_source)
    crlf_result.status.should eq(AdamasV2::ParseStatus::Complete), crlf_result.issue.try(&.message)
    crlf_tree = crlf_result.tree.not_nil!
    crlf_body = proc_body_statement_body(crlf_tree)
    crlf_body.children.size.should eq(2)
    crlf_body.children.each do |ref|
      node = crlf_tree.resolve(ref)
      proc_body_statement_text(crlf_result, node.span).should_not contain("\r")
    end
  end

  it "does not infer a statement boundary from horizontal whitespace alone" do
    result = proc_body_statement_parse("->(value : Int32) { 1 2 }")
    result.status.should_not eq(AdamasV2::ParseStatus::Complete)
    result.tree.should be_nil
    result.root.should be_nil
  end

  it "admits a number literal body" do
    proc_body_statement_expect_expression("number", "->(value : Int32) { 1 }", "NumberLiteral")
  end

  it "admits a boolean literal body" do
    proc_body_statement_expect_expression("boolean", "->(value : Int32) { true }", "BoolLiteral")
  end

  it "admits a nil literal body" do
    proc_body_statement_expect_expression("nil", "->(value : Int32) { nil }", "NilLiteral")
  end

  it "admits a character literal body" do
    proc_body_statement_expect_expression("character", "->(value : Int32) { 'x' }", "CharLiteral")
  end

  it "admits a string literal body" do
    proc_body_statement_expect_expression("string", "->(value : Int32) { \"text\" }", "StringLiteral")
  end

  it "admits a path body" do
    proc_body_statement_expect_expression("path", "->(value : Int32) { Int32 }", "Path")
  end

  it "admits a generic application body" do
    proc_body_statement_expect_expression("generic application", "->(value : Int32) { Array(Int32) }", "GenericApplication")
  end

  it "admits an instance-variable body" do
    proc_body_statement_expect_expression("instance variable", "->(value : Int32) { @field }", "InstanceVariable")
  end

  it "admits a class-variable body" do
    proc_body_statement_expect_expression("class variable", "->(value : Int32) { @@field }", "ClassVariable")
  end

  it "admits a read-instance-variable body" do
    proc_body_statement_expect_expression("read instance variable", "->(value : Int32) { value.@field }", "ReadInstanceVar")
  end

  it "admits a bound local body" do
    proc_body_statement_expect_expression("bound local", "->(value : Int32) { value }", "Var")
  end

  it "admits a childless implicit call body" do
    call = proc_body_statement_expect_call(
      "bare implicit call",
      "->(value : Int32) { identity }",
      AdamasV2::CallForm::Implicit,
      0
    )
    call.children.should be_empty
  end

  it "admits a grouped expression body" do
    proc_body_statement_expect_expression("grouped expression", "->(value : Int32) { (value) }", "ExpressionsParen")
  end

  it "admits an implicit positional call body" do
    proc_body_statement_expect_call("implicit positional call", "->(value : Int32) { identity 1 }", AdamasV2::CallForm::ImplicitArguments, 1)
  end

  it "admits a parenthesized direct call body" do
    proc_body_statement_expect_call("direct positional call", "->(value : Int32) { identity(value) }", AdamasV2::CallForm::ParenthesizedDirect, 1)
  end

  it "admits a receiver call body" do
    proc_body_statement_expect_call("receiver call", "->(value : Int32) { value.size }", AdamasV2::CallForm::Receiver, 1)
  end

  it "admits a receiver positional call body" do
    proc_body_statement_expect_call("receiver positional call", "->(value : Int32) { value.fetch(0) }", AdamasV2::CallForm::ReceiverParenthesized, 2)
  end

  it "admits an index read body" do
    proc_body_statement_expect_call("index read", "->(values : Array) { values[0] }", AdamasV2::CallForm::IndexRead, 2)
  end

  it "admits a safe index read body" do
    proc_body_statement_expect_call("safe index read", "->(values : Array) { values[0]? }", AdamasV2::CallForm::IndexReadSafe, 2)
  end

  it "admits logical negation" do
    proc_body_statement_expect_expression("logical not", "->(value : Int32) { !true }", "Not")
  end

  it "admits unary plus" do
    expression = proc_body_statement_expect_call("unary plus", "->(value : Int32) { +value }", AdamasV2::CallForm::Operator, 1)
    expression.name.should eq("+")
  end

  it "admits unary minus" do
    expression = proc_body_statement_expect_call("unary minus", "->(value : Int32) { -value }", AdamasV2::CallForm::Operator, 1)
    expression.name.should eq("-")
  end

  it "admits addition" do
    expression = proc_body_statement_expect_call("addition", "->(left : Int32, right : Int32) { left + right }", AdamasV2::CallForm::Operator, 2)
    expression.name.should eq("+")
  end

  it "admits subtraction" do
    expression = proc_body_statement_expect_call("subtraction", "->(left : Int32, right : Int32) { left - right }", AdamasV2::CallForm::Operator, 2)
    expression.name.should eq("-")
  end

  it "admits multiplication" do
    expression = proc_body_statement_expect_call("multiplication", "->(left : Int32, right : Int32) { left * right }", AdamasV2::CallForm::Operator, 2)
    expression.name.should eq("*")
  end

  it "admits floor division" do
    expression = proc_body_statement_expect_call("floor division", "->(left : Int32, right : Int32) { left // right }", AdamasV2::CallForm::Operator, 2)
    expression.name.should eq("//")
  end

  it "admits left shift" do
    expression = proc_body_statement_expect_call("left shift", "->(left : Int32, right : Int32) { left << right }", AdamasV2::CallForm::Operator, 2)
    expression.name.should eq("<<")
  end

  it "admits bitwise and" do
    expression = proc_body_statement_expect_call("bitwise and", "->(left : Int32, right : Int32) { left & right }", AdamasV2::CallForm::Operator, 2)
    expression.name.should eq("&")
  end

  it "admits less-than comparison" do
    expression = proc_body_statement_expect_call("less than", "->(left : Int32, right : Int32) { left < right }", AdamasV2::CallForm::Operator, 2)
    expression.name.should eq("<")
  end

  it "admits less-than-or-equal comparison" do
    expression = proc_body_statement_expect_call("less than or equal", "->(left : Int32, right : Int32) { left <= right }", AdamasV2::CallForm::Operator, 2)
    expression.name.should eq("<=")
  end

  it "admits greater-than comparison" do
    expression = proc_body_statement_expect_call("greater than", "->(left : Int32, right : Int32) { left > right }", AdamasV2::CallForm::Operator, 2)
    expression.name.should eq(">")
  end

  it "admits greater-than-or-equal comparison" do
    expression = proc_body_statement_expect_call("greater than or equal", "->(left : Int32, right : Int32) { left >= right }", AdamasV2::CallForm::Operator, 2)
    expression.name.should eq(">=")
  end

  it "admits equality comparison" do
    expression = proc_body_statement_expect_call("equality", "->(left : Int32, right : Int32) { left == right }", AdamasV2::CallForm::Operator, 2)
    expression.name.should eq("==")
  end

  it "admits inequality comparison" do
    expression = proc_body_statement_expect_call("inequality", "->(left : Int32, right : Int32) { left != right }", AdamasV2::CallForm::Operator, 2)
    expression.name.should eq("!=")
  end

  it "admits logical conjunction" do
    expression = proc_body_statement_expect_expression("logical conjunction", "->(left : Int32, right : Int32) { left && right }", "And")
    expression.children.size.should eq(2)
  end

  it "admits logical disjunction" do
    expression = proc_body_statement_expect_expression("logical disjunction", "->(left : Int32, right : Int32) { left || right }", "Or")
    expression.children.size.should eq(2)
  end

  it "admits ternary expressions" do
    expression = proc_body_statement_expect_expression("ternary", "->(value : Int32) { true ? value : 0 }", "Ternary")
    expression.children.size.should eq(3)
  end

  it "admits nil predicates" do
    proc_body_statement_expect_expression("nil predicate", "->(value : Int32) { value.nil? }", "NilPredicate")
  end

  it "admits nilable casts" do
    expression = proc_body_statement_expect_expression("nilable cast", "->(value : Int32) { value.as?(Int32) }", "NilableCast")
    expression.children.size.should eq(2)
  end

  it "admits type predicates" do
    expression = proc_body_statement_expect_expression("type predicate", "->(value : Int32) { value.is_a?(Int32) }", "IsAPredicate")
    expression.children.size.should eq(2)
  end

  it "admits the shared recursive union type grammar in a Proc type predicate" do
    source = "->(value : Int32) { value.is_a?(Array(Int32) | Nil) }"
    result = proc_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    body = proc_body_statement_body(tree)
    predicate = tree.resolve(body.children.first)
    predicate.kind.is_a_predicate?.should be_true
    predicate.children.size.should eq(2)
    type = tree.resolve(predicate.children.last)
    type.kind.union_type?.should be_true
    type.children.size.should eq(2)
    generic = tree.resolve(type.children.first)
    generic.kind.generic_type?.should be_true
    generic.children.size.should eq(2)
    tree.resolve(generic.children.last).kind.path?.should be_true
    tree.resolve(type.children.last).kind.path?.should be_true
  end

  it "admits source-owned named arguments in a Proc body" do
    result = proc_body_statement_parse("->(value : Int32) { identity(value: value) }")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    body = proc_body_statement_body(tree)
    body.children.size.should eq(1)
    call = tree.resolve(body.children.first)
    call.kind.call?.should be_true
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    argument = tree.resolve(call.children.first)
    argument.kind.named_argument?.should be_true
    argument.name.should eq("value")
    tree.named_call_argument_member?(argument.ref).should be_true
    value = tree.resolve(argument.children.first)
    value.kind.var?.should be_true
    value.name.should eq("value")
  end

  it "admits a nonempty array literal in a Proc body with its bound element" do
    source = "->(value : Int32) { [value] }"
    result = proc_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    body = proc_body_statement_body(tree)
    body.children.size.should eq(1)
    array = tree.resolve(body.children.first)
    array.kind.nonempty_array_literal?.should be_true
    proc_body_statement_text(result, array.span).should eq("[value]")
    array.children.size.should eq(1)

    value = tree.resolve(array.children.first)
    value.kind.var?.should be_true
    value.name.should eq("value")
    proc_body_statement_text(result, value.span).should eq("value")
  end

  it "refuses named-tuple literals in a Proc body" do
    proc_body_statement_expect_unsupported("->(value : Int32) { {value: value} }")
  end

  it "admits a nested Proc with captured bindings and restores its local scope" do
    source = "->(outer : Int32) { ->(inner : Int32) { local = outer + inner; local }; outer; local }"
    result = proc_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    outer_body = proc_body_statement_body(tree)
    outer_body.children.size.should eq(3)
    nested = tree.resolve(outer_body.children.first)
    nested.kind.proc_literal?.should be_true
    nested.children.map { |ref| tree.resolve(ref).kind.to_s }
      .should eq(["ProcLiteralArrow", "ProcLiteralParameter", "ProcLiteralBody"])

    inner_body = tree.resolve(nested.children.last)
    inner_body.children.size.should eq(2)
    assignment = tree.resolve(inner_body.children.first)
    assignment.kind.assign?.should be_true
    assignment_call = tree.resolve(assignment.children.last)
    assignment_call.kind.call?.should be_true
    assignment_call.call_form.should eq(AdamasV2::CallForm::Operator)
    assignment_call.name.should eq("+")
    captured_outer = tree.resolve(assignment_call.children.first)
    captured_outer.kind.var?.should be_true
    captured_outer.name.should eq("outer")
    proc_body_statement_text(result, captured_outer.span).should eq("outer")
    inner_parameter_read = tree.resolve(assignment_call.children.last)
    inner_parameter_read.kind.var?.should be_true
    inner_parameter_read.name.should eq("inner")
    local_read = tree.resolve(inner_body.children.last)
    local_read.kind.var?.should be_true
    local_read.name.should eq("local")

    restored_outer = tree.resolve(outer_body.children[1])
    restored_outer.kind.var?.should be_true
    restored_outer.name.should eq("outer")
    escaped_inner_local = tree.resolve(outer_body.children.last)
    escaped_inner_local.kind.call?.should be_true
    escaped_inner_local.call_form.should eq(AdamasV2::CallForm::Implicit)
    escaped_inner_local.name.should eq("local")
    proc_body_statement_text(result, escaped_inner_local.span).should eq("local")

    unchanged = SyntaxTreeMutationHelpers.rebase_reachable(tree, "nested-proc-identity") { |node| node }
    unchanged.nodes.size.should eq(tree.nodes.size)

    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "nested-proc-captured-call-forgery") do |node|
        if node.ref.index == captured_outer.ref.index
          proc_body_statement_replace_node(
            node,
            AdamasV2::SyntaxNodeKind::Call,
            ([] of AdamasV2::NodeRef),
            AdamasV2::CallForm::Implicit,
            node.span
          )
        else
          node
        end
      end
    end
    error.message.not_nil!.should contain("Proc body binding")

    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "nested-proc-local-leak-forgery") do |node|
        if node.ref.index == escaped_inner_local.ref.index
          proc_body_statement_replace_node(
            node,
            AdamasV2::SyntaxNodeKind::Var,
            ([] of AdamasV2::NodeRef),
            nil,
            nil
          )
        else
          node
        end
      end
    end
    error.message.not_nil!.should contain("Proc body binding")
  end

  it "restores a do-block binding after a nested zero-formal Proc" do
    source = "->(seed : Int32) { receiver.process do |item| -> { seed + item }; item end }"
    result = proc_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    outer_body = proc_body_statement_body(tree)
    outer_body.children.size.should eq(1)
    wrapper = tree.resolve(outer_body.children.first)
    wrapper.kind.call_with_block?.should be_true
    block = tree.resolve(wrapper.children.last)
    block.block_parameters.map(&.name).should eq(["item"])
    proc_body_statement_text(result, block.header_span.not_nil!).should eq("|item|")
    proc_body_statement_text(result, block.end_span.not_nil!).should eq("end")
    block.children.size.should eq(2)

    nested = tree.resolve(block.children.first)
    nested.kind.proc_literal?.should be_true
    nested.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["ProcLiteralArrow", "ProcLiteralBody"])
    nested_body = tree.resolve(nested.children.last)
    nested_expression = tree.resolve(nested_body.children.first)
    nested_expression.kind.call?.should be_true
    nested_expression.name.should eq("+")
    nested_expression.children.map { |ref| tree.resolve(ref).name }.should eq(["seed", "item"])
    nested_expression.children.each { |ref| tree.resolve(ref).kind.var?.should be_true }

    callback_item = tree.resolve(nested_expression.children.last)
    unchanged = SyntaxTreeMutationHelpers.rebase_reachable(tree, "proc-do-callback-binding-identity") { |node| node }
    unchanged.nodes.size.should eq(tree.nodes.size)
    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "proc-do-callback-capture-call-forgery") do |node|
        if node.ref.index == callback_item.ref.index
          proc_body_statement_replace_node(
            node,
            AdamasV2::SyntaxNodeKind::Call,
            ([] of AdamasV2::NodeRef),
            AdamasV2::CallForm::Implicit,
            node.span
          )
        else
          node
        end
      end
    end
    error.message.not_nil!.should contain("Proc body binding")

    restored_item = tree.resolve(block.children.last)
    restored_item.kind.var?.should be_true
    restored_item.name.should eq("item")
    proc_body_statement_text(result, restored_item.span).should eq("item")
  end

  it "admits source-owned self reads beside captured method-local reads in a Proc body" do
    control_source = <<-CR
      class ProcBodySelfReadControl
        def run(context : Int32)
          ->(unused : Int32) { context }
        end
      end
    CR
    control = proc_body_statement_parse(control_source)
    control.status.should eq(AdamasV2::ParseStatus::Complete), control.issue.try(&.message)
    control_tree = control.tree.not_nil!
    control_body = proc_body_statement_body(control_tree)
    control_body.children.size.should eq(1)
    local_read = control_tree.resolve(control_body.children.first)
    local_read.kind.var?.should be_true
    local_read.name.should eq("context")
    local_read_start = control_source.index("{ context").not_nil! + 2
    local_read.span.start_byte.should eq(local_read_start.to_i64)
    local_read.span.end_byte.should eq((local_read_start + "context".bytesize).to_i64)
    proc_body_statement_text(control, local_read.span).should eq("context")

    source = <<-CR
      class ProcBodySelfReadCandidate
        def run(context : Int32)
          ->(unused : Int32) { self }
        end
      end
    CR
    result = proc_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    body = proc_body_statement_body(tree)
    body.children.size.should eq(1)
    self_read = tree.resolve(body.children.first)
    self_read.kind.var?.should be_true
    self_read.name.should eq("self")
    self_start = source.index("self }").not_nil!
    self_read.span.start_byte.should eq(self_start.to_i64)
    self_read.span.end_byte.should eq((self_start + "self".bytesize).to_i64)
    proc_body_statement_text(result, self_read.span).should eq("self")
  end

  it "admits a source-owned self read as the final argument in a Proc body call" do
    source = <<-CR
      class ProcBodySelfCallArgument
        def run(continuation : Int32, context : Int32, slot : Int32)
          ->(unused : Int32) { continuation.call(context, slot, self) }
        end
      end
    CR
    result = proc_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    body = proc_body_statement_body(tree)
    body.children.size.should eq(1)
    call = tree.resolve(body.children.first)
    call.kind.call?.should be_true
    call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    call.name.should eq("call")
    call.children.size.should eq(4)

    receiver = tree.resolve(call.children[0])
    receiver.kind.var?.should be_true
    receiver.name.should eq("continuation")
    arguments = call.children[1..].map { |ref| tree.resolve(ref) }
    arguments.map(&.name).should eq(["context", "slot", "self"] of String?)
    arguments.each { |argument| argument.kind.var?.should be_true }
    call_start = source.index("continuation.call(context, slot, self)").not_nil!
    call.span.start_byte.should eq(call_start.to_i64)
    call.span.end_byte.should eq((call_start + "continuation.call(context, slot, self)".bytesize).to_i64)
    argument_start = source.index("context, slot, self").not_nil!
    arguments.map(&.span).map(&.start_byte).should eq([
      argument_start.to_i64,
      (argument_start + "context, ".bytesize).to_i64,
      (argument_start + "context, slot, ".bytesize).to_i64,
    ])
    arguments.map { |argument| proc_body_statement_text(result, argument.span) }.should eq([
      "context",
      "slot",
      "self",
    ])
  end

  it "rejects a source-rebound self Var after an unchanged tree rebase" do
    source = <<-CR
      class ProcBodySelfRebound
        def run
          ->(unused : Int32) { self }
        end
      end
    CR
    result = proc_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    unchanged = proc_body_statement_rebind_tree(tree, source, "valid-proc-self-rebase")
    unchanged_body = proc_body_statement_body(unchanged)
    unchanged_body.children.size.should eq(1)
    unchanged_self = unchanged.resolve(unchanged_body.children.first)
    unchanged_self.kind.var?.should be_true
    unchanged_self.name.should eq("self")

    forged_source = source.sub("self }", "seed }")
    forged_source.bytesize.should eq(source.bytesize)
    fresh = proc_body_statement_parse(forged_source)
    fresh.status.should eq(AdamasV2::ParseStatus::Complete), fresh.issue.try(&.message)
    fresh_body = proc_body_statement_body(fresh.tree.not_nil!)
    fresh_body.children.size.should eq(1)
    fresh_call = fresh.tree.not_nil!.resolve(fresh_body.children.first)
    fresh_call.kind.call?.should be_true
    fresh_call.call_form.should eq(AdamasV2::CallForm::Implicit)
    fresh_call.name.should eq("seed")

    error = expect_raises(ArgumentError) do
      proc_body_statement_rebind_tree(tree, forged_source, "forged-proc-self-source")
    end
    error.message.not_nil!.should contain("Var nodes require a nonempty source-matching name")
  end

  it "admits indexed assignment in a Proc body with ordered target and value children" do
    source = "->(values : Array, value : Int32) { values[0] = value }"
    result = proc_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    body = proc_body_statement_body(tree)
    body.children.size.should eq(1)

    write = tree.resolve(body.children.first)
    write.kind.call?.should be_true
    write.call_form.should eq(AdamasV2::CallForm::IndexWrite)
    write.name.should eq("[]=")
    write.children.size.should eq(3)
    proc_body_statement_text(result, write.span).should eq("values[0] = value")

    receiver = tree.resolve(write.children[0])
    receiver.kind.var?.should be_true
    receiver.name.should eq("values")
    index = tree.resolve(write.children[1])
    index.kind.number_literal?.should be_true
    proc_body_statement_text(result, index.span).should eq("0")
    value = tree.resolve(write.children[2])
    value.kind.var?.should be_true
    value.name.should eq("value")
    proc_body_statement_text(result, value.span).should eq("value")
  end

  it "refuses multi-assignment in a Proc body" do
    proc_body_statement_expect_unsupported("->(value : Int32) { left, right = value, value }")
  end

  it "preserves the bound Proc formal under a call-argument splat" do
    source = "->(values : Array) { identity(*values) }"
    result = proc_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    body = proc_body_statement_body(tree)
    body.children.size.should eq(1)

    call = tree.resolve(body.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("identity")
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    call.children.size.should eq(1)
    splat = tree.resolve(call.children.first)
    splat.kind.should eq(AdamasV2::SyntaxNodeKind::CallArgumentSplat)
    splat.children.size.should eq(1)
    proc_body_statement_text(result, splat.span).should eq("*values")

    operand = tree.resolve(splat.children.first)
    operand.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    operand.name.should eq("values")
    proc_body_statement_text(result, operand.span).should eq("values")
  end

  it "refuses local operator assignment in a Proc body" do
    proc_body_statement_expect_unsupported("->(value : Int32) { value += 1 }")
  end

  it "admits a typed local declaration in a Proc body and binds later reads" do
    source = "->(value : Int32) { local : Int32 = value; local }"
    result = proc_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    body = proc_body_statement_body(tree)
    body.children.size.should eq(2)

    declaration = tree.resolve(body.children[0])
    declaration.kind.typed_local_declaration?.should be_true
    declaration.children.size.should eq(3)
    target = tree.resolve(declaration.children[0])
    target.kind.var?.should be_true
    target.name.should eq("local")
    type = tree.resolve(declaration.children[1])
    type.kind.path?.should be_true
    proc_body_statement_text(result, type.span).should eq("Int32")
    initializer = tree.resolve(declaration.children[2])
    initializer.kind.var?.should be_true
    initializer.name.should eq("value")

    later = tree.resolve(body.children[1])
    later.kind.var?.should be_true
    later.name.should eq("local")
  end

  it "admits an ordinary local assignment whose value is a prefix If" do
    source = "->(flag : Bool) { local = if flag\n 1\nelse\n 0\nend }"
    result = proc_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    body = proc_body_statement_body(tree)
    body.children.size.should eq(1)
    assignment = tree.resolve(body.children.first)
    assignment.kind.assign?.should be_true
    assignment.children.size.should eq(2)
    target = tree.resolve(assignment.children[0])
    target.kind.var?.should be_true
    target.name.should eq("local")
    proc_body_statement_text(result, target.span).should eq("local")

    value = tree.resolve(assignment.children[1])
    value.kind.if?.should be_true
    value.children.size.should eq(3)
    tree.assignment_rhs_if_member?(value.ref).should be_true
    proc_body_statement_text(result, value.span).should eq("if flag\n 1\nelse\n 0\nend")
    tree.resolve(value.children[0]).name.should eq("flag")
    tree.resolve(value.children[1]).kind.number_literal?.should be_true
    tree.resolve(value.children[2]).kind.number_literal?.should be_true
  end

  it "projects nested whole-arm Ifs in a Proc assignment value" do
    source = "->(outer : Bool, inner : Bool) { local = if outer\n if inner\n 1\n else\n 2\n end\nelse\n 3\nend }"
    result = proc_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    body = proc_body_statement_body(tree)
    body.children.size.should eq(1)
    assignment = tree.resolve(body.children.first)
    assignment.kind.assign?.should be_true

    outer = tree.resolve(assignment.children[1])
    outer.kind.if?.should be_true
    nested = tree.resolve(outer.children[1])
    nested.kind.if?.should be_true
    tree.assignment_rhs_if_member?(outer.ref).should be_true
    tree.assignment_rhs_if_member?(nested.ref).should be_true
    proc_body_statement_text(result, outer.span).should eq("if outer\n if inner\n 1\n else\n 2\n end\nelse\n 3\nend")
    proc_body_statement_text(result, nested.span).should eq("if inner\n 1\n else\n 2\n end")
  end

  it "admits source-linked elsif syntax without widening the Proc consumer projection" do
    source = "->(first : Bool, second : Bool) { local = if first\n 1\nelsif second\n 2\nelse\n 3\nend }"
    result = proc_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    body = proc_body_statement_body(tree)
    body.children.size.should eq(1)
    assignment = tree.resolve(body.children.first)
    assignment.kind.assign?.should be_true
    conditional = tree.resolve(assignment.children.last)
    conditional.kind.if?.should be_true
    conditional.children.size.should eq(3)
    nested_elsif = tree.resolve(conditional.children[2])
    nested_elsif.kind.if?.should be_true
    tree.assignment_rhs_if_member?(conditional.ref).should be_false
    proc_body_statement_text(result, conditional.span).should contain("elsif second")
  end

  it "admits a local assignment hidden in a Call arm of a Proc assignment If" do
    source = "->(flag : Bool, seed : Int32) { local = if flag\n identity(seed = 1)\nelse\n 0\nend }"
    result = proc_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    body = proc_body_statement_body(tree)
    assignment = tree.resolve(body.children.first)
    assignment.kind.assign?.should be_true
    conditional = tree.resolve(assignment.children[1])
    conditional.kind.if?.should be_true
    call = tree.resolve(conditional.children[1])
    call.kind.call?.should be_true
    call.name.should eq("identity")
    call.children.size.should eq(1)
    argument_assignment = tree.resolve(call.children.first)
    argument_assignment.kind.assign?.should be_true
    argument_target = tree.resolve(argument_assignment.children.first)
    argument_target.kind.var?.should be_true
    argument_target.name.should eq("seed")
    proc_body_statement_text(result, argument_target.span).should eq("seed")
    argument_value = tree.resolve(argument_assignment.children.last)
    argument_value.kind.number_literal?.should be_true
    proc_body_statement_text(result, argument_assignment.span).should eq("seed = 1")
  end

  it "replays local assignment call arguments in source order" do
    assign_first_source = "->(flag : Bool) { consume(local = flag, local) }"
    assign_first = proc_body_statement_parse(assign_first_source)
    assign_first.status.should eq(AdamasV2::ParseStatus::Complete), assign_first.issue.try(&.message)
    assign_first_tree = assign_first.tree.not_nil!
    assign_first_call = assign_first_tree.resolve(proc_body_statement_body(assign_first_tree).children.first)
    assign_first_call.kind.call?.should be_true
    assign_first_call.children.size.should eq(2)
    assignment = assign_first_tree.resolve(assign_first_call.children[0])
    assignment.kind.assign?.should be_true
    assignment_target = assign_first_tree.resolve(assignment.children[0])
    assignment_target.kind.var?.should be_true
    assignment_target.name.should eq("local")
    assignment_value = assign_first_tree.resolve(assignment.children[1])
    assignment_value.kind.var?.should be_true
    assignment_value.name.should eq("flag")
    later_read = assign_first_tree.resolve(assign_first_call.children[1])
    later_read.kind.var?.should be_true
    later_read.name.should eq("local")
    proc_body_statement_text(assign_first, assignment.span).should eq("local = flag")
    proc_body_statement_text(assign_first, later_read.span).should eq("local")

    read_first_source = "->(flag : Bool) { consume(local, local = flag) }"
    read_first = proc_body_statement_parse(read_first_source)
    read_first.status.should eq(AdamasV2::ParseStatus::Complete), read_first.issue.try(&.message)
    read_first_tree = read_first.tree.not_nil!
    read_first_call = read_first_tree.resolve(proc_body_statement_body(read_first_tree).children.first)
    read_first_call.kind.call?.should be_true
    read_first_call.children.size.should eq(2)
    future_read = read_first_tree.resolve(read_first_call.children[0])
    future_read.kind.call?.should be_true
    future_read.call_form.should eq(AdamasV2::CallForm::Implicit)
    future_read.name.should eq("local")
    future_read.children.should be_empty
    proc_body_statement_text(read_first, future_read.span).should eq("local")
    future_assignment = read_first_tree.resolve(read_first_call.children[1])
    future_assignment.kind.assign?.should be_true
    future_target = read_first_tree.resolve(future_assignment.children[0])
    future_target.kind.var?.should be_true
    future_target.name.should eq("local")
    future_value = read_first_tree.resolve(future_assignment.children[1])
    future_value.kind.var?.should be_true
    future_value.name.should eq("flag")
    proc_body_statement_text(read_first, future_assignment.span).should eq("local = flag")

    error = expect_raises(ArgumentError) do
      proc_body_statement_rebuild_tree(read_first_tree, "forged-proc-call-unbound-var") do |node|
        if node.ref.index == future_read.ref.index
          proc_body_statement_replace_node(
            node,
            AdamasV2::SyntaxNodeKind::Var,
            [] of AdamasV2::NodeRef,
            nil,
            nil
          )
        else
          node
        end
      end
    end
    error.message.not_nil!.should contain("Proc body binding")
    error.message.not_nil!.should contain("unbound local local")
  end

  it "refuses a postfix conditional as a Proc body value" do
    proc_body_statement_expect_unsupported("->(flag : Bool) { 1 if flag }")
  end

  it "refuses an instance-variable write seeded by a prefix If" do
    source = "->(flag : Bool) { @field = if flag\n 1\nelse\n 0\nend }"
    proc_body_statement_expect_unsupported(source)
  end

  it "composes direct assignment and existing IndexWrite roles through prefix If" do
    sources = [
      "->(flag : Bool) { local = if flag\n selected = 1\nelse\n 0\nend }",
      "->(values : Array(Int32), flag : Bool) { values[0] = if flag\n 1\nelse\n 0\nend }",
      "->(values : Array(Int32), flag : Bool) { local = if flag\n values[0] = 1\nelse\n 0\nend }",
      "->(values : Array(Int32)) { local = if values[0] = 1\n 1\nelse\n 0\nend }",
    ]
    sources.each do |source|
      result = proc_body_statement_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      body = proc_body_statement_body(tree)
      body.children.size.should eq(1)
    end
  end

  it "refuses a loop nested in a Proc assignment If arm" do
    source = "->(flag : Bool) { local = if flag\n while flag\n 1\n end\nelse\n 0\nend }"
    proc_body_statement_expect_unsupported(source)
  end

  it "composes a nested prefix Unless arm without widening assignment projection" do
    source = "->(flag : Bool) { local = if flag\n unless flag\n 1\n else\n 0\n end\nelse\n 0\nend }"
    result = proc_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    assignment = tree.resolve(proc_body_statement_body(tree).children.first)
    conditional = tree.resolve(assignment.children.last)
    conditional.kind.if?.should be_true
    nested_unless = tree.resolve(conditional.children[1])
    nested_unless.kind.unless?.should be_true
    tree.assignment_rhs_if_member?(conditional.ref).should be_false
    proc_body_statement_text(result, nested_unless.span).should eq("unless flag\n 1\n else\n 0\n end")
  end

  it "admits prefix If in a Proc-body call argument and preserves bound reads" do
    source = "->(flag : Bool, value : Int32) { consume(if flag\n value\nelse\n 0\nend) }"
    result = proc_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    body = proc_body_statement_body(tree)
    body.children.size.should eq(1)
    call = tree.resolve(body.children.first)
    call.kind.call?.should be_true
    call.children.size.should eq(1)
    conditional = tree.resolve(call.children.first)
    conditional.kind.if?.should be_true
    condition = tree.resolve(conditional.children[0])
    value = tree.resolve(conditional.children[1])
    condition.kind.var?.should be_true
    condition.name.should eq("flag")
    value.kind.var?.should be_true
    value.name.should eq("value")
    proc_body_statement_text(result, conditional.span).should eq("if flag\n value\nelse\n 0\nend")

    renamed_condition = source.sub("if flag", "if flog")
    renamed_condition.bytesize.should eq(source.bytesize)
    error = expect_raises(ArgumentError) do
      proc_body_statement_rebind_tree(tree, renamed_condition, "forged-proc-if-unbound-condition")
    end
    error.message.not_nil!.should_not be_empty

    error = expect_raises(ArgumentError) do
      proc_body_statement_rebuild_tree(tree, "forged-proc-if-bound-condition") { |node|
        if node.ref.index == condition.ref.index
          proc_body_statement_replace_node(
            node,
            AdamasV2::SyntaxNodeKind::Call,
            ([] of AdamasV2::NodeRef),
            AdamasV2::CallForm::Implicit,
            node.span
          )
        else
          node
        end
      }
    end
    error.message.not_nil!.should contain("implicit Call for bound local flag must be a Var")
  end

  it "refuses loop statements in a Proc body" do
    proc_body_statement_expect_unsupported("->(value : Int32) { while true\n  value\nend }")
  end

  it "admits a source-owned Begin/rescue expression in a typed Proc body" do
    source = "->(value : Int32) { begin\n  value\nrescue\n  value\nend }"
    result = proc_body_statement_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    body = proc_body_statement_body(tree)
    body.children.size.should eq(1)
    expression = tree.resolve(body.children.first)
    expression.kind.exception_handler?.should be_true
    expression.span.start_byte.should eq(source.index("begin").not_nil!.to_i64)
    proc_body_statement_text(result, expression.header_span.not_nil!).should eq("begin")
    proc_body_statement_text(result, expression.end_span.not_nil!).should eq("end")
    expression.children.size.should eq(2)
    protected_value = tree.resolve(expression.children.first)
    protected_value.kind.var?.should be_true
    protected_value.name.should eq("value")
    rescue_arm = tree.resolve(expression.children.last)
    rescue_arm.kind.rescue_arm?.should be_true
    rescue_arm.children.size.should eq(1)
    rescue_value = tree.resolve(rescue_arm.children.first)
    rescue_value.kind.var?.should be_true
    rescue_value.name.should eq("value")
  end

  it "refuses nested declarations in a Proc body" do
    proc_body_statement_expect_unsupported("->(value : Int32) { def nested; 1; end }")
  end

  it "keeps transfer atoms as source-authenticated Proc syntax" do
    sources = [
      {"method-loop-next", "class ProcBodyNextSyntax\n  def run\n    while true\n      ->(value : Int32) { next }\n    end\n  end\nend\n", "Next"},
      {"method-return", "class ProcBodyReturnSyntax\n  def run\n    ->(value : Int32) { return value }\n  end\nend\n", "Return"},
      {"method-loop-break", "class ProcBodyBreakSyntax\n  def run\n    while true\n      ->(value : Int32) { break }\n    end\n  end\nend\n", "Break"},
    ]

    sources.each do |entry|
      label, source, kind = entry
      result = proc_body_statement_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      body = proc_body_statement_body(tree)
      body.children.size.should eq(1), label
      transfer = tree.resolve(body.children.first)
      transfer.kind.to_s.should eq(kind), label
      transfer.span.start_byte.should eq(source.index(kind.downcase).not_nil!.to_i64), label
      if kind == "Return"
        transfer.children.size.should eq(1), label
        tree.resolve(transfer.children.first).name.should eq("value"), label
      else
        transfer.children.should be_empty, label
      end
    end
  end
end
