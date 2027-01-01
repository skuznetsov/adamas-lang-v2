require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def uninitialized_parse(source : String) : AdamasV2::ParseResult
  key = AdamasV2::SourceUnitKey.new("uninitialized-value", "mem://uninitialized-value.cr", "root")
  AdamasV2::Parser.new(AdamasV2::SourceRevision.capture(key, source.to_slice)).parse
end

private def uninitialized_tree(source : String) : AdamasV2::SyntaxTree
  result = uninitialized_parse(source)
  {source, result.status, result.issue.try(&.message)}.should eq({source, AdamasV2::ParseStatus::Complete, nil})
  result.tree.not_nil!
end

private def uninitialized_text(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : String
  String.new(tree.revision.bytes[node.span.start_byte.to_i32...node.span.end_byte.to_i32])
end

# The target kind and the source text of every uninitialized value, in order.
private def uninitialized_values(source : String) : Array(Tuple(String, String))
  tree = uninitialized_tree(source)
  assignments = tree.nodes.select { |node| node.kind.assign? && tree.resolve(node.children[1]).kind.uninitialized_value? }
  tree.nodes.count(&.kind.uninitialized_value?).should eq(assignments.size)
  assignments.to_a.sort_by(&.span.start_byte).map do |node|
    {tree.resolve(node.children[0]).kind.to_s, uninitialized_text(tree, tree.resolve(node.children[1]))}
  end
end

# Every plain read of `x` as `Var` or `Call`, in source order.
private def uninitialized_reads(source : String) : Array(String)
  tree = uninitialized_tree(source)
  targets = tree.nodes.select(&.kind.assign?).map(&.children.first)
  nodes = tree.nodes.select { |node| node.name == "x" && (node.kind.var? || node.kind.call?) && !targets.includes?(node.ref) }
  nodes.to_a.sort_by(&.span.start_byte).map(&.kind.to_s)
end

private def uninitialized_refusals(rows : Hash(String, String), status : AdamasV2::ParseStatus) : Nil
  rows.each do |source, message|
    result = uninitialized_parse(source)
    {source, result.status, result.issue.try(&.message), result.tree}.should eq({source, status, message, nil})
  end
end

private def uninitialized_call(revision : AdamasV2::SourceRevision, node : AdamasV2::SyntaxNode) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref, AdamasV2::SyntaxNodeKind::Call, node.span, "uninitialized", nil, node.children,
    AdamasV2::CallForm::ImplicitArguments,
    AdamasV2::SourceSpan.new(revision, node.span.start_byte, node.span.start_byte + 13)
  )
end

