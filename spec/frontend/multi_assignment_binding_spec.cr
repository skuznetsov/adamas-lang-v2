require "../spec_helper"

private def multi_assignment_binding_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("multi-assignment-binding", "mem://multi-assignment/binding/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def multi_assignment_binding_text(result : AdamasV2::ParseResult, node : AdamasV2::SyntaxNode) : String
  span = node.span
  span.validate_for!(result.revision)
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def multi_assignment_binding_node!(
  result : AdamasV2::ParseResult,
  expression : String,
) : AdamasV2::SyntaxNode
  tree = result.tree.not_nil!
  matches = tree.nodes.select(&.kind.multi_assign?).select do |node|
    multi_assignment_binding_text(result, node) == expression
  end
  matches.size.should eq(1)
  matches.first
end

private def multi_assignment_binding_rebuild_with_kind(
  result : AdamasV2::ParseResult,
  victim : AdamasV2::SyntaxNode,
  kind : AdamasV2::SyntaxNodeKind,
) : AdamasV2::SyntaxTree
  tree = result.tree.not_nil!
  arena = AdamasV2::ArenaId.create(result.revision, "multi-assignment-binding-forgery")
  refs = tree.nodes.map_with_index { |_, index| AdamasV2::NodeRef.new(arena, index.to_i64) }
  nodes = tree.nodes.map_with_index do |node, index|
    children = node.children.map { |child| refs[child.index.to_i32] }
    if node.ref == victim.ref
      call_form = kind.call? ? AdamasV2::CallForm::Implicit : nil
      name_span = kind.call? ? node.span : nil
      AdamasV2::SyntaxNode.new(
        refs[index],
        kind,
        node.span,
        node.name,
        nil,
        [] of AdamasV2::NodeRef,
        call_form,
        name_span
      )
    else
      layout = node.multi_assignment_layout.try do |candidate|
        AdamasV2::MultiAssignmentLayout.new(candidate.target_count, candidate.assignment_span)
      end
      AdamasV2::SyntaxNode.new(
        refs[index],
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
        node.header_span,
        layout
      )
    end
  end
  AdamasV2::SyntaxTree.new(result.revision, arena, refs[tree.root.index.to_i32], nodes)
end

private def multi_assignment_binding_complete!(source : String, label : String) : AdamasV2::ParseResult
  result = multi_assignment_binding_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil
  result.tree.should_not be_nil
  result
end

private def multi_assignment_binding_postfix_rhs_case!(
  label : String,
  source : String,
  assignment_source : String,
  body_is_assignment : Bool,
  root_mixed_target : Bool,
) : Nil
  result = multi_assignment_binding_complete!(source, "pin-rhs-postfix-#{label}")
  tree = result.tree.not_nil!
  multi = multi_assignment_binding_node!(result, assignment_source)
  layout = multi.multi_assignment_layout.not_nil!
  layout.target_count.should eq(2)

  values = multi.children[layout.target_count..].map { |ref| tree.resolve(ref) }
  values.size.should eq(2)
  rhs_if_group = values.first
  rhs_if_group.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
  rhs_if_group.children.size.should eq(1)
  conditional = tree.resolve(rhs_if_group.children.first)
  conditional.kind.should eq(AdamasV2::SyntaxNodeKind::If)
  expected_if_source = body_is_assignment ? "(c = 1) if c" : "c if c = 1"
  multi_assignment_binding_text(result, conditional).should eq(expected_if_source)
  conditional.children.size.should eq(3)
  condition, then_body, else_body = conditional.children.map { |ref| tree.resolve(ref) }
  else_body.kind.should eq(AdamasV2::SyntaxNodeKind::Nop)

  if body_is_assignment
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    condition.name.should eq("c")
    multi_assignment_binding_text(result, condition).should eq("c")

    then_body.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    then_body.children.size.should eq(1)
    multi_assignment_binding_text(result, then_body).should eq("(c = 1)")
    assignment = tree.resolve(then_body.children.first)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    target, value = assignment.children.map { |ref| tree.resolve(ref) }
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("c")
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
  else
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    multi_assignment_binding_text(result, condition).should eq("c = 1")
    target, value = condition.children.map { |ref| tree.resolve(ref) }
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("c")
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)

    then_body.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    then_body.name.should eq("c")
    then_body.call_form.should eq(AdamasV2::CallForm::Implicit)
    then_body.children.should be_empty
  end

  trailing_start = source.rindex("c\n").not_nil!.to_i64
  trailing_reads = tree.nodes.select do |node|
    node.name == "c" && node.span.start_byte == trailing_start &&
      node.kind.in?(AdamasV2::SyntaxNodeKind::Var, AdamasV2::SyntaxNodeKind::Call)
  end
  trailing_reads.size.should eq(1)
  trailing_read = trailing_reads.first
  expected_trailing_kind = root_mixed_target ? AdamasV2::SyntaxNodeKind::Call : AdamasV2::SyntaxNodeKind::Var
  trailing_read.kind.should eq(expected_trailing_kind)
  if expected_trailing_kind.call?
    trailing_read.call_form.should eq(AdamasV2::CallForm::Implicit)
    trailing_read.children.should be_empty
  end
