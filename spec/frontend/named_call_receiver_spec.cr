require "../spec_helper"

private def named_call_receiver_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("named-call-receiver-spec", "mem://named-call-receiver", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def named_call_receiver_tree(source : String) : AdamasV2::SyntaxTree
  result = named_call_receiver_parse(source)
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{source.inspect}: #{result.issue.try(&.message)}"
  result.tree.not_nil!
end

private def named_call_receiver_text(tree : AdamasV2::SyntaxTree, span : AdamasV2::SourceSpan) : String
  String.new(tree.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

describe "receivers and labels of named calls" do
  it "finds the receiver behind blocks, collection suffixes, groups and control words" do
    {
      "b { 1 }.f(k: 2)"                => "b { 1 }",
      "b(1) { 2 }.f(k: 2)"             => "b(1) { 2 }",
      "b do\n1\nend.f(k: 2)"           => "b do\n1\nend",
      "b(&.c).f(k: 2)"                 => "b(&.c)",
      "a[0].f(k: 2)"                   => "a[0]",
      "a[0]?.f(k: 2)"                  => "a[0]?",
      "a[0][1].f(k: 2)"                => "a[0][1]",
      "[1, 2].f(k: 2)"                 => "[1, 2]",
      "{1, 2}.f(k: 2)"                 => "{1, 2}",
      "(a + b).f(k: 2)"                => "(a + b)",
      "::A.f(k: 2)"                    => "::A",
      "::A::B.f(k: 2)"                 => "::A::B",
      "x = a.b(1).f(k: 2)"             => "a.b(1)",
      "return (a).f(k: 2) if b"        => "(a)",
      "if (a).f(k: 2)\nb\nend"         => "(a)",
      "x = y || (a).f(k: 2)"           => "(a)",
      "z(1, a[0]?.f(k: 2))"            => "a[0]?",
      "z { |x| x[0].f(k: 2) }"         => "x[0]",
      "b { 1 }.c.f(k: 2)"              => "b { 1 }.c",
      "b { 1 }.f k: 2"                 => "b { 1 }",
      "a[0]?.f k: 2"                   => "a[0]?",
      "a.each { |x| x }.f(k: g(l: 1))" => "a.each { |x| x }",
      "\"\#{b { 1 }.f(k: 2)}\""        => "b { 1 }",
      "def m\n  b { 1 }.f(k: 2)\nend"  => "b { 1 }",
      "->{ b { 1 }.f(k: 2) }"          => "b { 1 }",
    }.each do |source, expected|
      tree = named_call_receiver_tree(source)
      call = tree.nodes.find { |node| node.kind.call? && node.name == "f" }.not_nil!
      receiver = tree.resolve(call.children.first)
      named_call_receiver_text(tree, receiver.span).should eq(expected), source
      call.span.start_byte.should eq(receiver.span.start_byte), source
    end
  end

  it "separates a nilable index read from the condition behind it" do
    tree = named_call_receiver_tree("x = a[0]? if b.f(k: 1)\ny = a[0]? unless c\nz(k: 2)")
    tree.nodes.count(&.kind.named_argument?).should eq(2)
    tree.nodes.count { |node| node.kind.if? || node.kind.unless? }.should eq(2)
  end

  it "accepts every keyword as a label in parentheses" do
    %w[
      abstract alias annotation as as? asm begin break case class def do else elsif end ensure enum
      extend false for forall fun if in include instance_sizeof is_a? lib macro module next nil nil? of
      offsetof out pointerof private protected require rescue responds_to? return select self sizeof
      struct super then true type typeof uninitialized union unless until verbatim when while with yield
    ].each do |label|
      {"1", "B", "x.y"}.each do |value|
        source = "a(#{label}: #{value}, k: 2)\nb(l: 3)"
        tree = named_call_receiver_tree(source)
        labels = tree.nodes.select(&.kind.named_argument?).map(&.name)
        labels.should eq([label, "k", "l"]), source
      end
    end
  end

  it "keeps a keyword label out of the surrounding control structure" do
    [
      "if a(if: 1)\nb(k: 2)\nend",
      "while a(do: 1)\nb(end: 2)\nend",
      "def m\n  a(end: 1)\nend\nb(k: 2)",
      "a(end: 1) do\n1\nend\nb(k: 2)",
      "a(if: b, end: c) if d\nb(k: 2)",
      "x.y = A.new(\n  type: B,\n)\nb(k: 2)",
    ].each { |source| named_call_receiver_tree(source) }
  end

  it "rejects a repeated keyword label and a label apart from its colon" do
    ["a(type: 1, type: 2)", "a(if : 1)", "a(_: 1)"].each do |source|
      named_call_receiver_parse(source).status.should_not eq(AdamasV2::ParseStatus::Complete), source
    end
  end

  it "keeps the parameters of an external function out of the calls behind it" do
    [
      "lib L\n  fun a(if : T)\nend\nb(k: 1)",
      "lib L\n  fun a = B(if : T, class : U) : V\nend\nb(k: 1)",
      "lib L\n  fun a = \"real a\"(unless : T) : V\nend\nb(k: 1)",
    ].each do |source|
      tree = named_call_receiver_tree(source)
      tree.nodes.count(&.kind.named_argument?).should eq(1), source
    end
  end
end
