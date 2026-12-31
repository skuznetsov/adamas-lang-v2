require "../spec_helper"

private def typeof_spec_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("typeof-parser", "mem://typeof-parser/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def typeof_spec_complete!(source : String, label : String) : AdamasV2::SyntaxTree
  result = typeof_spec_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message} at #{issue.range.inspect}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil, label
  result.tree.not_nil!
end

private def typeof_spec_rejected!(source : String, label : String) : Nil
  result = typeof_spec_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message} at #{issue.range.inspect}" }
  result.status.should eq(AdamasV2::ParseStatus::Rejected), "#{label}: #{detail}"
  result.tree.should be_nil, label
  result.issue.should_not be_nil, label
end

private def typeof_spec_nodes(tree : AdamasV2::SyntaxTree) : Array(AdamasV2::SyntaxNode)
  tree.nodes.select { |node| node.kind.to_s == "TypeOf" }
end

private def typeof_spec_text(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : String
  node.span.validate_for!(tree.revision)
  String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

describe "typeof expression and type syntax" do
  it "parses ordered nested operands as an expression atom with shared postfix" do
    source = "typeof(foo(bar(1)) + baz(2) * 3, 4)\n"
    tree = typeof_spec_complete!(source, "nested-call-binary-operands")
    wrappers = typeof_spec_nodes(tree)
    wrappers.size.should eq(1)

    wrapper = wrappers.first
    typeof_spec_text(tree, wrapper).should eq("typeof(foo(bar(1)) + baz(2) * 3, 4)")
    operands = wrapper.children.map { |ref| tree.resolve(ref) }
    operands.size.should eq(2)
    operands.each { |operand| operand.span.start_byte.should be >= wrapper.span.start_byte }
    operands.each { |operand| operand.span.end_byte.should be <= wrapper.span.end_byte }
    operands[0].kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    operands[0].name.should eq("+")
    operands[1].kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    nested_calls = tree.nodes.select { |node| node.kind.call? && node.name.try { |name| name.in?("foo", "bar", "baz") } == true }
      .sort_by(&.span.start_byte)
    nested_calls.map(&.name).should eq(["foo", "bar", "baz"])

    postfix_source = "typeof(self).helper\n"
    postfix_tree = typeof_spec_complete!(postfix_source, "postfix-composition")
    type_of = typeof_spec_nodes(postfix_tree).first
    postfix = postfix_tree.nodes.find { |node| node.kind.call? && node.name == "helper" }.not_nil!
    postfix.children.should contain(type_of.ref)
  end

  it "accepts multiline trailing commas and TypeOf as a recursive type atom" do
    source = <<-CR
      alias Nested = Array(typeof(
        1 + 2,
        factory(3),
      ))? | String
    CR
    tree = typeof_spec_complete!(source, "multiline-type-atom")
    wrapper = typeof_spec_nodes(tree).first
    operands = wrapper.children.map { |ref| tree.resolve(ref) }
    operands.size.should eq(2)
    operands[0].kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    operands[1].kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    tree.nodes.any? { |node| node.kind == AdamasV2::SyntaxNodeKind::GenericType }.should be_true
    tree.nodes.any? { |node| node.kind == AdamasV2::SyntaxNodeKind::NilableType }.should be_true
    tree.nodes.any? { |node| node.kind == AdamasV2::SyntaxNodeKind::UnionType }.should be_true

    nested = typeof_spec_complete!("alias Inner = Array(typeof(typeof(1)))\n", "nested-typeof")
    typeof_spec_nodes(nested).size.should eq(2)
  end

  it "continues TypeOf source ownership after annotations and through tuple and array types" do
    root_tree = typeof_spec_complete!("@[Meta]\ntypeof(1)\n", "annotation-before-typeof")
    typeof_spec_nodes(root_tree).size.should eq(1)
    root_tree.nodes.count(&.kind.annotation?).should eq(1)

    source = <<-CR
      class AnnotatedTypes
        @[Meta]
        def types(value : Tuple(typeof(1), Array(typeof(2)))) : Array(typeof(value))
          typeof(value)
        end
      end
    CR
    tree = typeof_spec_complete!(source, "annotated-tuple-array-types")
    wrappers = typeof_spec_nodes(tree).sort_by(&.span.start_byte)
    wrappers.size.should eq(4)
    tree.nodes.count(&.kind.annotation?).should eq(1)
    tree.nodes.any? { |node| node.kind.generic_type? }.should be_true
    tree.nodes.any? { |node| node.kind.method_def? && node.name == "types" }.should be_true
  end

  it "clones local bindings for each typeof and keeps assignments inside that wrapper" do
    cases = [
      {
        "root",
        "seed = 1\nalias Snapshot = typeof(seed, local = 2, local)\nlocal\n",
      },
      {
        "nominal",
        "module Scope\n  seed = 1\n  alias Snapshot = typeof(seed, local = 2, local)\n  local\nend\n",
      },
      {
        "proc",
        "callback = ->(parameter : Int32) {\n  seed = 1\n  item : typeof(seed, local = 2, local)\n  local\n}\n",
      },
    ]

    cases.each do |label, source|
      tree = typeof_spec_complete!(source, "binding-clone-#{label}")
      wrapper = typeof_spec_nodes(tree).first
      operands = wrapper.children.map { |ref| tree.resolve(ref) }
      operands.size.should eq(3), label
      operands[0].kind.should eq(AdamasV2::SyntaxNodeKind::Var), label
      operands[0].name.should eq("seed"), label
      operands[1].kind.should eq(AdamasV2::SyntaxNodeKind::Assign), label
      assignment_target = tree.resolve(operands[1].children.first)
      assignment_target.kind.should eq(AdamasV2::SyntaxNodeKind::Var), label
      assignment_target.name.should eq("local"), label
      operands[2].kind.should eq(AdamasV2::SyntaxNodeKind::Var), label
      operands[2].name.should eq("local"), label
      following = tree.nodes.find do |node|
        node.kind.call? && node.name == "local" && node.span.start_byte > wrapper.span.end_byte
      end
      following.should_not be_nil, label
    end
  end

  it "replays earlier formal bindings in type slots without leaking a TypeOf assignment" do
    source = <<-CR
      def typed(prior : Int32, inside : typeof(prior, local = 2, local), after : typeof(local)) : typeof(prior)
        prior
      end
    CR
    tree = typeof_spec_complete!(source, "formal-and-result-bindings")
    wrappers = typeof_spec_nodes(tree).sort_by(&.span.start_byte)
    wrappers.size.should eq(3)

    inside = wrappers[0].children.map { |ref| tree.resolve(ref) }
    inside.size.should eq(3)
    inside[0].kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    inside[0].name.should eq("prior")
    inside[1].kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    inside[2].kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    inside[2].name.should eq("local")

    next_formal = tree.resolve(wrappers[1].children.first)
    next_formal.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    next_formal.name.should eq("local")
    result_type = tree.resolve(wrappers[2].children.first)
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    result_type.name.should eq("prior")

    body_prior = tree.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::Var && node.name == "prior" && node.span.start_byte > wrappers.last.span.end_byte
    end
    body_prior.should_not be_nil

    own_parameter = typeof_spec_complete!("def own(value : typeof(value)); end\n", "own-parameter-visibility")
    own_operand = own_parameter.resolve(typeof_spec_nodes(own_parameter).first.children.first)
    own_operand.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    own_operand.name.should eq("value")
  end

  it "uses the same expression grammar inside grouping but rejects postfix-if and a split opener" do
    grouped = typeof_spec_complete!("typeof((1 if true))\n", "grouped-postfix-if")
    typeof_spec_nodes(grouped).size.should eq(1)
    typeof_spec_rejected!("typeof(1 if true)\n", "postfix-if-outside-op-assign")
    typeof_spec_rejected!("typeof\n(1)\n", "newline-before-left-paren")
  end

  it "authenticates consumed parentheses on control-transfer operands" do
    source = <<-CR
      def transfer_operands
        typeof(return(1))
        typeof(return())
        while true
          typeof(break(1))
        end
        while true
          typeof(next())
        end
      end
    CR
    tree = typeof_spec_complete!(source, "control-transfer-operands")
    wrappers = typeof_spec_nodes(tree).sort_by(&.span.start_byte)
    wrappers.size.should eq(4)
    wrappers.each do |wrapper|
      operand = tree.resolve(wrapper.children.first)
      operand.kind.control_transfer?.should be_true
    end
    wrappers.map { |wrapper| tree.resolve(wrapper.children.first).kind }.should eq([
      AdamasV2::SyntaxNodeKind::Return,
      AdamasV2::SyntaxNodeKind::Return,
      AdamasV2::SyntaxNodeKind::Break,
      AdamasV2::SyntaxNodeKind::Next,
    ])
  end

  it "rejects empty, unterminated, and comma-less operand lists without publishing a tree" do
    [
      {"empty", "typeof()\n"},
      {"missing-right-paren", "typeof(1\n"},
      {"missing-left-paren", "typeof 1\n"},
      {"comma-less", "typeof(1 2)\n"},
    ].each do |label, source|
      typeof_spec_rejected!(source, "malformed-#{label}")
    end
  end

  it "reads names inside macros without a local binding" do
    [
      "{{ typeof(a) }}",
      "{% if typeof(a) %}\n{% end %}",
      "{% x = typeof(a, b) %}",
      "def f\n  {{ [typeof(a)] }}\nend",
    ].each_with_index { |source, index| typeof_spec_complete!(source, "macro-names-#{index}") }
  end
end
