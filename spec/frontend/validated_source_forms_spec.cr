require "../spec_helper"

# The parser builds a tree and separate validators check it against the source
# again. Each form here was once parsed and then refused by a validator, which
# stopped the compiler instead of reporting a position.
private def validated_form(source : String, profile = AdamasV2::SourceLanguageProfile::Crystal) : AdamasV2::ParseResult
  key = AdamasV2::SourceUnitKey.new("validated-form", "mem://validated-form.cr", "root")
  AdamasV2::Parser.new(AdamasV2::SourceRevision.capture(key, source.to_slice), language_profile: profile).parse
end

private def expect_forms(sources : Array(String), status = AdamasV2::ParseStatus::Complete) : Nil
  sources.each do |source|
    {AdamasV2::SourceLanguageProfile::Crystal, AdamasV2::SourceLanguageProfile::ExperimentalAdamas}.each do |profile|
      result = validated_form(source, profile)
      {source, result.status, result.issue.try(&.message)}.should eq({source, status, nil})
    end
  end
end

describe "Source forms that validators check again" do
  it "accepts a value spelled like a keyword before a modifier or a branch colon" do
    expect_forms([
      "a.class if x", "a.end unless x", "f :def if x", "f(:begin) if x", "a = type if x",
      "type = 1\ntype if x", "def f(type)\n  type if type\nend", "x ? type : 1", "x ? a.def : 1",
      "x ? a &.def : 1", "x ? a + type : 1", "a ? 1 : b ? type : 2", "[a ? type : 1]",
    ])
  end

  it "accepts an assignment as an element of a literal" do
    expect_forms([
      "{x = a, b}", "{a, x = b}", "[x = 1]", "[1, x = 2]", "[x = y = 1]", "[@x = 1]",
      "{x = 1 => 2}", "{1 => x = 2}", "[1, x = 2] of Int32", "Set{x = 1, 2}",
      "case {a, x = b}\nwhen {1, 2}\n  3\nend",
    ])
    tree = validated_form("{x = a, b}").tree.not_nil!
    tuple = tree.nodes.find!(&.kind.tuple_literal?)
    tuple.children.map { |child| tree.resolve(child).kind }.should eq([
      AdamasV2::SyntaxNodeKind::Assign, AdamasV2::SyntaxNodeKind::Call,
    ])
  end

  it "reads implicit receivers in the slots of a tuple condition" do
    expect_forms([
      "case {a, b}\nwhen {.x?, .y?}\n  1\nend",
      "case {a, b}\nwhen {.x?, 1}, {2, .y?}\n  1\nend",
    ])
    {"case a\nwhen {.x?, .y?}\n  1\nend", "{.x?, 1}"}.each do |source|
      {source, validated_form(source).status.complete?}.should eq({source, false})
    end
  end

  it "does not take a symbol, a member or a label for the end of a loop" do
    expect_forms([
      "while x\n  f :end\nend", "while x\n  f a: :end\nend", "while x\n  f 1, a: :end\nend",
      "while x\n  f a: x.end\nend", "while x\n  f a: 1, end: 2\nend",
      "while x\n  case v\n  when :end\n    1\n  end\nend",
    ])
  end

  it "keeps the commas of a nested body out of the argument list" do
    expect_forms([
      "f(build do\n  g a, b\nend, inner: 1)", "f(build do |a, b|\n  a\nend, inner: 1)",
      "f(if x\n  g a, b\nend, inner: 1)", "f(begin\n  g a, b\nend, inner: 1)",
      "f(->do\n  g a, b\nend, inner: 1)", "f(a, [] of A, b, inner: 1)",
      "f x, inner: build do\n  g a, b\nend", "f a: if x\n  g 1, 2\nend, b: 1",
    ])
    tree = validated_form("f(build do\n  g(a, b: 1)\nend, inner: 1)").tree.not_nil!
    arguments = tree.nodes.select(&.kind.named_argument?)
    arguments.map(&.name).sort_by!(&.to_s).should eq(["b", "inner"])
  end

  it "does not read the text of a macro as code" do
    expect_forms([
      "{% if x %}don't{% end %}\nx = [1]", "{% if x %}don't{% end %}\nx = {1, 2}",
      "{% if x %}don't{% end %}\nx = {1 => 2}", "{% if x %}don't{% end %}\nx = [1] of Int32",
      "{% if x %}\"{% else %}({% end %}\nx = {1, [2]}", "{% if x %}1.{% end %}\nx = [1]",
      "macro m\n  )\nend\nx = [1]", "macro m\n  \\{% [1] %}\nend\nx = [1]",
      "{% begin %}) {% for n in [1] %}1{% end %}{% end %}",
      "{% begin %}don't {% for n in [1] %}1{% end %}{% end %}",
    ])
  end

  it "still refuses brackets that do not close after a macro" do
    {"{% if x %}]{% end %}\nx = [1", "{% if x %}[{% end %}\nx = 1]", "macro m\n  (\nend\nx = [1)"}.each do |source|
      {source, validated_form(source).status.complete?}.should eq({source, false})
    end
  end
end