end

describe "multi-assignment binding ownership" do
  it "matches Pin's fresh-binding transitions for mixed local and IVar target order" do
    cases = {
      {
        "local-then-ivar",
        "class Probe\n  def run\n    a, @b = a, a\n    a\n    @b\n  end\nend\n",
        "a, @b = a, a",
        ["a", "@b"],
        [AdamasV2::SyntaxNodeKind::Var, AdamasV2::SyntaxNodeKind::InstanceVariable],
        [AdamasV2::SyntaxNodeKind::Call, AdamasV2::SyntaxNodeKind::Call],
        ["a", "a"],
        [AdamasV2::SyntaxNodeKind::Var, AdamasV2::SyntaxNodeKind::InstanceVariable],
        ["a", "@b"],
      },
      {
        "ivar-then-final-local",
        "class Probe\n  def run\n    @a, b = a, b\n    a\n    b\n    @a\n  end\nend\n",
        "@a, b = a, b",
        ["@a", "b"],
        [AdamasV2::SyntaxNodeKind::InstanceVariable, AdamasV2::SyntaxNodeKind::Var],
        [AdamasV2::SyntaxNodeKind::Call, AdamasV2::SyntaxNodeKind::Var],
        ["a", "b"],
        [AdamasV2::SyntaxNodeKind::Call, AdamasV2::SyntaxNodeKind::Var, AdamasV2::SyntaxNodeKind::InstanceVariable],
        ["a", "b", "@a"],
      },
      {
        "all-ivars",
        "class Probe\n  def run\n    @a, @b = a, b\n    a\n    b\n    @a\n    @b\n  end\nend\n",
        "@a, @b = a, b",
        ["@a", "@b"],
        [AdamasV2::SyntaxNodeKind::InstanceVariable, AdamasV2::SyntaxNodeKind::InstanceVariable],
        [AdamasV2::SyntaxNodeKind::Call, AdamasV2::SyntaxNodeKind::Call],
        ["a", "b"],
        [AdamasV2::SyntaxNodeKind::Call, AdamasV2::SyntaxNodeKind::Call,
         AdamasV2::SyntaxNodeKind::InstanceVariable, AdamasV2::SyntaxNodeKind::InstanceVariable],
        ["a", "b", "@a", "@b"],
      },
    }

    cases.each do |label, source, expression, target_names, target_kinds, rhs_kinds, rhs_names, later_kinds, later_names|
      result = multi_assignment_binding_complete!(source, "pin-#{label}")
      tree = result.tree.not_nil!
      multi = multi_assignment_binding_node!(result, expression)
      layout = multi.multi_assignment_layout.not_nil!
      targets = multi.children[0...layout.target_count].map { |ref| tree.resolve(ref) }
      targets.map(&.kind).should eq(target_kinds)
      targets.map(&.name).should eq(target_names)

      rhs = multi.children[layout.target_count..].map { |ref| tree.resolve(ref) }
      rhs.map(&.kind).should eq(rhs_kinds)
      rhs.map(&.name).should eq(rhs_names)
      rhs.each do |value|
        if value.kind.call?
          value.call_form.should eq(AdamasV2::CallForm::Implicit)
          value.children.should be_empty
        end
      end

      later = tree.nodes.select do |node|
        node.span.start_byte > multi.span.end_byte && later_names.includes?(node.name || "") &&
          node.kind.in?(AdamasV2::SyntaxNodeKind::Var, AdamasV2::SyntaxNodeKind::Call,
            AdamasV2::SyntaxNodeKind::InstanceVariable)
      end.sort_by(&.span.start_byte)
      later.map(&.kind).should eq(later_kinds)
      later.map(&.name).should eq(later_names)
    end
  end

  it "isolates only the first RHS for root mixed targets after an inherited local" do
    source = "known = 7\na, @b = known, known\nknown\n"
    result = multi_assignment_binding_complete!(source, "root-inherited-local-final-ivar")
    tree = result.tree.not_nil!
    multi = multi_assignment_binding_node!(result, "a, @b = known, known")
    layout = multi.multi_assignment_layout.not_nil!
    targets = multi.children[0...layout.target_count].map { |ref| tree.resolve(ref) }
    targets.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::Var,
      AdamasV2::SyntaxNodeKind::InstanceVariable,
    ])
    targets.map(&.name).should eq(["a", "@b"])

    rhs = multi.children[layout.target_count..].map { |ref| tree.resolve(ref) }
    rhs.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::Call,
      AdamasV2::SyntaxNodeKind::Var,
    ])
    rhs.map(&.name).should eq(["known", "known"])
    rhs[0].call_form.should eq(AdamasV2::CallForm::Implicit)
    rhs[0].children.should be_empty
    first_rhs_start = source.index("known, known").not_nil!
    [first_rhs_start, first_rhs_start + "known, ".bytesize].each_with_index do |start, index|
      rhs[index].span.start_byte.should eq(start.to_i64)
      rhs[index].span.end_byte.should eq((start + "known".bytesize).to_i64)
      multi_assignment_binding_text(result, rhs[index]).should eq("known")
    end

    trailing_start = source.rindex("known").not_nil!.to_i64
    trailing = tree.nodes.find do |node|
      node.name == "known" && node.span.start_byte == trailing_start
    end.not_nil!
    trailing.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    multi_assignment_binding_text(result, trailing).should eq("known")
  end

  it "retains inherited locals for method mixed targets with a final IVar" do
    source = "def probe\n  known = 7\n  a, @b = known, known\n  known\nend\n"
    result = multi_assignment_binding_complete!(source, "method-inherited-local-final-ivar")
    tree = result.tree.not_nil!
    multi = multi_assignment_binding_node!(result, "a, @b = known, known")
    layout = multi.multi_assignment_layout.not_nil!
    targets = multi.children[0...layout.target_count].map { |ref| tree.resolve(ref) }
    targets.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::Var,
      AdamasV2::SyntaxNodeKind::InstanceVariable,
    ])
    targets.map(&.name).should eq(["a", "@b"])

    rhs = multi.children[layout.target_count..].map { |ref| tree.resolve(ref) }
    rhs.map(&.kind).should eq([AdamasV2::SyntaxNodeKind::Var, AdamasV2::SyntaxNodeKind::Var])
    rhs.map(&.name).should eq(["known", "known"])
    first_rhs_start = source.index("known, known").not_nil!
    [first_rhs_start, first_rhs_start + "known, ".bytesize].each_with_index do |start, index|
      rhs[index].span.start_byte.should eq(start.to_i64)
      rhs[index].span.end_byte.should eq((start + "known".bytesize).to_i64)
      multi_assignment_binding_text(result, rhs[index]).should eq("known")
    end

    trailing_start = source.rindex("known").not_nil!.to_i64
    trailing = tree.nodes.find do |node|
      node.name == "known" && node.span.start_byte == trailing_start
    end.not_nil!
    trailing.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    multi_assignment_binding_text(result, trailing).should eq("known")
  end

  it "preserves body-before-condition binding in root mixed postfix RHS" do
    multi_assignment_binding_postfix_rhs_case!(
      "root-mixed-body-c-then-condition-assignment",
      "a, @b = (c if c = 1), 2\nc\n",
      "a, @b = (c if c = 1), 2",
      false,
      true
    )
  end

  it "preserves body-before-condition binding in root all-local postfix RHS" do
    multi_assignment_binding_postfix_rhs_case!(
      "root-all-local-body-c-then-condition-assignment",
      "a, b = (c if c = 1), 2\nc\n",
      "a, b = (c if c = 1), 2",
      false,
      false
    )
  end

  it "preserves body-before-condition binding in method mixed postfix RHS" do
    multi_assignment_binding_postfix_rhs_case!(
      "method-mixed-body-c-then-condition-assignment",
      "def probe\n  a, @b = (c if c = 1), 2\n  c\nend\n",
      "a, @b = (c if c = 1), 2",
      false,
      false
    )
  end

  it "preserves body-before-condition binding in method all-local postfix RHS" do
    multi_assignment_binding_postfix_rhs_case!(
      "method-all-local-body-c-then-condition-assignment",
      "def probe\n  a, b = (c if c = 1), 2\n  c\nend\n",
      "a, b = (c if c = 1), 2",
      false,
      false
    )
  end

  it "preserves condition binding from a parenthesized assignment in root mixed RHS" do
    multi_assignment_binding_postfix_rhs_case!(
      "root-mixed-assignment-body-then-condition-c",
      "a, @b = ((c = 1) if c), 2\nc\n",
      "a, @b = ((c = 1) if c), 2",
      true,
      true
    )
  end

  it "preserves condition binding from a parenthesized assignment in root all-local RHS" do
    multi_assignment_binding_postfix_rhs_case!(
      "root-all-local-assignment-body-then-condition-c",
      "a, b = ((c = 1) if c), 2\nc\n",
      "a, b = ((c = 1) if c), 2",
      true,
      false
    )
  end

  it "preserves condition binding from a parenthesized assignment in method mixed RHS" do
    multi_assignment_binding_postfix_rhs_case!(
      "method-mixed-assignment-body-then-condition-c",
      "def probe\n  a, @b = ((c = 1) if c), 2\n  c\nend\n",
      "a, @b = ((c = 1) if c), 2",
      true,
      false
    )
  end

  it "preserves condition binding from a parenthesized assignment in method all-local RHS" do
    multi_assignment_binding_postfix_rhs_case!(
      "method-all-local-assignment-body-then-condition-c",
      "def probe\n  a, b = ((c = 1) if c), 2\n  c\nend\n",
      "a, b = ((c = 1) if c), 2",
      true,
      false
    )
  end

  it "keeps mixed target membership in an authenticated control body" do
    source = "class Controlled\n  def run(flag : Bool)\n    if flag\n      local, @field = local, local\n    end\n  end\nend\n"
    result = multi_assignment_binding_complete!(source, "mixed-target-control-body")
    tree = result.tree.not_nil!
    control = tree.nodes.find(&.kind.if?).not_nil!
    body = tree.resolve(control.children[1])
    statements = body.kind.expressions? ? body.children.map { |ref| tree.resolve(ref) } : [body]
    statements.size.should eq(1)
    statement = statements.first
    statement.kind.should eq(AdamasV2::SyntaxNodeKind::MultiAssign)
    multi_assignment_binding_text(result, statement).should eq("local, @field = local, local")
    layout = statement.multi_assignment_layout.not_nil!
    statement.children[0...layout.target_count].map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::Var,
      AdamasV2::SyntaxNodeKind::InstanceVariable,
    ])
    statement.children[layout.target_count..].map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::Call,
      AdamasV2::SyntaxNodeKind::Call,
    ])
  end

  it "replays mixed root bindings through nominal initializers and Proc captures" do
    source = <<-CRYSTAL
      root_local, @root_value = root_local, root_local
      root_local
      class Capture
        value = root_local
      end
      ->(item : Int32) { root_local }
    CRYSTAL
    result = multi_assignment_binding_complete!(source, "root-mixed-target-capture")
    tree = result.tree.not_nil!
    multi = multi_assignment_binding_node!(result, "root_local, @root_value = root_local, root_local")
    layout = multi.multi_assignment_layout.not_nil!
    multi.children[0...layout.target_count].map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::Var,
      AdamasV2::SyntaxNodeKind::InstanceVariable,
    ])
    rhs = multi.children[layout.target_count..].map { |ref| tree.resolve(ref) }
    rhs.map(&.kind).should eq([AdamasV2::SyntaxNodeKind::Call, AdamasV2::SyntaxNodeKind::Call])
    rhs.map(&.name).should eq(["root_local", "root_local"])

    nominal_assignment = tree.nodes.find do |node|
      node.kind.assign? && node.children.size == 2 &&
        multi_assignment_binding_text(result, tree.resolve(node.children.first)) == "value"
    end.not_nil!
    nominal_value = tree.resolve(nominal_assignment.children.last)
    nominal_value.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    nominal_value.name.should eq("root_local")

    proc_literal = tree.nodes.find(&.kind.proc_literal?).not_nil!
    proc_capture = tree.nodes.find do |node|
      node.kind.var? && node.name == "root_local" &&
        proc_literal.span.start_byte <= node.span.start_byte && node.span.end_byte <= proc_literal.span.end_byte
    end.not_nil!
    proc_capture.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
  end

  it "rejects a forged local RHS Call changed to Var" do
    source = "class BindingForgery\n  def run\n    a, @b = a, a\n  end\nend\n"
    result = multi_assignment_binding_complete!(source, "forged-call-as-var-donor")
    tree = result.tree.not_nil!
    multi = multi_assignment_binding_node!(result, "a, @b = a, a")
    rhs_call = tree.resolve(multi.children[2])
    rhs_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    expect_raises(ArgumentError) do
      multi_assignment_binding_rebuild_with_kind(result, rhs_call, AdamasV2::SyntaxNodeKind::Var)
    end
  end

  it "rejects a forged final-local RHS Var changed to implicit Call" do
    source = "class BindingForgery\n  def run\n    @a, b = a, b\n  end\nend\n"
    result = multi_assignment_binding_complete!(source, "forged-var-as-call-donor")
    tree = result.tree.not_nil!
    multi = multi_assignment_binding_node!(result, "@a, b = a, b")
    rhs_var = tree.resolve(multi.children[3])
    rhs_var.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    expect_raises(ArgumentError) do
      multi_assignment_binding_rebuild_with_kind(result, rhs_var, AdamasV2::SyntaxNodeKind::Call)
    end
  end

  it "does not read targets and preserves progressive RHS bindings through nominal and callback scopes" do
    source = <<-CRYSTAL
      root_first, root_second = root_first, root_second
      use root_first, root_second
      class Capture
        value = root_first + root_second
      end
      ->(item : Int32) { root_first + root_second }
    CRYSTAL
    result = multi_assignment_binding_complete!(source, "root-progressive-capture")
    tree = result.tree.not_nil!

    multi = tree.nodes.find(&.kind.multi_assign?).not_nil!
    layout = multi.multi_assignment_layout.not_nil!
    layout.target_count.should eq(2)
    multi_assignment_binding_text(result, multi).should eq("root_first, root_second = root_first, root_second")
    multi.children.size.should eq(4)

    targets = multi.children[0...layout.target_count].map { |ref| tree.resolve(ref) }
    targets.map(&.name).should eq(["root_first", "root_second"])
    targets.each { |target| target.kind.should eq(AdamasV2::SyntaxNodeKind::Var) }

    rhs = multi.children[layout.target_count..].map { |ref| tree.resolve(ref) }
    rhs.size.should eq(2)
    rhs[0].kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    rhs[0].call_form.should eq(AdamasV2::CallForm::Implicit)
    rhs[0].name.should eq("root_first")
    rhs[1].kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    rhs[1].name.should eq("root_second")

    use_call = tree.nodes.find { |node| node.kind.call? && node.name == "use" }.not_nil!
    use_arguments = use_call.children.map { |ref| tree.resolve(ref) }
    use_arguments.map(&.name).should eq(["root_first", "root_second"])
    use_arguments.each { |argument| argument.kind.should eq(AdamasV2::SyntaxNodeKind::Var) }

    nominal_assignment = tree.nodes.find do |node|
      node.kind.assign? && node.children.size == 2 &&
        multi_assignment_binding_text(result, tree.resolve(node.children.first)) == "value"
    end.not_nil!
    nominal_value = tree.resolve(nominal_assignment.children.last)
    nominal_value.name.should eq("+")
    nominal_value.children.map { |ref| tree.resolve(ref) }.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::Var,
      AdamasV2::SyntaxNodeKind::Var,
    ])

    proc_literal = tree.nodes.find(&.kind.proc_literal?).not_nil!
    captured_names = tree.nodes.select do |node|
      node.kind.var? && (node.name == "root_first" || node.name == "root_second") &&
        proc_literal.span.start_byte < node.span.start_byte && node.span.end_byte <= proc_literal.span.end_byte
    end.sort_by(&.span.start_byte).map(&.name)
    captured_names.should eq(["root_first", "root_second"])
  end

  it "binds method-local multi-assignment targets for later reads" do
    source = <<-CRYSTAL
      class MethodBindings
        def calculate(receiver : Receiver)
          local_first, local_second = 1, 2
          local_first + local_second
          receiver.each { |item| local_first + local_second }
        end
      end
    CRYSTAL
    result = multi_assignment_binding_complete!(source, "method-local-values")
    tree = result.tree.not_nil!
    multi = tree.nodes.find(&.kind.multi_assign?).not_nil!
    layout = multi.multi_assignment_layout.not_nil!
    layout.target_count.should eq(2)
    multi.children[0...layout.target_count].map { |ref| tree.resolve(ref).name }.should eq([
      "local_first",
      "local_second",
    ])

    reads = tree.nodes.select do |node|
      node.kind.var? && (node.name == "local_first" || node.name == "local_second") &&
        node.span.start_byte > multi.span.end_byte
    end.sort_by(&.span.start_byte)
    reads.map(&.name).should eq([
      "local_first",
      "local_second",
      "local_first",
      "local_second",
    ])

    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    block = tree.resolve(wrapper.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block_expression = tree.resolve(block.children.first)
    block_expression.name.should eq("+")
    block_reads = block_expression.children.map { |ref| tree.resolve(ref) }
    block_reads.map(&.name).should eq(["local_first", "local_second"])
    block_reads.each { |read| read.kind.should eq(AdamasV2::SyntaxNodeKind::Var) }
  end

  it "keeps root locals out of later method scopes" do
    source = <<-CRYSTAL
      outer_value, other_value = 1, 2
      class IsolatedMethod
        def read
          outer_value
        end
      end
    CRYSTAL
    result = multi_assignment_binding_complete!(source, "method-scope-reset")
    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "read" }.not_nil!
    body = tree.resolve(method.children.last)
    implicit_read = tree.nodes.find do |node|
      node.kind.call? && node.call_form == AdamasV2::CallForm::Implicit && node.name == "outer_value" &&
        body.span.start_byte <= node.span.start_byte && node.span.end_byte <= body.span.end_byte
    end.not_nil!
    implicit_read.children.should be_empty
  end
end
