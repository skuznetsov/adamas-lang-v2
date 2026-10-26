require "../spec_helper"

private def common_multi_assignment_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-multi-assignment", "mem://common-multi-assignment/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def common_multi_assignment_complete!(source : String, label : String) : AdamasV2::ParseResult
  result = common_multi_assignment_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil
  result.root.should_not be_nil
  result.tree.should_not be_nil
  result
end

private def common_multi_assignment_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  span.validate_for!(result.revision)
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def common_multi_assignment_node!(
  result : AdamasV2::ParseResult,
  expression : String,
  target_names : Array(String),
  value_count : Int32,
  target_kinds : Array(AdamasV2::SyntaxNodeKind)? = nil,
) : AdamasV2::SyntaxNode
  tree = result.tree.not_nil!
  matches = tree.nodes.select(&.kind.multi_assign?).select do |node|
    common_multi_assignment_text(result, node.span) == expression
  end
  matches.size.should eq(1)
  multi = matches.first
  layout = multi.multi_assignment_layout.not_nil!
  layout.target_count.should eq(target_names.size)
  multi.children.size.should eq(target_names.size + value_count)
  targets = multi.children[0...layout.target_count].map { |ref| tree.resolve(ref) }
  expected_kinds = target_kinds || Array.new(target_names.size, AdamasV2::SyntaxNodeKind::Var)
  targets.map(&.kind).should eq(expected_kinds)
  targets.map(&.name).should eq(target_names)
  common_multi_assignment_text(result, layout.assignment_span).should eq("=")
  common_multi_assignment_text(result, multi.span).should eq(expression)
  multi
end

private def common_multi_assignment_self_initialization!(source : String, label : String) : AdamasV2::ParseResult
  result = common_multi_assignment_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Rejected), "#{label}: #{result.issue.try(&.message)}"
  issue = result.issue.not_nil!
  issue.code.should eq(AdamasV2::ParseIssueCode::SelfInitialization)
  rhs_start = source.index("= b, b").not_nil! + 2
  issue.range.validate_for!(result.revision)
  issue.range.start_byte.should eq(rhs_start.to_i64)
  issue.range.end_byte.should eq((rhs_start + 1).to_i64)
  result.root.should be_nil
  result.tree.should be_nil
  result
end

private def common_multi_assignment_unsupported!(source : String, label : String) : AdamasV2::ParseResult
  result = common_multi_assignment_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{label}: #{result.issue.try(&.message)}"
  issue = result.issue.not_nil!
  issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  result.root.should be_nil
  result.tree.should be_nil
  result
end

private def common_multi_assignment_rejected!(source : String, label : String) : AdamasV2::ParseResult
  result = common_multi_assignment_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Rejected), "#{label}: #{result.issue.try(&.message)}"
  result.issue.should_not be_nil
  result.root.should be_nil
  result.tree.should be_nil
  result
end

