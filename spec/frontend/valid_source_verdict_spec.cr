require "../spec_helper"

# `Rejected` says that the source is wrong. Pinned Crystal accepts every source
# in this file that is not marked as wrong, so the parser must either read it
# or say that it is unsupported.
private def verdict(source : String) : AdamasV2::ParseResult
  key = AdamasV2::SourceUnitKey.new("verdict", "mem://verdict.cr", "root")
  AdamasV2::Parser.new(AdamasV2::SourceRevision.capture(key, source.to_slice)).parse
end

private def expect_status(sources : Array(String), status : AdamasV2::ParseStatus) : Nil
  sources.each do |source|
    {source, verdict(source).status}.should eq({source, status})
  end
end

private def nodes(source : String)
  result = verdict(source)
  {source, result.status, result.issue.try(&.message)}.should eq({source, AdamasV2::ParseStatus::Complete, nil})
  result.tree.not_nil!.nodes.map do |node|
    {node.kind, node.name, node.call_form, node.span.start_byte, node.span.end_byte, node.children.size}
  end
end

describe "Verdicts on valid Crystal source" do
  it "reads a method name with an uppercase first letter like any other" do
    [
      "LibC.Foo", "LibC.Foo()", "LibC.Foo(1, 2)", "LibC.Foo 1, 2", "LibC.Foo(0, nil, out x)", "LibC.Foo.Foo(1).bar",
      "x = LibC.Foo(1)", "1 if LibC.Foo", "a ? LibC.Foo : 2", "LibC.Foo { |a| a }", "LibC.Foo(a: 1)",
      "a.map(&.Foo(1))", "LibC.Foo[1]", "LibC.Foo - 1", "LibC.Foo -1", "LibC\n  .Foo(1)", "!LibC.Foo", "@a.Foo",
      "LibC.Foo = 1", "LibC.Foo += 1", "LibC.Foo ||= 1", "a[1].Foo = 2",
      "case 1\nwhen .Foo, .Foo(1)\n  1\nend", "case {1, 2}\nwhen {.Foo, 1}\n  1\nend",
    ].each do |source|
      upper = nodes(source).map { |node| {node[0], node[1].try(&.sub("Foo", "foo")), *node[2..]} }
      {source, upper}.should eq({source, nodes(source.gsub("Foo", "foo"))})
    end
    # A constant takes no '?' or '!'.
    expect_status(["LibC.Foo?", "LibC.Foo?(1)"], AdamasV2::ParseStatus::Rejected)
  end

  it "reads a string with an interpolation as an index argument" do
    [
      %q(a["#{b}"]), %q(a["#{b}/x", 1]), %q(a[1, "#{b}"]), %q(a["#{b}"]?), %q(a["#{b}"] = 1), %q(a["#{b["c"]}"]),
      %q(a["]#{b}["]), %q(a["#{b}".size]),
    ].each do |source|
      nodes(source).any?(&.[0].interpolated_string?).should be_true, source
    end
    expect_status(["a[", "a[1,", "a[,]", %q(a["#{b}")], AdamasV2::ParseStatus::Rejected)
  end

  it "reads a library function named like a keyword" do
    %w(select end if class next self type).each do |name|
      tree = nodes("lib A\n  fun #{name}(a : Int32) : Int32\n  fun #{name} = foo\nend")
      tree.select(&.[0].lib_function_decl?).map(&.[1]).should eq([name, name])
    end
  end

  it "does not call valid source wrong" do
    expect_status([
      "lib A\n  fun def\nend", "lib A\n  fun foo = select\nend",
      "def a(b : T.class)\nend", "a.is_a?(T.class)", "def a(*b : *T)\nend",
      "a = Union(T.class, Nil)", "def a(b : Array(T.class))\nend", "def a(b : {T.class, U})\nend", "alias A = Foo(T?.class)",
      "def a(& : (Pointer(T), U) ->)\nend", "struct A\n  @b : (self, K -> V)?\nend",
      "class A\n  B.c [Int8], D\nend", "class A\n  B.c\nend",
      "macro a?\nend", "macro a!(b)\nend", "macro +(b)\nend", "macro [](*b)\nend",
      "case 1\nwhen .nil?\n  1\nend", "case 1\nwhen .is_a?(A)\n  1\nend",
      %q(lib A
  B = "\u{7f}E"
end),
    ], AdamasV2::ParseStatus::Unsupported)
  end

  it "still rejects wrong source at the same places" do
    expect_status([
      "lib A\n  fun 1\nend", "lib A\n  fun foo = 1\nend",
      "def a(b : T.x)\nend", "def a(b : T.)\nend", "def a(b : T 1)\nend", "a.is_a?(T.b)", "a.is_a?(T 1)",
      "a = Union(T.b, Nil)", "def a(b : Array(T.class?))\nend", "def a(b : {T.b, U})\nend", "a = Foo(T 1)",
      "class A\n  B 1\nend", "class A\n  B += 1\nend", "lib A\n  B.c\nend", "lib A\n  B =\nend",
      "macro 1\nend", "case 1\nwhen .1\n  1\nend",
    ], AdamasV2::ParseStatus::Rejected)
  end
end
