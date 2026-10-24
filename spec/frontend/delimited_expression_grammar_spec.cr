require "../spec_helper"

private def delimited_expression_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("delimited-expression-grammar-spec", "mem://delimited-expression-grammar/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def delimited_expression_literal_child(
  source : String,
  label : String,
  expected_literal : AdamasV2::SyntaxNodeKind,
) : AdamasV2::SyntaxNodeKind
  result = delimited_expression_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  tree = result.tree.not_nil!
  literal = tree.nodes.find { |node| node.kind == expected_literal }.not_nil!
  literal.children.size.should eq(1)
  tree.resolve(literal.children.first).kind
end

private def delimited_expression_incomplete(source : String, label : String) : Nil
  result = delimited_expression_parse(source, label)
  puts "CONTROL #{label} status=#{result.status} issue=#{result.issue.try(&.message)} tree=#{!result.tree.nil?}"
  result.status.should_not eq(AdamasV2::ParseStatus::Complete), label
  result.tree.should be_nil
end

describe "shared delimited ordinary-value grammar" do
  fixtures = [
    {"array-yield", "def probe\n  [yield]\nend\n", AdamasV2::SyntaxNodeKind::NonemptyArrayLiteral, AdamasV2::SyntaxNodeKind::Yield},
    {"tuple-yield", "def probe\n  {yield}\nend\n", AdamasV2::SyntaxNodeKind::TupleLiteral, AdamasV2::SyntaxNodeKind::Yield},
    {"array-if", "def probe(flag)\n  [if flag\n    1\n  else\n    2\n  end]\nend\n", AdamasV2::SyntaxNodeKind::NonemptyArrayLiteral, AdamasV2::SyntaxNodeKind::If},
    {"tuple-if", "def probe(flag)\n  {if flag\n    1\n  else\n    2\n  end}\nend\n", AdamasV2::SyntaxNodeKind::TupleLiteral, AdamasV2::SyntaxNodeKind::If},
    {"array-pointerof", "def probe(value)\n  [pointerof(value)]\nend\n", AdamasV2::SyntaxNodeKind::NonemptyArrayLiteral, AdamasV2::SyntaxNodeKind::PointerOf},
    {"tuple-pointerof", "def probe(value)\n  {pointerof(value)}\nend\n", AdamasV2::SyntaxNodeKind::TupleLiteral, AdamasV2::SyntaxNodeKind::PointerOf},
    {"array-interpolation", "def probe(value)\n  [\"\#{value}\"]\nend\n", AdamasV2::SyntaxNodeKind::NonemptyArrayLiteral, AdamasV2::SyntaxNodeKind::InterpolatedString},
    {"tuple-interpolation", "def probe(value)\n  {\"\#{value}\"}\nend\n", AdamasV2::SyntaxNodeKind::TupleLiteral, AdamasV2::SyntaxNodeKind::InterpolatedString},
    {"array-macro-output", "def probe\n  [{{1}}]\nend\n", AdamasV2::SyntaxNodeKind::NonemptyArrayLiteral, AdamasV2::SyntaxNodeKind::MacroOutputExpression},
    {"tuple-macro-output", "def probe\n  { {{1}} }\nend\n", AdamasV2::SyntaxNodeKind::TupleLiteral, AdamasV2::SyntaxNodeKind::MacroOutputExpression},
    {"array-case", "def probe(value)\n  [case value\n  when 1\n    2\n  else\n    3\n  end]\nend\n", AdamasV2::SyntaxNodeKind::NonemptyArrayLiteral, AdamasV2::SyntaxNodeKind::Case},
    {"tuple-case", "def probe(value)\n  {case value\n  when 1\n    2\n  else\n    3\n  end}\nend\n", AdamasV2::SyntaxNodeKind::TupleLiteral, AdamasV2::SyntaxNodeKind::Case},
  ]
  fixtures.each do |label, source, literal_kind, child_kind|
    it "accepts #{label} with the represented output-wrapper kind" do
      observed = delimited_expression_literal_child(source, label, literal_kind)
      puts "VALUE #{label} child=#{observed}"
      observed.should eq(child_kind)
    end
  end

  it "accepts begin-expression values and preserves the direct number control" do
    [{"array-begin", "def probe\n  [begin\n    1\n  end]\nend\n", AdamasV2::SyntaxNodeKind::NonemptyArrayLiteral},
     {"tuple-begin", "def probe\n  {begin\n    1\n  end}\nend\n", AdamasV2::SyntaxNodeKind::TupleLiteral}].each do |label, source, literal_kind|
      child = delimited_expression_literal_child(source, label, literal_kind)
      child.in?(AdamasV2::SyntaxNodeKind::Expressions, AdamasV2::SyntaxNodeKind::BeginExpression).should be_true
    end

    delimited_expression_literal_child(
      "def probe\n  {1}\nend\n",
      "tuple-number",
      AdamasV2::SyntaxNodeKind::TupleLiteral
    ).should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
  end

  it "keeps transfers and malformed delimiter structures outside value children" do
    delimited_expression_incomplete("def probe\n  [return]\nend\n", "array-return")
    delimited_expression_incomplete("def probe\n  {return}\nend\n", "tuple-return")
    delimited_expression_incomplete("def probe\n  while true\n    [break]\n  end\nend\n", "array-break")
    delimited_expression_incomplete("def probe\n  while true\n    {next}\n  end\nend\n", "tuple-next")
    delimited_expression_incomplete("def probe\n  [1\nend\n", "array-missing-close")
    delimited_expression_incomplete("def probe\n  {1\nend\n", "tuple-missing-close")
  end
end
