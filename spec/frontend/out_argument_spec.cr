require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def out_argument_parse(source : String) : AdamasV2::ParseResult
  key = AdamasV2::SourceUnitKey.new("out-argument", "mem://out-argument.cr", "root")
  AdamasV2::Parser.new(AdamasV2::SourceRevision.capture(key, source.to_slice)).parse
end

private def out_argument_tree(source : String) : AdamasV2::SyntaxTree
  result = out_argument_parse(source)
  {source, result.status, result.issue.try(&.message)}.should eq({source, AdamasV2::ParseStatus::Complete, nil})
  result.tree.not_nil!
end

private def out_argument_text(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : String
  String.new(tree.revision.bytes[node.span.start_byte.to_i32...node.span.end_byte.to_i32])
end

# The source text and the target kind of every output argument, in order.
private def out_arguments(source : String) : Array(Tuple(String, String))
  tree = out_argument_tree(source)
  arguments = tree.nodes.select(&.kind.out_argument?).sort_by(&.span.start_byte)
  arguments.map { |node| {out_argument_text(tree, node), tree.resolve(node.children.first).kind.to_s} }
end

# Every plain use of a name as `Var` or `Call`, in source order.
private def out_argument_reads(source : String, name : String) : Array(String)
  tree = out_argument_tree(source)
  targets = tree.nodes.select(&.kind.out_argument?).map(&.children.first)
  nodes = tree.nodes.select { |node| node.name == name && (node.kind.var? || node.kind.call?) && !targets.includes?(node.ref) }
  nodes.to_a.sort_by(&.span.start_byte).map(&.kind.to_s)
end

private def out_argument_refusals(rows : Hash(String, String), status : AdamasV2::ParseStatus) : Nil
  rows.each do |source, message|
    result = out_argument_parse(source)
    {source, result.status, result.issue.try(&.message), result.tree}.should eq({source, status, message, nil})
  end
end

private def out_argument_call(revision : AdamasV2::SourceRevision, node : AdamasV2::SyntaxNode) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref, AdamasV2::SyntaxNodeKind::Call, node.span, "out", nil, node.children,
    AdamasV2::CallForm::ImplicitArguments,
    AdamasV2::SourceSpan.new(revision, node.span.start_byte, node.span.start_byte + 3)
  )
end