describe "common multi-assignment grammar" do
  it "preserves target and RHS slots with exact root source spans" do
    result = common_multi_assignment_complete!("first, second = 1, 2\n", "root-two-values")
    multi = common_multi_assignment_node!(result, "first, second = 1, 2", ["first", "second"], 2)
    tree = result.tree.not_nil!
    values = multi.children[2..].map { |ref| tree.resolve(ref) }
    values.map(&.kind).should eq([AdamasV2::SyntaxNodeKind::NumberLiteral, AdamasV2::SyntaxNodeKind::NumberLiteral])
    values.map(&.value).should eq(["1", "2"])
  end

  it "accepts one RHS value and keeps commas inside a nested call" do
    result = common_multi_assignment_complete!("left, right = pair(1, 2)\n", "one-call-value")
    multi = common_multi_assignment_node!(result, "left, right = pair(1, 2)", ["left", "right"], 1)
    value = result.tree.not_nil!.resolve(multi.children[2])
    value.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    value.name.should eq("pair")
    value.children.size.should eq(2)
    value.children.map { |ref| result.tree.not_nil!.resolve(ref).value }.should eq(["1", "2"])
  end

  it "uses the final target for progressive RHS binding and binds prefixes for later reads" do
    source = "first, second = first, second\nconsume first, second\n"
    result = common_multi_assignment_complete!(source, "progressive-binding")
    multi = common_multi_assignment_node!(result, "first, second = first, second", ["first", "second"], 2)
    tree = result.tree.not_nil!
    values = multi.children[2..].map { |ref| tree.resolve(ref) }
    values.map(&.kind).should eq([AdamasV2::SyntaxNodeKind::Call, AdamasV2::SyntaxNodeKind::Var])
    values.map(&.name).should eq(["first", "second"])
    reads = tree.nodes.select do |node|
      node.kind.var? && (node.name == "first" || node.name == "second") && node.span.start_byte > multi.span.end_byte
    end.sort_by(&.span.start_byte)
    reads.map(&.name).should eq(["first", "second"])
  end

  it "leaves duplicate RHS reads unbound until the value list is complete" do
    result = common_multi_assignment_complete!("a, b = a, a\na\n", "duplicate-rhs-reads")
    multi = common_multi_assignment_node!(result, "a, b = a, a", ["a", "b"], 2)
    tree = result.tree.not_nil!
    values = multi.children[2..].map { |ref| tree.resolve(ref) }
    values.map(&.kind).should eq([AdamasV2::SyntaxNodeKind::Call, AdamasV2::SyntaxNodeKind::Call])
    values.map(&.name).should eq(["a", "a"])
    later_read = tree.nodes.select do |node|
      node.kind.var? && node.name == "a" && node.span.start_byte > multi.span.end_byte
    end
    later_read.size.should eq(1)
  end

  it "supports three targets with progressive reads and a single nested scalar RHS assignment" do
    source = "a, b, c = a, b, c\nx, y = 1, z = 2\n"
    result = common_multi_assignment_complete!(source, "three-target-nested-scalar")
    three = common_multi_assignment_node!(result, "a, b, c = a, b, c", ["a", "b", "c"], 3)
    values = three.children[3..].map { |ref| result.tree.not_nil!.resolve(ref) }
    values.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::Call,
      AdamasV2::SyntaxNodeKind::Call,
      AdamasV2::SyntaxNodeKind::Var,
    ])
    values.map(&.name).should eq(["a", "b", "c"])

    nested = common_multi_assignment_node!(result, "x, y = 1, z = 2", ["x", "y"], 2)
    nested_values = nested.children[2..].map { |ref| result.tree.not_nil!.resolve(ref) }
    nested_values.first.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    nested_values.last.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    nested_values.last.name.should be_nil
  end

  it "retains duplicate target slots without collapsing the target list" do
    result = common_multi_assignment_complete!("same, same = 1, 2\n", "duplicate-targets")
    multi = common_multi_assignment_node!(result, "same, same = 1, 2", ["same", "same"], 2)
    multi.children.size.should eq(4)
  end

  it "admits instance-variable targets in leading, trailing, and all-instance-variable positions" do
    cases = {
      {
        "trailing-instance-variable",
        "class Probe\n  def run\n    a, @b = a, a\n  end\nend\n",
        "a, @b = a, a",
        ["a", "@b"],
        [AdamasV2::SyntaxNodeKind::Var, AdamasV2::SyntaxNodeKind::InstanceVariable],
      },
      {
        "leading-instance-variable",
        "class Probe\n  def run\n    @a, b = a, b\n  end\nend\n",
        "@a, b = a, b",
        ["@a", "b"],
        [AdamasV2::SyntaxNodeKind::InstanceVariable, AdamasV2::SyntaxNodeKind::Var],
      },
      {
        "all-instance-variable-targets",
        "class Probe\n  def run\n    @a, @b = a, b\n  end\nend\n",
        "@a, @b = a, b",
        ["@a", "@b"],
        [AdamasV2::SyntaxNodeKind::InstanceVariable, AdamasV2::SyntaxNodeKind::InstanceVariable],
      },
    }
    cases.each do |label, source, expression, names, kinds|
      result = common_multi_assignment_complete!(source, label)
      multi = common_multi_assignment_node!(result, expression, names, 2, kinds)
      layout = multi.multi_assignment_layout.not_nil!
      layout.target_count.should eq(2)
      common_multi_assignment_text(result, multi.span).should eq(expression)
      common_multi_assignment_text(result, layout.assignment_span).should eq("=")
    end
  end

  it "keeps a clause-free BeginExpression as an expression around its multi-assignment body" do
    baseline = <<-CR
      class BeginMultiAssignmentControl
        def run(value)
          @left, @right = value, value + 1
        end
      end
    CR
    common_multi_assignment_complete!(baseline, "begin-body-direct-control")

    source = <<-CR
      class BeginMultiAssignmentExpression
        def run(value)
          result = begin
            @left, @right = value, value + 1
            value
          end
          result
        end
      end
    CR
    result = common_multi_assignment_complete!(source, "begin-expression-multi-assignment")
    tree = result.tree.not_nil!
    assignment = tree.nodes.find do |node|
      node.kind.assign? && node.children.size == 2 &&
        common_multi_assignment_text(result, node.span).starts_with?("result = begin")
    end.not_nil!
    begin_node = tree.resolve(assignment.children.last)
    begin_node.kind.begin_expression?.should be_true
    begin_node.children.size.should eq(1)
    common_multi_assignment_text(result, begin_node.header_span.not_nil!).should eq("begin")
    common_multi_assignment_text(result, begin_node.end_span.not_nil!).should eq("end")

    body = tree.resolve(begin_node.children.first)
    body.kind.expressions?.should be_true
    body.children.size.should eq(2)
    multi = common_multi_assignment_node!(result, "@left, @right = value, value + 1", ["@left", "@right"], 2,
      [AdamasV2::SyntaxNodeKind::InstanceVariable, AdamasV2::SyntaxNodeKind::InstanceVariable])
    body.children.first.should eq(multi.ref)
    tree.resolve(body.children.last).name.should eq("value")
  end

  it "admits direct free, private, and nominal method-body statements" do
    source = <<-CRYSTAL
      def free_method
        free_left, free_right = 1, 2
      end
      private def private_method
        private_left, private_right = 3, 4
      end
      class MultiHost
        def nominal_method
          nominal_left, nominal_right = 5, 6
        end
      end
    CRYSTAL
    result = common_multi_assignment_complete!(source, "method-hosts")
    tree = result.tree.not_nil!
    assignments = tree.nodes.select(&.kind.multi_assign?).sort_by(&.span.start_byte)
    assignments.size.should eq(3)
    assignments.map do |node|
      layout = node.multi_assignment_layout.not_nil!
      node.children[0...layout.target_count].map { |ref| tree.resolve(ref).name }
    end.should eq([
      ["free_left", "free_right"],
      ["private_left", "private_right"],
      ["nominal_left", "nominal_right"],
    ])
  end

  it "admits contextual local target names" do
    result = common_multi_assignment_complete!("for, of = 1, 2\nfor\nof\n", "contextual-targets")
    multi = common_multi_assignment_node!(result, "for, of = 1, 2", ["for", "of"], 2)
    values = multi.children[2..].map { |ref| result.tree.not_nil!.resolve(ref) }
    values.map(&.value).should eq(["1", "2"])
  end

  it "admits postfix controls on root and method multi-assignment statements" do
    cases = {
      {"root-two-values", "first, second = 1, 2 if true\n", "first, second = 1, 2", "first, second = 1, 2 if true", 2, AdamasV2::SyntaxNodeKind::If, "true"},
      {"root-one-value", "first, second = 1 if true\n", "first, second = 1", "first, second = 1 if true", 1, AdamasV2::SyntaxNodeKind::If, "true"},
      {"method-if", "def f\n  first, second = 1, 2 if true\nend\n", "first, second = 1, 2", "first, second = 1, 2 if true", 2, AdamasV2::SyntaxNodeKind::If, "true"},
      {"method-unless", "def f\n  first, second = pair(3, 4) unless false\nend\n", "first, second = pair(3, 4)", "first, second = pair(3, 4) unless false", 1, AdamasV2::SyntaxNodeKind::Unless, "false"},
      {"method-one-value", "def f\n  first, second = 5 if true\nend\n", "first, second = 5", "first, second = 5 if true", 1, AdamasV2::SyntaxNodeKind::If, "true"},
    }
    cases.each do |label, source, assignment_source, wrapper_source, value_count, wrapper_kind, condition_source|
      result = common_multi_assignment_complete!(source, "postfix-#{label}")
      tree = result.tree.not_nil!
      assignment = common_multi_assignment_node!(result, assignment_source, ["first", "second"], value_count)
      layout = assignment.multi_assignment_layout.not_nil!
      layout.target_count.should eq(2)
      assignment.children.size.should eq(2 + value_count)

      wrappers = tree.nodes.select do |node|
        node.kind == wrapper_kind && node.children.size == 3 &&
          tree.resolve(node.children[1]).ref == assignment.ref
      end
      wrappers.size.should eq(1)
      wrapper = wrappers.first
      common_multi_assignment_text(result, wrapper.span).should eq(wrapper_source)
      wrapper.span.start_byte.should eq(assignment.span.start_byte)
      condition = tree.resolve(wrapper.children[0])
      condition.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
      condition.value.should eq(condition_source)
      tree.resolve(wrapper.children[2]).kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
    end
  end

  it "does not treat a trailing loop keyword as part of the final RHS" do
    common_multi_assignment_unsupported!("def loop_suffix\n  first, second = 1, 2 while true\nend\n", "loop-suffix")
  end

  it "reports valid but unadmitted target productions as Unsupported" do
    sources = {
      "class-variable"            => "def f\n  @@value, local = 1, 2\nend\n",
      "receiver-property"         => "def f(object)\n  local, object.value = 1, 2\nend\n",
      "indexed-target"            => "def f(items)\n  local, items[0] = 1, 2\nend\n",
      "ivar-receiver-property"    => "def f\n  local, @object.value = 1, 2\nend\n",
      "ivar-receiver-index"       => "def f\n  local, @items[0] = 1, 2\nend\n",
      "contextual-indexed-target" => "def f\n  local, for[0] = 1, 2\nend\n",
      "splat-target"              => "def f\n  local, *rest = 1, 2\nend\n",
    }
    sources.each do |label, source|
      common_multi_assignment_unsupported!(source, "excluded-#{label}")
    end
  end

  it "reports Pin self-initialization for a final local preceded by an IVar target" do
    source = "class Probe\n  def run\n    @a, b = b, b\n  end\nend\n"
    common_multi_assignment_self_initialization!(source, "ivar-prefix-final-local-self-initialization")
  end

  it "rejects surplus RHS values as a measured arity mismatch" do
    common_multi_assignment_rejected!("left, right = 1, 2, 3\n", "surplus-rhs")
    common_multi_assignment_rejected!("left, middle, right = 1, 2\n", "partial-rhs")
  end
end
