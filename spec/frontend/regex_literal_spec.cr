require "../spec_helper"

private def regex_literal_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("regex-literal", "mem://regex-literal/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def regex_literal_failure_detail(result : AdamasV2::ParseResult) : String
  issue = result.issue
  return result.status.to_s unless issue

  "#{result.status} #{issue.code} #{issue.range.inspect}: #{issue.message}"
end

private def regex_literal_text(source : String, node : AdamasV2::SyntaxNode) : String
  String.new(source.to_slice[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def regex_literal_nodes(result : AdamasV2::ParseResult) : Array(AdamasV2::SyntaxNode)
  result.tree.not_nil!.nodes.select { |node| node.kind.to_s == "RegexLiteral" }
end

private def regex_literal_complete!(source : String, label : String) : AdamasV2::ParseResult
  result = regex_literal_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{regex_literal_failure_detail(result)}"
  result.issue.should be_nil, label
  result.tree.should_not be_nil, label
  result
end

private def regex_literal_expect_no_tree(source : String, label : String) : AdamasV2::ParseResult
  result = regex_literal_parse(source, label)
  result.status.should_not eq(AdamasV2::ParseStatus::Complete), "#{label}: unexpectedly complete"
  result.tree.should be_nil, "#{label}: incomplete source published a tree"
  result.root.should be_nil, "#{label}: incomplete source published a root"
  result.issue.should_not be_nil, "#{label}: incomplete source omitted its issue"
  result
end

private def regex_literal_composition_case(label : String, source : String, expected_count : Int32) : Nil
  result = regex_literal_complete!(source, label)
  regexes = regex_literal_nodes(result)
  regexes.size.should eq(expected_count), label

  if label == "regex-then-division"
    tree = result.tree.not_nil!
    division = tree.nodes.find do |node|
      node.kind.call? && node.name == "/" && node.call_form == AdamasV2::CallForm::Operator
    end.not_nil!
    operands = division.children.map { |child| tree.resolve(child) }
    operands.size.should eq(2)
    operands.first.ref.should eq(regexes.first.ref)
    operands.last.kind.var?.should be_true
    operands.last.name.should eq("right")
  end
end

private def regex_literal_interpolation_open : String
  String.build do |builder|
    builder << '#' << '{'
  end
end

describe "regex literal parsing" do
  it "preserves literal delimiters, pattern text, authored options, and source spans" do
    {
      {"slash-options", "pattern = /a/imx\n", "/a/imx", "imx", ["a"] of String},
      {"slash-duplicate-options", "pattern = /a/ii\n", "/a/ii", "ii", ["a"] of String},
      {"slash-equals-prefix", "pattern = /=x/\n", "/=x/", "", ["=x"] of String},
      {"percent-parens", "pattern = %r(a(b)c)\n", "%r(a(b)c)", "", ["a(b)c"] of String},
      {"percent-brackets", "pattern = %r[a[b]c]\n", "%r[a[b]c]", "", ["a[b]c"] of String},
      {"percent-braces", "pattern = %r{a{b}c}\n", "%r{a{b}c}", "", ["a{b}c"] of String},
      {"percent-escaped-paired-close", "pattern = %r{a\\}b}\n", "%r{a\\}b}", "", ["a\\}b"] of String},
      {"percent-escaped-slash", "pattern = %r{a\\/b}\n", "%r{a\\/b}", "", ["a/b"] of String},
      {"percent-angles", "pattern = %r<a<b>c>\n", "%r<a<b>c>", "", ["a<b>c"] of String},
      {"percent-pipes", "pattern = %r|abc|\n", "%r|abc|", "", ["abc"] of String},
      {"percent-options", "pattern = %r{a}xmi\n", "%r{a}xmi", "xmi", ["a"] of String},
    }.each do |label, source, literal, options, text_values|
      result = regex_literal_complete!(source, label)
      nodes = regex_literal_nodes(result)
      nodes.size.should eq(1), label
      regex = nodes.first
      regex.name.should be_nil, label
      regex.value.should be_nil, label
      regex.name_span.should be_nil, label
      regex.regex_options.should eq(options), label
      regex_literal_text(source, regex).should eq(literal), label

      tree = result.tree.not_nil!
      pieces = regex.children.map { |child| tree.resolve(child) }
      pieces.map(&.kind.to_s).should eq(Array.new(text_values.size, "StringInterpolationText")), label
      pieces.map(&.value.not_nil!).should eq(text_values), label
      pieces.each do |piece|
        regex_literal_text(source, piece).should_not be_empty, label
        piece.span.validate_for!(result.revision)
      end
    end
  end

  it "distinguishes empty regex atoms from division and floor-division operators" do
    root_empty = regex_literal_complete!("//\n", "empty-regex-root")
    root_empty_regexes = regex_literal_nodes(root_empty)
    root_empty_regexes.size.should eq(1)
    root_empty_regexes.first.children.should be_empty

    call_empty_source = "consume(//)\n"
    call_empty = regex_literal_complete!(call_empty_source, "empty-regex-call-argument")
    call_empty_regexes = regex_literal_nodes(call_empty)
    call_empty_regexes.size.should eq(1)
    call_empty_regexes.first.children.should be_empty
    regex_literal_text(call_empty_source, call_empty_regexes.first).should eq("//")

    empty_source = "value = //\n"
    empty = regex_literal_complete!(empty_source, "empty-regex-atom")
    regex = regex_literal_nodes(empty).first
    regex_literal_text(empty_source, regex).should eq("//")
    regex.regex_options.should eq("")
    regex.child_count.should eq(0)

    division = regex_literal_complete!("value = left / right\n", "division")
    regex_literal_nodes(division).should be_empty
    division.tree.not_nil!.nodes.any? { |node| node.kind.call? && node.name == "/" }.should be_true

    floor_division = regex_literal_complete!("value = left // right\n", "floor-division")
    regex_literal_nodes(floor_division).should be_empty
    floor_division.tree.not_nil!.nodes.any? { |node| node.kind.call? && node.name == "//" }.should be_true
  end

  it "keeps a bound identifier's slash as division before a regex RHS" do
    source = "consume = 1\nconsume / /pattern/\n"
    result = regex_literal_complete!(source, "bound-local-division-before-regex")
    tree = result.tree.not_nil!
    regexes = regex_literal_nodes(result)
    regexes.size.should eq(1)
    operator = tree.nodes.find do |node|
      node.kind.call? && node.name == "/" && node.call_form == AdamasV2::CallForm::Operator
    end.not_nil!
    operands = operator.children.map { |child| tree.resolve(child) }
    operands.size.should eq(2)
    operands.first.kind.var?.should be_true
    operands.first.name.should eq("consume")
    operands.last.kind.to_s.should eq("RegexLiteral")
    regex_literal_text(source, operands.last).should eq("/pattern/")

    incomplete = regex_literal_parse("consume = 1\nconsume /pattern/\n", "bound-local-unclosed-division")
    incomplete.status.should_not eq(AdamasV2::ParseStatus::Complete)
    incomplete.tree.should be_nil
    incomplete.root.should be_nil
  end

  it "uses regex text decoding while retaining authored byte spans" do
    source = "pattern = /a\\/b\\ c\\d/\n"
    result = regex_literal_complete!(source, "escaped-delimiters")
    regex = regex_literal_nodes(result).first
    regex_literal_text(source, regex).should eq("/a\\/b\\ c\\d/")
    tree = result.tree.not_nil!
    pieces = regex.children.map { |child| tree.resolve(child) }
    pieces.map(&.kind.to_s).should eq(["StringInterpolationText"])
    pieces.first.value.should eq("a/b c\\d")
    regex_literal_text(source, pieces.first).should eq("a\\/b\\ c\\d")
  end

  it "keeps prefix not authenticated after and inside regex literals" do
    after_source = "pattern = /x/\n!ready\n"
    after = regex_literal_complete!(after_source, "not-after-regex")
    after_tree = after.tree.not_nil!
    after_not = after_tree.nodes.find(&.kind.not?).not_nil!
    after_not.span.start_byte.should eq(after_source.index("!ready").not_nil!.to_i64)
    after_tree.resolve(after_not.children.first).name.should eq("ready")

    direct = regex_literal_complete!("!/x/\n", "not-regex-operand")
    direct_tree = direct.tree.not_nil!
    direct_not = direct_tree.nodes.find(&.kind.not?).not_nil!
    direct_operand = direct_tree.resolve(direct_not.children.first)
    direct_operand.kind.to_s.should eq("RegexLiteral")

    interpolation_open = regex_literal_interpolation_open
    nested_source = "pattern = /" + interpolation_open + "!ready}/\n"
    nested = regex_literal_complete!(nested_source, "not-in-regex-interpolation")
    nested_tree = nested.tree.not_nil!
    nested_not = nested_tree.nodes.find(&.kind.not?).not_nil!
    nested_not.span.start_byte.should eq(nested_source.index("!ready").not_nil!.to_i64)
    nested_tree.resolve(nested_not.children.first).name.should eq("ready")

    decoy = regex_literal_complete!("pattern = /!ready/\n", "regex-bang-text-decoy")
    decoy.tree.not_nil!.nodes.none?(&.kind.not?).should be_true
  end

  it "does not promote regex-shaped bytes in comments, ordinary strings, or macro template text" do
    {
      {"comment", "# /a/i\nvalue = 1\n"},
      {"ordinary-string", "value = \"/a/i\"\n"},
      {"raw-macro-template", "macro probe\n  text = /a/i\nend\n"},
    }.each do |label, source|
      result = regex_literal_complete!(source, "decoy-#{label}")
      regex_literal_nodes(result).should be_empty, label
    end
  end

  it "admits a root expression" do
    regex_literal_composition_case("root-expression", "/root/\n", 1)
  end

  it "admits an assignment value" do
    regex_literal_composition_case("assignment", "pattern = /assignment/\n", 1)
  end

  it "admits a parenthesized call argument" do
    regex_literal_composition_case("parenthesized-call-argument", "pattern = match(/argument/)\n", 1)
  end

  it "admits a command-call argument" do
    regex_literal_composition_case("command-call-argument", "pattern = match /command/\n", 1)
  end

  it "admits a receiver command-call argument" do
    regex_literal_composition_case("receiver command-call argument", "account.amount /bar/\n", 1)
  end

  it "admits a percent command-call argument" do
    regex_literal_composition_case("percent-command-call-argument", "pattern = match %r{command}i\n", 1)
  end

  it "admits array elements" do
    regex_literal_composition_case("array-elements", "patterns = [/array/, %r{percent}]\n", 2)
  end

  it "keeps typed-array delimiter indexing across regex frames" do
    interpolation_open = regex_literal_interpolation_open
    {
      {"slash-before-typed-array", "pattern = /x/\nvalues = [] of String\n", "[] of String"},
      {"percent-before-typed-array", "pattern = %r[x]\nvalues = [] of String\n", "[] of String"},
      {"typed-array-before-slash", "values = [] of String\npattern = /x/\n", "[] of String"},
      {"typed-array-in-regex-interpolation", "pattern = /pre" + interpolation_open + "[] of String}post/\n", "[] of String"},
    }.each do |label, source, array_source|
      result = regex_literal_complete!(source, label)
      tree = result.tree.not_nil!
      regex_literal_nodes(result).size.should eq(1), label
      arrays = tree.nodes.select { |node| node.kind.to_s == "ArrayLiteral" }
      arrays.size.should eq(1), label
      regex_literal_text(source, arrays.first).should eq(array_source), label
    end
  end

  it "admits tuple elements" do
    regex_literal_composition_case("tuple-elements", "patterns = {/tuple/, %r[percent]}\n", 2)
  end

  it "admits a bare method body" do
    regex_literal_composition_case("bare-method-body", "def pattern\n  /method-body/\nend\n", 1)
  end

  it "admits if and else branch bodies" do
    regex_literal_composition_case("if-else-branch-bodies", "if true\n  /then/\nelse\n  /else/\nend\n", 2)
  end

  it "admits a while body" do
    regex_literal_composition_case("while-body", "while true\n  /while-body/\nend\n", 1)
  end

  it "admits a call-block body" do
    regex_literal_composition_case("call-block-body", "consume do\n  /block-body/\nend\n", 1)
  end

  it "admits a return value" do
    regex_literal_composition_case("return-value", "def pattern\n  return /return/\nend\n", 1)
  end

  it "admits a yield value" do
    regex_literal_composition_case("yield-value", "def pattern\n  yield /yield/\nend\n", 1)
  end

  it "admits a macro output expression" do
    regex_literal_composition_case("macro-output", "{{ /macro/ }}\n", 1)
  end

  it "admits a macro control expression" do
    regex_literal_composition_case("macro-control", "{% /macro/ %}\n", 1)
  end

  it "keeps division after a regex literal" do
    regex_literal_composition_case("regex-then-division", "right = 2\nvalue = /left/ / right\n", 1)
  end

  it "keeps marker-shaped regex text opaque in a template-for iterable" do
    source = "macro probe\n  {% for item in [/text{{ decoy }}/] %}{{ item }}{% end %}\nend\n"
    result = regex_literal_complete!(source, "template-for-regex-marker-text")
    tree = result.tree.not_nil!

    regexes = regex_literal_nodes(result)
    regexes.size.should eq(1)
    regex = regexes.first
    regex_literal_text(source, regex).should eq("/text{{ decoy }}/")
    regex.children.map { |child| tree.resolve(child).kind.to_s }
      .should eq(["StringInterpolationText"])
    tree.resolve(regex.children.first).value.should eq("text{{ decoy }}")

    template_for = tree.nodes.find { |node| node.kind.to_s == "MacroTemplateFor" }.not_nil!
    template_for.children.size.should eq(3)
    iterable = tree.resolve(template_for.children[1])
    iterable.kind.to_s.should eq("NonemptyArrayLiteral")
    iterable.children.should eq([regex.ref])
    body = tree.resolve(template_for.children[2])
    body.kind.to_s.should eq("MacroTemplateBody")
    outputs = tree.nodes.select { |node| node.kind.to_s == "MacroTemplateOutput" }
    outputs.size.should eq(1)
    body.children.should contain(outputs.first.ref)
    outputs.first.children.size.should eq(1)
    output_expression = tree.resolve(outputs.first.children.first)
    output_expression.kind.var?.should be_true
    output_expression.name.should eq("item")
  end

  it "keeps suffixed methods and super command calls out of local-binding lookup" do
    {
      {"match?", "match? /command/\n"},
      {"match!", "match! /command/\n"},
      {"super", "def probe\n  super /command/\nend\n"},
    }.each do |name, source|
      result = regex_literal_complete!(source, "command-head-#{name}")
      tree = result.tree.not_nil!
      call = tree.nodes.find do |node|
        node.kind.call? && node.call_form == AdamasV2::CallForm::ImplicitArguments && node.name == name
      end.not_nil!
      call.children.size.should eq(1)
      tree.resolve(call.children.first).kind.to_s.should eq("RegexLiteral")
    end
  end

  it "preserves interpolation order and parses nested division and regex expressions" do
    interpolation_open = regex_literal_interpolation_open
    source = "pattern = /pre" + interpolation_open + "left / right}post/i\n"
    result = regex_literal_complete!(source, "division-in-regex-interpolation")
    regex = regex_literal_nodes(result).first
    regex.regex_options.should eq("i")
    regex_literal_text(source, regex).should eq("/pre#{interpolation_open}left / right}post/i")

    tree = result.tree.not_nil!
    pieces = regex.children.map { |child| tree.resolve(child) }
    pieces.map(&.kind.to_s).should eq([
      "StringInterpolationText",
      "StringInterpolationExpression",
      "StringInterpolationText",
    ])
    pieces[0].value.should eq("pre")
    pieces[2].value.should eq("post")
    interpolation = tree.resolve(pieces[1].children.first)
    interpolation.kind.call?.should be_true
    interpolation.name.should eq("/")

    nested_source = "pattern = /pre" + interpolation_open + "/inner/x}post/m\n"
    nested = regex_literal_complete!(nested_source, "nested-regex-interpolation")
    regexes = regex_literal_nodes(nested).sort_by(&.span.start_byte)
    regexes.size.should eq(2)
    regexes[0].regex_options.should eq("m")
    regexes[1].regex_options.should eq("x")
    regex_literal_text(nested_source, regexes[0]).should eq("/pre#{interpolation_open}/inner/x}post/m")
    regex_literal_text(nested_source, regexes[1]).should eq("/inner/x")

    percent_source = "pattern = %r{pre" + interpolation_open + "%r[inner]x}post}m\n"
    percent = regex_literal_complete!(percent_source, "nested-percent-regex-interpolation")
    percent_regexes = regex_literal_nodes(percent).sort_by(&.span.start_byte)
    percent_regexes.size.should eq(2)
    percent_regexes[0].regex_options.should eq("m")
    percent_regexes[1].regex_options.should eq("x")
    regex_literal_text(percent_source, percent_regexes[0]).should eq(
      "%r{pre#{interpolation_open}%r[inner]x}post}m"
    )
    regex_literal_text(percent_source, percent_regexes[1]).should eq("%r[inner]x")
  end

  it "uses the enclosing local binding inside a pattern interpolation" do
    interpolation_open = regex_literal_interpolation_open
    source = "captured = 1\npattern = /pre" + interpolation_open + "captured}post/\n"
    result = regex_literal_complete!(source, "captured-local-interpolation")
    regex = regex_literal_nodes(result).first
    tree = result.tree.not_nil!
    expression_piece = regex.children.map { |child| tree.resolve(child) }.find do |piece|
      piece.kind.to_s == "StringInterpolationExpression"
    end.not_nil!
    expression = tree.resolve(expression_piece.children.first)
    expression.kind.var?.should be_true
    expression.name.should eq("captured")
  end

  it "rejects an unterminated delimiter and unknown option without publishing a tree" do
    escaped_nul = String.build do |builder|
      builder << "pattern = /a\\"
      builder << '\0'
      builder << "b/\n"
    end
    {
      {"unterminated-slash", "pattern = /unterminated\n"},
      {"unknown-lowercase-option", "pattern = /a/q\n"},
      {"unknown-uppercase-option", "pattern = /a/I\n"},
      {"unterminated-percent-pair", "pattern = %r{unterminated\n"},
      {"escaped-nul-sentinel", escaped_nul},
      {"regex-is-not-a-type-root", "def pattern(value : /a/)\nend\n"},
    }.each do |label, source|
      regex_literal_expect_no_tree(source, label)
    end
  end
end