describe "Uninitialized values" do
  it "keeps the type of the value for every variable target" do
    {
      "x = uninitialized A"                            => [{"Var", "uninitialized A"}],
      "x = uninitialized ::A::B"                       => [{"Var", "uninitialized ::A::B"}],
      "x = uninitialized A(B, C)"                      => [{"Var", "uninitialized A(B, C)"}],
      "x = uninitialized A*"                           => [{"Var", "uninitialized A*"}],
      "x = uninitialized A[4]"                         => [{"Var", "uninitialized A[4]"}],
      "x = uninitialized A?"                           => [{"Var", "uninitialized A?"}],
      "x = uninitialized A | B"                        => [{"Var", "uninitialized A | B"}],
      "x = uninitialized (A | B)"                      => [{"Var", "uninitialized (A | B)"}],
      "x = uninitialized(A)"                           => [{"Var", "uninitialized(A)"}],
      "x = uninitialized {A, B}"                       => [{"Var", "uninitialized {A, B}"}],
      "x = uninitialized self"                         => [{"Var", "uninitialized self"}],
      "x = uninitialized typeof(1)"                    => [{"Var", "uninitialized typeof(1)"}],
      "x = # note\n  uninitialized A"                  => [{"Var", "uninitialized A"}],
      "x = uninitialized A # note"                     => [{"Var", "uninitialized A"}],
      "type = uninitialized A"                         => [{"Var", "uninitialized A"}],
      "uninitialized = uninitialized A"                => [{"Var", "uninitialized A"}],
      "class A\n  @x = uninitialized B\nend"           => [{"InstanceVariable", "uninitialized B"}],
      "class A\n  @@x = uninitialized B\nend"          => [{"ClassVariable", "uninitialized B"}],
      "def f\n  @x = uninitialized A\nend"             => [{"InstanceVariable", "uninitialized A"}],
      "x = y = uninitialized A"                        => [{"Var", "uninitialized A"}],
      "f(x = uninitialized A, k: 1)"                   => [{"Var", "uninitialized A"}],
      "f(k: x = uninitialized A)"                      => [{"Var", "uninitialized A"}],
      "(x = uninitialized A).b"                        => [{"Var", "uninitialized A"}],
      "x = uninitialized A if y"                       => [{"Var", "uninitialized A"}],
      "x = uninitialized A* if y"                      => [{"Var", "uninitialized A*"}],
      "if x = uninitialized A\n  1\nend"               => [{"Var", "uninitialized A"}],
      "->{ x = uninitialized A; x }"                   => [{"Var", "uninitialized A"}],
      "f { x = uninitialized A }"                      => [{"Var", "uninitialized A"}],
      "x = uninitialized A\n@y = uninitialized B\nf x" => [{"Var", "uninitialized A"}, {"InstanceVariable", "uninitialized B"}],
    }.each do |source, expected|
      {source, uninitialized_values(source)}.should eq({source, expected})
    end
  end

  it "makes the target a local before its own type" do
    {
      "x\nx = uninitialized A\nx"                           => ["Call", "Var"],
      "x = uninitialized typeof(x)"                         => ["Var"],
      "@x = uninitialized typeof(x)\nx"                     => ["Call", "Call"],
      "f(x, x = uninitialized A, x)"                        => ["Call", "Var"],
      "f { x = uninitialized A; x }\nx"                     => ["Var", "Call"],
      "def m\n  x = uninitialized typeof(x)\nend\nx"        => ["Var", "Call"],
      "def m\n  y = ->{ x = uninitialized typeof(x) }\nend" => ["Var"],
      "class A\n  x = uninitialized typeof(x)\nend"         => ["Var"],
    }.each do |source, expected|
      {source, uninitialized_reads(source)}.should eq({source, expected})
    end
  end

  it "reads the same word as an ordinary name anywhere else" do
    [
      "uninitialized A", "uninitialized(A)", "f uninitialized A", "[uninitialized(A)]", "x = [uninitialized]",
      "x = (uninitialized A)", "x = f(uninitialized)", "x = a.uninitialized", "a.b = uninitialized",
      "a[0] = uninitialized", "_ = uninitialized", "x = 1\nx += uninitialized", "x = 1\nx ||= uninitialized", "a.uninitialized = 1",
      "x = 1\nx == uninitialized", "uninitialized = 1", "x = uninitializeds A", "f(uninitialized: 1)",
      "def f(x = uninitialized)\nend", "def uninitialized\nend",
    ].each do |source|
      {source, uninitialized_values(source)}.should eq({source, [] of {String, String}})
    end
  end

  it "rejects a value without a type and a multiple assignment" do
    type = "expected a type after 'uninitialized'"
    multiple = "a multiple assignment cannot hold an uninitialized value"
    uninitialized_refusals({
      "x = uninitialized"         => type,
      "x = uninitialized\nA"      => type,
      "@x = uninitialized"        => type,
      "x, y = uninitialized A"    => multiple,
      "x, y = uninitialized"      => multiple,
      "x, @y = uninitialized A"   => multiple,
      "x, y = uninitialized A, 1" => multiple,
    }, AdamasV2::ParseStatus::Rejected)
  end

  it "refuses valid forms that it does not carry yet" do
    proc = "Proc types are outside the parser slice in this type position"
    macros = "uninitialized values in macro expressions are outside the parser slice"
    uninitialized_refusals({
      "x = uninitialized A -> B"    => proc,
      "x = uninitialized -> A"      => proc,
      "x = uninitialized A, B -> C" => "a comma before a type after an uninitialized value is outside the parser slice",
      "x = uninitialized {a: A}"    => "NamedTuple type syntax is outside the common type slice",
      "x = uninitialized \\\n  A"   => "line continuations inside an uninitialized value are outside the parser slice",
      "{{ x = uninitialized A }}"   => macros,
      "{% x = uninitialized A %}"   => macros,
    }, AdamasV2::ParseStatus::Unsupported)
  end

  it "rejects trees that lose the value or move it out of its slot" do
    ["x = uninitialized A", "@x = uninitialized A", "f(x = uninitialized A)"].each do |source|
      tree = uninitialized_tree(source)
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "uninitialized-copy") { |node| node }.nodes.size.should eq(tree.nodes.size)

      error = expect_raises(ArgumentError) do
        SyntaxTreeMutationHelpers.rebase_reachable(tree, "uninitialized-call") do |node|
          next uninitialized_call(tree.revision, node) if node.kind.uninitialized_value?
          node
        end
      end
      {source, error.message}.should eq({source, "a variable value that starts with uninitialized must be an UninitializedValue"})
    end

    message = "UninitializedValue must be the value of one variable assignment"
    {
      "uninitialized A\n"       => message,
      "_ = uninitialized A\n"   => message,
      "a.b = uninitialized A\n" => "Call form or arity does not match the bounded grammar",
      "x = [uninitialized A]\n" => "array elements must be an ordered expression prefix of their literal children",
    }.each do |source, expected|
      tree = uninitialized_tree(source)
      call = tree.nodes.find! { |node| node.kind.call? && node.name == "uninitialized" }
      error = expect_raises(ArgumentError) do
        SyntaxTreeMutationHelpers.rebase_reachable(tree, "uninitialized-moved") do |node|
          next node unless node.ref == call.ref
          AdamasV2::SyntaxNode.new(node.ref, AdamasV2::SyntaxNodeKind::UninitializedValue, node.span, nil, nil, node.children)
        end
      end
      {source, error.message}.should eq({source, expected})
    end
  end
end