describe "Output arguments" do
  it "reads the marker at the start of every call argument" do
    {
      "f(out x)"                                    => [{"out x", "Var"}],
      "f(1, out x, 2)"                              => [{"out x", "Var"}],
      "f out x"                                     => [{"out x", "Var"}],
      "f 1, out x"                                  => [{"out x", "Var"}],
      "a.f(out x)"                                  => [{"out x", "Var"}],
      "a.f out x"                                   => [{"out x", "Var"}],
      "a[out x]"                                    => [{"out x", "Var"}],
      "a[1, out x]?"                                => [{"out x", "Var"}],
      "f(k: out x)"                                 => [{"out x", "Var"}],
      "f k: out x"                                  => [{"out x", "Var"}],
      "f(out: out x)"                               => [{"out x", "Var"}],
      "f(out x, out y)"                             => [{"out x", "Var"}, {"out y", "Var"}],
      "f(out @x)"                                   => [{"out @x", "InstanceVariable"}],
      "f(out _)"                                    => [{"out _", "DiscardTarget"}],
      "f(k: out _, l: out @y)"                      => [{"out _", "DiscardTarget"}, {"out @y", "InstanceVariable"}],
      "f(out out)"                                  => [{"out out", "Var"}],
      "f(out type, out of)"                         => [{"out type", "Var"}, {"out of", "Var"}],
      "f(out\n  x)"                                 => [{"out\n  x", "Var"}],
      "f(out # note\n  x)"                          => [{"out # note\n  x", "Var"}],
      "f(*a, out x)"                                => [{"out x", "Var"}],
      "f(out x, *a)"                                => [{"out x", "Var"}],
      "f(out x, &.foo)"                             => [{"out x", "Var"}],
      "f(out x, &a)"                                => [{"out x", "Var"}],
      "f(out x) { |y| y }"                          => [{"out x", "Var"}],
      "f out x do\n  1\nend"                        => [{"out x", "Var"}],
      "f(g(out x), out y)"                          => [{"out x", "Var"}, {"out y", "Var"}],
      "\"\#{f(out x)}\""                            => [{"out x", "Var"}],
      "class A\n  def m\n    f(out @x)\n  end\nend" => [{"out @x", "InstanceVariable"}],
    }.each do |source, expected|
      {source, out_arguments(source)}.should eq({source, expected})
    end
  end

  it "keeps the labels of a call that also has output arguments" do
    {
      "f(out x, b: 1)"                    => ["b"],
      "f(out x, b: 1, c: x)"              => ["b", "c"],
      "f(a: out x, b: x)"                 => ["a", "b"],
      "f a: out x, b: x"                  => ["a", "b"],
      "f out x, b: 1, c: 2"               => ["b", "c"],
      "a.f out x, b: 1"                   => ["b"],
      "f(g(out x, b: 1), c: x)"           => ["b", "c"],
      "f(g out x, b: 1)"                  => ["b"],
      "f(out x, b: 1) { x }"              => ["b"],
      "f out x, b: g(out y, c: 1)"        => ["b", "c"],
      "def m\n  f(out x, b: 1)\n  x\nend" => ["b"],
    }.each do |source, labels|
      names = out_argument_tree(source).nodes.select(&.kind.named_argument?).to_a.sort_by(&.span.start_byte).map(&.name)
      {source, names}.should eq({source, labels})
    end
  end

  it "makes the target a local from the argument on" do
    {
      "x\nf(out x)\nx"                            => ["Call", "Var"],
      "f(x, out x, x)\nx"                         => ["Call", "Var", "Var"],
      "f(out x, k: x)"                            => ["Var"],
      "f(k: out x, l: x)"                         => ["Var"],
      "f out x, x"                                => ["Var"],
      "f(g(out x), x)"                            => ["Var"],
      "f(out x)\ntypeof(x)"                       => ["Var"],
      "f(k: out x)\n\"\#{x}\""                    => ["Var"],
      "if f(out x)\n  x\nend\nx"                  => ["Var", "Var"],
      "f(out x) ? x : 1"                          => ["Var"],
      "x if f(out x)"                             => ["Call"],
      "f { g(out x); x }\nx"                      => ["Var", "Call"],
      "->{ f(out x); x }\nx"                      => ["Var", "Call"],
      "def m\n  f(out x)\n  x\nend\nx"            => ["Var", "Call"],
      "def m(a)\n  a.f(k: out x)\n  ->{ x }\nend" => ["Var"],
      "f(out @x)\nx"                              => ["Call"],
      "f(out _)\nx"                               => ["Call"],
    }.each do |source, expected|
      {source, out_argument_reads(source, "x")}.should eq({source, expected})
    end
  end

  it "reads the same word as an ordinary name anywhere else" do
    [
      "out x", "out(x)", "a = out x", "[out(x)]", "{1, out(x)}", "f((out x))", "a.out x", "f(a.out x)", "a.out = 1",
      "f(out: 1)", "f(&.out)", "f(!out)", "out = 1\nout + 1", "out x, b: 1", "f(a ? out(x) : 1)", "f(outx)",
      "out = 1\nout.x", "class A\n  def out\n  end\nend",
    ].each do |source|
      {source, out_arguments(source)}.should eq({source, [] of {String, String}})
    end
  end

  it "rejects a marker without a target" do
    message = "expected a variable, an instance variable or '_' after out"
    out_argument_refusals({
      "f(out)"     => message,
      "f(out, 1)"  => message,
      "f(out 1)"   => message,
      "f(out A)"   => message,
      "f(out @@x)" => message,
      "f(out (x))" => message,
      "f(out *x)"  => message,
      "f(k: out)"  => message,
      "a[out]"     => message,
      "f(out.x)"   => message,
      "f(out = 1)" => message,
      "f(out + 1)" => message,
    }, AdamasV2::ParseStatus::Rejected)
  end

  it "refuses valid forms that it does not carry yet" do
    suffix = "a suffixed out argument name is outside the parser slice"
    keyword = "a keyword as an out argument name is outside the parser slice"
    transfer = "an out argument or a call named out as a control-transfer payload is outside the current transfer syntax slice"
    out_argument_refusals({
      "f(out x?)"                     => suffix,
      "f(out nil)"                    => keyword,
      "f(out \\\nx)"                  => "this layout after out is outside the parser slice",
      "a[1, out x] = 1"               => "indexed write requires exactly one index argument",
      "def m\n  yield 1, out x\nend"  => "out Yield arguments are outside the positional Yield slice",
      "def m\n  yield(1, out x)\nend" => "out Yield arguments are outside the positional Yield slice",
      "break out x"                   => transfer,
      "def m\n  return out x\nend"    => transfer,
      "def m\n  return(out x)\nend"   => transfer,
      "f { next out x }"              => transfer,
      "@[A(out x)]\ndef g\nend"       => "out arguments in annotations are outside the parser slice",
      "{{ f(out x) }}"                => "out arguments in macro expressions are outside the parser slice",
    }, AdamasV2::ParseStatus::Unsupported)
  end

  it "rejects trees that lose the marker or move it out of an argument" do
    ["f(out x)", "f out x", "a.f(1, out x)", "a[out x]", "f(k: out x)"].each do |source|
      tree = out_argument_tree(source)
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "out-argument-copy") { |node| node }.nodes.size.should eq(tree.nodes.size)

      error = expect_raises(ArgumentError) do
        SyntaxTreeMutationHelpers.rebase_reachable(tree, "out-argument-call") do |node|
          next out_argument_call(tree.revision, node) if node.kind.out_argument?
          node
        end
      end
      {source, error.message}.should eq({source, "an argument that starts with out must be an OutArgument"})
    end

    tree = out_argument_tree("out(x)\n")
    call = tree.nodes.find! { |node| node.kind.call? && node.name == "out" }
    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "out-argument-statement") do |node|
        next node unless node.ref == call.ref
        AdamasV2::SyntaxNode.new(node.ref, AdamasV2::SyntaxNodeKind::OutArgument, node.span, nil, nil, node.children)
      end
    end
  end
end
