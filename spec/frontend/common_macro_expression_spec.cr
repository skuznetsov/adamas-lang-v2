require "../spec_helper"

private def common_macro_expression_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-macro-expression", "mem://common-macro-expression/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def common_macro_expression_text(
  revision : AdamasV2::SourceRevision,
  node : AdamasV2::SyntaxNode,
) : String
  node.span.validate_for!(revision)
  String.new(revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def common_macro_expression_complete(source : String, label : String) : AdamasV2::ParseResult
  result = common_macro_expression_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message} at #{issue.range.inspect}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil, label
  result.tree.should_not be_nil, label
  result
end

private def common_macro_expression_rejected(source : String, label : String) : Nil
  result = common_macro_expression_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Rejected), "#{label}: #{result.issue.try(&.message)}"
  result.tree.should be_nil, label
  result.issue.should_not be_nil, label
end

private def common_macro_expression_unsupported(source : String, label : String) : Nil
  result = common_macro_expression_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{label}: #{result.issue.try(&.message)}"
  result.tree.should be_nil, label
  result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax), label
end

private def common_macro_expression_tree_free(source : String, label : String) : Nil
  result = common_macro_expression_parse(source, label)
  result.status.should_not eq(AdamasV2::ParseStatus::Complete), label
  result.tree.should be_nil, label
  result.issue.should_not be_nil, label
end

private def common_macro_expression_node(
  tree : AdamasV2::SyntaxTree,
  expected_kind : String,
) : AdamasV2::SyntaxNode
  other_kind = expected_kind == "MacroExpression" ? "MacroOutputExpression" : "MacroExpression"
  matches = tree.nodes.select { |node| node.kind.to_s == expected_kind }
  matches.size.should eq(1), "expected exactly one #{expected_kind}"
  tree.nodes.count { |node| node.kind.to_s == other_kind }.should eq(0), "unexpected #{other_kind}"
  matches.first
end

private def common_macro_expression_sibling(
  result : AdamasV2::ParseResult,
  macro_node : AdamasV2::SyntaxNode,
  spelling : String,
) : AdamasV2::SyntaxNode
  tree = result.tree.not_nil!
  root = tree.resolve(tree.root)
  root.kind.to_s.should eq("Expressions")
  root.children.size.should eq(2)
  first = tree.resolve(root.children.first)
  first.ref.should eq(macro_node.ref)
  sibling = tree.resolve(root.children.last)
  common_macro_expression_text(result.revision, sibling).should eq(spelling)
  sibling
end

describe "macro expressions in the common parser" do
  it "keeps macro-body names as bindings and ordinary unbound siblings as calls" do
    {
      {"{% x %}\nx\n", "control-name", "{% x %}", "x", "Call", "MacroExpression"},
      {"{{ x }}\nx\n", "output-name", "{{ x }}", "x", "Call", "MacroOutputExpression"},
    }.each do |row|
      source, label, macro_source, body_source, sibling_kind, macro_kind = row
      result = common_macro_expression_complete(source, label)
      tree = result.tree.not_nil!
      macro_node = common_macro_expression_node(tree, macro_kind)
      common_macro_expression_text(result.revision, macro_node).should eq(macro_source)
      macro_node.span.start_byte.should eq(0_i64)
      macro_node.span.end_byte.should eq(macro_source.bytesize.to_i64)
      macro_node.children.size.should eq(1)
      body = tree.resolve(macro_node.children.first)
      body.kind.to_s.should eq("Var")
      body.name.should eq("x")
      common_macro_expression_text(result.revision, body).should eq(body_source)
      body.span.start_byte.should eq(3_i64)
      body.span.end_byte.should eq(4_i64)

      sibling = common_macro_expression_sibling(result, macro_node, "x")
      sibling.kind.to_s.should eq(sibling_kind)
      sibling.name.should eq("x")
    end
  end

  it "publishes macro assignments to later root and method expressions" do
    {
      {"{% x = 1 %}\nx\n", "control-assignment", "{% x = 1 %}", "MacroExpression"},
      {"{{ x = 1 }}\nx\n", "output-assignment", "{{ x = 1 }}", "MacroOutputExpression"},
      {"def run\n  {% x = 1 %}\n  x\nend\n", "method-control-assignment", "{% x = 1 %}", "MacroExpression"},
    }.each do |row|
      source, label, macro_source, macro_kind = row
      result = common_macro_expression_complete(source, label)
      tree = result.tree.not_nil!
      macro_node = common_macro_expression_node(tree, macro_kind)
      common_macro_expression_text(result.revision, macro_node).should eq(macro_source)
      macro_node.children.size.should eq(1)
      assignment = tree.resolve(macro_node.children.first)
      assignment.kind.to_s.should eq("Assign")
      assignment.children.size.should eq(2)
      target = tree.resolve(assignment.children.first)
      target.kind.to_s.should eq("Var")
      target.name.should eq("x")
      tree.resolve(assignment.children.last).kind.to_s.should eq("NumberLiteral")

      later_x = tree.nodes.find do |node|
        node.kind.to_s == "Var" && node.name == "x" && node.span.start_byte > macro_node.span.end_byte &&
          common_macro_expression_text(result.revision, node) == "x"
      end
      later_x.should_not be_nil, label
    end
  end

  it "publishes begin-body assignments to later root and method expressions" do
    {
      {"{% begin %}{% x = 1 %}{{ x }}{% end %}\nx\n", "root-begin-scope"},
      {"def probe\n{% begin %}{% x = 1 %}{{ x }}{% end %}\nx\nend\n", "method-begin-scope"},
    }.each do |row|
      source, label = row
      result = common_macro_expression_complete(source, label)
      tree = result.tree.not_nil!
      begin_node = tree.nodes.find { |node| node.kind.to_s == "MacroTemplateBegin" }
      begin_node.should_not be_nil, label
      begin_node = begin_node.not_nil!
      begin_node.children.size.should eq(1), label
      body = tree.resolve(begin_node.children.first)
      body.kind.to_s.should eq("MacroTemplateBody"), label

      body_nodes = tree.nodes.select do |node|
        body.span.start_byte <= node.span.start_byte && node.span.end_byte <= body.span.end_byte
      end
      assignment = body_nodes.find { |node| node.kind.to_s == "Assign" }
      assignment.should_not be_nil, label
      common_macro_expression_text(result.revision, assignment.not_nil!).should eq("x = 1"), label
      output = body_nodes.find { |node| node.kind.to_s == "MacroTemplateOutput" }
      output.should_not be_nil, label
      common_macro_expression_text(result.revision, output.not_nil!).should eq("{{ x }}"), label

      sibling_start = source.rindex("\nx\n").not_nil!.to_i64 + 1_i64
      sibling = tree.nodes.find do |node|
        node.kind.to_s == "Var" && node.name == "x" && node.span.start_byte == sibling_start
      end
      sibling.should_not be_nil, label
      sibling.not_nil!.span.end_byte.should eq(sibling_start + 1_i64), label
    end
  end

  it "keeps control-body sequences and empty bodies explicit while rejecting invalid output bodies" do
    sequence_source = "{% x = 1\nx %}\nx\n"
    sequence_result = common_macro_expression_complete(sequence_source, "control-sequence")
    sequence_tree = sequence_result.tree.not_nil!
    sequence_macro = common_macro_expression_node(sequence_tree, "MacroExpression")
    sequence_macro.children.size.should eq(1)
    body = sequence_tree.resolve(sequence_macro.children.first)
    body.kind.to_s.should eq("Expressions")
    body.children.size.should eq(2)
    sequence_tree.resolve(body.children.first).kind.to_s.should eq("Assign")
    sequence_tree.resolve(body.children.last).kind.to_s.should eq("Var")
    common_macro_expression_sibling(sequence_result, sequence_macro, "x").kind.to_s.should eq("Var")

    empty_result = common_macro_expression_complete("{% %}", "empty-control-body")
    empty_macro = common_macro_expression_node(empty_result.tree.not_nil!, "MacroExpression")
    empty_macro.children.size.should eq(1)
    empty_result.tree.not_nil!.resolve(empty_macro.children.first).kind.to_s.should eq("Nop")

    common_macro_expression_rejected("{{ }}", "empty-output-body")
    common_macro_expression_rejected("{{ x = 1; x }}", "output-semicolon-sequence")
    common_macro_expression_rejected("{{ {{ x }} }}", "nested-output-macro")
  end

  it "consumes a trailing control separator but rejects leading and output separators" do
    source = "{% x; %}\nx\n"
    result = common_macro_expression_complete(source, "control-trailing-semicolon")
    tree = result.tree.not_nil!
    macro_node = common_macro_expression_node(tree, "MacroExpression")
    common_macro_expression_text(result.revision, macro_node).should eq("{% x; %}")
    macro_node.span.start_byte.should eq(0_i64)
    macro_node.span.end_byte.should eq(8_i64)
    macro_node.children.size.should eq(1)
    body = tree.resolve(macro_node.children.first)
    body.kind.to_s.should eq("Var")
    body.name.should eq("x")
    body.span.start_byte.should eq(3_i64)
    body.span.end_byte.should eq(4_i64)

    sibling = common_macro_expression_sibling(result, macro_node, "x")
    sibling.kind.to_s.should eq("Call")
    sibling.name.should eq("x")
    sibling.children.should be_empty
    sibling.span.start_byte.should eq(9_i64)
    sibling.span.end_byte.should eq(10_i64)

    common_macro_expression_rejected("{% ; x %}", "control-leading-semicolon")
    common_macro_expression_rejected("{{ x; }}", "output-trailing-semicolon")
  end

  it "uses source-owned closers without mistaking quoted or commented markers for delimiters" do
    quoted_source = "{{ \"quoted }} close\" }}\n2\n"
    quoted_result = common_macro_expression_complete(quoted_source, "quoted-output-close")
    quoted_tree = quoted_result.tree.not_nil!
    quoted_macro = common_macro_expression_node(quoted_tree, "MacroOutputExpression")
    common_macro_expression_text(quoted_result.revision, quoted_macro).should eq("{{ \"quoted }} close\" }}")
    quoted_macro.children.size.should eq(1)
    quoted_tree.resolve(quoted_macro.children.first).kind.to_s.should eq("StringLiteral")
    number = common_macro_expression_sibling(quoted_result, quoted_macro, "2")
    number.kind.to_s.should eq("NumberLiteral")

    comment_source = "{% x # comment contains %}\n%}\n"
    comment_result = common_macro_expression_complete(comment_source, "comment-percent-close")
    comment_macro = common_macro_expression_node(comment_result.tree.not_nil!, "MacroExpression")
    common_macro_expression_text(comment_result.revision, comment_macro).should eq("{% x # comment contains %}\n%}")
    comment_macro.children.size.should eq(1)
    comment_result.tree.not_nil!.resolve(comment_macro.children.first).kind.to_s.should eq("Var")
  end

  it "preserves adjacent hash and tuple closers and a following expression" do
    source = "{{ {1 => {2, 3}} }}\n4\n"
    result = common_macro_expression_complete(source, "hash-tuple-adjacent-closes")
    tree = result.tree.not_nil!
    macro_node = common_macro_expression_node(tree, "MacroOutputExpression")
    common_macro_expression_text(result.revision, macro_node).should eq("{{ {1 => {2, 3}} }}")
    macro_node.children.size.should eq(1)
    hash = tree.resolve(macro_node.children.first)
    hash.kind.to_s.should contain("HashLiteral")
    tuple = tree.nodes.find do |node|
      node.kind.to_s == "TupleLiteral" && common_macro_expression_text(result.revision, node) == "{2, 3}"
    end
    tuple.should_not be_nil
    sibling = common_macro_expression_sibling(result, macro_node, "4")
    sibling.kind.to_s.should eq("NumberLiteral")
  end

  it "composes both macro forms inside ordinary string interpolation" do
    {
      {"\"\#{ {{ x }} }\"\ny\n", "output-macro-in-host-interpolation", "MacroOutputExpression", "{{ x }}"},
      {"\"\#{ {% x %} }\"\ny\n", "control-macro-in-host-interpolation", "MacroExpression", "{% x %}"},
    }.each do |row|
      source, label, expected_macro_kind, expected_macro_source = row
      result = common_macro_expression_complete(source, label)
      tree = result.tree.not_nil!
      root = tree.resolve(tree.root)
      root.kind.to_s.should eq("Expressions")
      root.children.size.should eq(2)

      host_string = tree.resolve(root.children.first)
      host_string.kind.to_s.should eq("InterpolatedString")
      host_string.span.start_byte.should eq(0_i64)
      host_string.span.end_byte.should eq(14_i64)
      host_string.children.size.should eq(1)

      interpolation = tree.resolve(host_string.children.first)
      interpolation.kind.to_s.should eq("StringInterpolationExpression")
      expected_interpolation = "\#{ " + expected_macro_source + " }"
      common_macro_expression_text(result.revision, interpolation).should eq(expected_interpolation)
      interpolation.children.size.should eq(1)
      macro_node = tree.resolve(interpolation.children.first)
      macro_node.kind.to_s.should eq(expected_macro_kind)
      common_macro_expression_node(tree, expected_macro_kind).ref.should eq(macro_node.ref)
      common_macro_expression_text(result.revision, macro_node).should eq(expected_macro_source)
      macro_node.span.start_byte.should eq(4_i64)
      macro_node.span.end_byte.should eq(11_i64)
      macro_node.children.size.should eq(1)
      macro_body = tree.resolve(macro_node.children.first)
      macro_body.kind.to_s.should eq("Var")
      macro_body.name.should eq("x")
      macro_body.span.start_byte.should eq(7_i64)
      macro_body.span.end_byte.should eq(8_i64)

      sibling = tree.resolve(root.children.last)
      sibling.kind.to_s.should eq("Call")
      sibling.name.should eq("y")
      common_macro_expression_text(result.revision, sibling).should eq("y")
      sibling.span.start_byte.should eq(15_i64)
      sibling.span.end_byte.should eq(16_i64)
    end
  end

  it "keeps an empty comment-only control macro inside ordinary interpolation" do
    macro_source = "{%\n# empty control body\n%}"
    source = "\"\#{" + " " + macro_source + " }\"\ny\n"
    result = common_macro_expression_complete(source, "empty-control-macro-in-interpolation")
    tree = result.tree.not_nil!

    root = tree.resolve(tree.root)
    root.kind.to_s.should eq("Expressions")
    root.children.size.should eq(2)
    host_string = tree.resolve(root.children.first)
    host_string.kind.to_s.should eq("InterpolatedString")
    host_string.children.size.should eq(1)
    interpolation = tree.resolve(host_string.children.first)
    interpolation.kind.to_s.should eq("StringInterpolationExpression")
    common_macro_expression_text(result.revision, interpolation).should eq(
      "\#{" + " " + macro_source + " }"
    )
    interpolation.children.size.should eq(1)

    macro_node = tree.resolve(interpolation.children.first)
    macro_node.kind.to_s.should eq("MacroExpression")
    common_macro_expression_node(tree, "MacroExpression").ref.should eq(macro_node.ref)
    common_macro_expression_text(result.revision, macro_node).should eq(macro_source)
    macro_node.span.start_byte.should eq(source.byte_index(macro_source).not_nil!.to_i64)
    macro_node.span.end_byte.should eq(macro_node.span.start_byte + macro_source.bytesize.to_i64)
    macro_node.children.size.should eq(1)
    empty_body = tree.resolve(macro_node.children.first)
    empty_body.kind.to_s.should eq("Nop")
    empty_body.span.start_byte.should eq(empty_body.span.end_byte)

    sibling = tree.resolve(root.children.last)
    sibling.kind.to_s.should eq("Call")
    sibling.name.should eq("y")
    common_macro_expression_text(result.revision, sibling).should eq("y")
  end

  it "preserves a literal closing brace beside an interpolation close" do
    source = "{{ \"\#{x}}\" }}\n"
    result = common_macro_expression_complete(source, "adjacent-interpolation-and-literal-brace")
    tree = result.tree.not_nil!
    macro_node = common_macro_expression_node(tree, "MacroOutputExpression")
    common_macro_expression_text(result.revision, macro_node).should eq("{{ \"\#{x}}\" }}")
    macro_node.span.start_byte.should eq(0_i64)
    macro_node.span.end_byte.should eq(13_i64)
    macro_node.children.size.should eq(1)

    string = tree.resolve(macro_node.children.first)
    string.kind.to_s.should eq("InterpolatedString")
    expression = tree.nodes.find do |node|
      node.kind.to_s == "StringInterpolationExpression" &&
        node.span.start_byte == 4_i64 && node.span.end_byte == 8_i64
    end
    expression.should_not be_nil
    expression_node = expression.not_nil!
    common_macro_expression_text(result.revision, expression_node).should eq("\#{x}")
    expression_node.children.size.should eq(1)
    variable = tree.resolve(expression_node.children.first)
    variable.kind.to_s.should eq("Var")
    variable.name.should eq("x")
    variable.span.start_byte.should eq(6_i64)
    variable.span.end_byte.should eq(7_i64)

    literal_brace = tree.nodes.find do |node|
      node.kind.to_s == "StringInterpolationText" && node.value == "}"
    end
    literal_brace.should_not be_nil
    literal_brace_node = literal_brace.not_nil!
    common_macro_expression_text(result.revision, literal_brace_node).should eq("}")
    literal_brace_node.span.start_byte.should eq(8_i64)
    literal_brace_node.span.end_byte.should eq(9_i64)
  end

  it "composes nested hash and tuple delimiters inside a macro string interpolation" do
    source = "{{ \"\#{ {1 => {2, 3}} }\" }}\n4\n"
    result = common_macro_expression_complete(source, "macro-interpolation-hash-tuple")
    tree = result.tree.not_nil!
    macro_node = common_macro_expression_node(tree, "MacroOutputExpression")
    common_macro_expression_text(result.revision, macro_node).should eq("{{ \"\#{ {1 => {2, 3}} }\" }}")
    macro_node.span.start_byte.should eq(0_i64)
    macro_node.span.end_byte.should eq(26_i64)
    macro_node.children.size.should eq(1)

    string = tree.resolve(macro_node.children.first)
    string.kind.to_s.should eq("InterpolatedString")
    interpolation = tree.nodes.find(&.kind.string_interpolation_expression?).not_nil!
    interpolation.children.size.should eq(1)
    hash = tree.resolve(interpolation.children.first)
    hash.kind.to_s.should contain("HashLiteral")
    common_macro_expression_text(result.revision, hash).should eq("{1 => {2, 3}}")
    hash.span.start_byte.should eq(7_i64)
    hash.span.end_byte.should eq(20_i64)

    tuple = tree.nodes.find do |node|
      node.kind.to_s == "TupleLiteral" && node.span.start_byte == 13_i64 && node.span.end_byte == 19_i64
    end
    tuple.should_not be_nil
    common_macro_expression_text(result.revision, tuple.not_nil!).should eq("{2, 3}")
    sibling = common_macro_expression_sibling(result, macro_node, "4")
    sibling.kind.to_s.should eq("NumberLiteral")
  end

  it "keeps a quoted macro marker literal in a method body before the next statement" do
    source = "class MutexWitness\n  def dup\n    {% raise \"Can't dup {{@type}}\" %}\n    1\n  end\nend\n"
    result = common_macro_expression_complete(source, "mutex-raise-type-method")
    tree = result.tree.not_nil!
    macro_node = common_macro_expression_node(tree, "MacroExpression")
    common_macro_expression_text(result.revision, macro_node).should eq("{% raise \"Can't dup {{@type}}\" %}")
    macro_node.children.size.should eq(1)
    raise_call = tree.resolve(macro_node.children.first)
    raise_call.kind.to_s.should eq("Call")
    raise_call.name.should eq("raise")
    raise_call.children.size.should eq(1)
    message = tree.resolve(raise_call.children.first)
    message.kind.to_s.should eq("StringLiteral")
    common_macro_expression_text(result.revision, message).should eq("\"Can't dup {{@type}}\"")

    method_body = tree.nodes.find do |node|
      node.kind.to_s == "Expressions" && node.children.size == 2 &&
        tree.resolve(node.children.first).ref == macro_node.ref
    end
    method_body.should_not be_nil
    following = tree.resolve(method_body.not_nil!.children.last)
    following.kind.to_s.should eq("NumberLiteral")
    common_macro_expression_text(result.revision, following).should eq("1")
  end

  it "preserves interpolation bindings and classifies nil? as a macro-body name" do
    interpolation_source = "{{ \"\#{x}\" }}\ny\n"
    interpolation_result = common_macro_expression_complete(interpolation_source, "interpolated-name")
    interpolation_tree = interpolation_result.tree.not_nil!
    interpolation_macro = common_macro_expression_node(interpolation_tree, "MacroOutputExpression")
    interpolation_macro.children.size.should eq(1)
    interpolation_tree.resolve(interpolation_macro.children.first).kind.to_s.should eq("InterpolatedString")
    interpolation_x = interpolation_tree.nodes.find { |node| node.kind.to_s == "Var" && node.name == "x" }
    interpolation_x.should_not be_nil
    common_macro_expression_text(interpolation_result.revision, interpolation_x.not_nil!).should eq("x")
    common_macro_expression_sibling(interpolation_result, interpolation_macro, "y").kind.to_s.should eq("Call")

    nil_result = common_macro_expression_complete("{{ nil? }}\n", "nil-question-name")
    nil_tree = nil_result.tree.not_nil!
    nil_macro = common_macro_expression_node(nil_tree, "MacroOutputExpression")
    nil_macro.children.size.should eq(1)
    nil_body = nil_tree.resolve(nil_macro.children.first)
    nil_body.kind.to_s.should eq("Var")
    nil_body.name.should eq("nil?")
    common_macro_expression_text(nil_result.revision, nil_body).should eq("nil?")
  end

  it "propagates macro name classification through an ordinary output If body" do
    source = "{{ if true\n x\n end }}\nx\n"
    result = common_macro_expression_complete(source, "output-if-macro-name-context")
    tree = result.tree.not_nil!
    macro_node = common_macro_expression_node(tree, "MacroOutputExpression")
    common_macro_expression_text(result.revision, macro_node).should eq("{{ if true\n x\n end }}")
    macro_node.span.start_byte.should eq(0_i64)
    macro_node.span.end_byte.should eq(21_i64)
    macro_node.children.size.should eq(1)

    conditional = tree.resolve(macro_node.children.first)
    conditional.kind.to_s.should eq("If")
    conditional.span.start_byte.should eq(3_i64)
    conditional.span.end_byte.should eq(18_i64)
    conditional.children.size.should eq(3)
    tree.resolve(conditional.children[0]).kind.to_s.should eq("BoolLiteral")
    body_name = tree.resolve(conditional.children[1])
    body_name.kind.to_s.should eq("Var")
    body_name.name.should eq("x")
    common_macro_expression_text(result.revision, body_name).should eq("x")
    body_name.span.start_byte.should eq(12_i64)
    body_name.span.end_byte.should eq(13_i64)

    sibling = common_macro_expression_sibling(result, macro_node, "x")
    sibling.kind.to_s.should eq("Call")
    sibling.name.should eq("x")
    sibling.children.should be_empty
    sibling.span.start_byte.should eq(22_i64)
    sibling.span.end_byte.should eq(23_i64)
  end

  it "preserves macro names through admitted condition, loop, and when slots" do
    conditional_source = "def run\n {{ if ready\n value\n end }}\n ready\nend\n"
    conditional_result = common_macro_expression_complete(conditional_source, "method-output-if-condition-name")
    conditional_tree = conditional_result.tree.not_nil!
    conditional_macro = common_macro_expression_node(conditional_tree, "MacroOutputExpression")
    conditional = conditional_tree.resolve(conditional_macro.children.first)
    conditional.kind.to_s.should eq("If")
    condition_name = conditional_tree.resolve(conditional.children[0])
    condition_name.kind.to_s.should eq("Var")
    condition_name.name.should eq("ready")
    body_name = conditional_tree.resolve(conditional.children[1])
    body_name.kind.to_s.should eq("Var")
    body_name.name.should eq("value")
    later_ready = conditional_tree.nodes.find do |node|
      node.kind.to_s == "Call" && node.name == "ready" && node.span.start_byte > conditional_macro.span.end_byte
    end
    later_ready.should_not be_nil

    loop_source = "{{ while ready\n value\n end }}\nready\n"
    loop_result = common_macro_expression_complete(loop_source, "output-while-condition-name")
    loop_tree = loop_result.tree.not_nil!
    loop_macro = common_macro_expression_node(loop_tree, "MacroOutputExpression")
    loop_node = loop_tree.resolve(loop_macro.children.first)
    loop_node.kind.to_s.should eq("While")
    loop_node.children.size.should eq(2)
    loop_condition = loop_tree.resolve(loop_node.children[0])
    loop_condition.kind.to_s.should eq("Var")
    loop_condition.name.should eq("ready")
    loop_body = loop_tree.resolve(loop_node.children[1])
    loop_body.kind.to_s.should eq("Var")
    loop_body.name.should eq("value")
    common_macro_expression_sibling(loop_result, loop_macro, "ready").kind.to_s.should eq("Call")

    case_source = "def run\n {{ case subject\n when selected\n value\n end }}\n subject\nend\n"
    case_result = common_macro_expression_complete(case_source, "method-output-case-when-name")
    case_tree = case_result.tree.not_nil!
    case_macro = common_macro_expression_node(case_tree, "MacroOutputExpression")
    case_node = case_tree.resolve(case_macro.children.first)
    case_node.kind.to_s.should eq("Case")
    case_node.children.size.should eq(2)
    subject_name = case_tree.resolve(case_node.children[0])
    subject_name.kind.to_s.should eq("Var")
    subject_name.name.should eq("subject")
    arm = case_tree.resolve(case_node.children[1])
    arm.kind.to_s.should eq("WhenArm")
    header = case_tree.resolve(arm.children[0])
    header.kind.to_s.should eq("WhenHeader")
    when_name = case_tree.resolve(header.children.first)
    when_name.kind.to_s.should eq("Var")
    when_name.name.should eq("selected")
    body = case_tree.resolve(arm.children[1])
    body.kind.to_s.should eq("WhenBody")
    body_name = case_tree.resolve(body.children.first)
    body_name.kind.to_s.should eq("Var")
    body_name.name.should eq("value")
    later_subject = case_tree.nodes.find do |node|
      node.kind.to_s == "Call" && node.name == "subject" && node.span.start_byte > case_macro.span.end_byte
    end
    later_subject.should_not be_nil
  end

  it "admits an ordinary prefix-if condition while keeping other macro and loop owners guarded" do
    method_prefix_if_source = <<-CR
          class MacroIfConditionAuthority
            def run
              if (predicate() do
                condition_value
              end)
                branch_value
              end
            end
          end
          CR
    method_prefix_while_source = <<-CR
          class MacroWhileConditionAuthority
            def run
              while (predicate() do
                condition_value
              end)
                branch_value
              end
            end
          end
          CR
    method_case_when_source = <<-CR
          class MacroWhenConditionAuthority
            def run
              case subject
              when (predicate() do
                condition_value
              end)
                branch_value
              end
            end
          end
          CR
    if_result = common_macro_expression_complete(method_prefix_if_source, "method-prefix-if-condition-do-block")
    if_tree = if_result.tree.not_nil!
    if_tree.nodes.count(&.kind.if?).should eq(1)
    if_tree.nodes.any? { |node| node.kind.to_s.in?("MacroExpression", "MacroOutputExpression") }.should be_false
    if_node = if_tree.nodes.find(&.kind.if?).not_nil!
    if_node.children.size.should eq(3)
    condition = if_tree.resolve(if_node.children.first)
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    condition.children.size.should eq(1)
    wrapper = if_tree.resolve(condition.children.first)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    wrapper.children.size.should eq(2)
    call = if_tree.resolve(wrapper.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("predicate")
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    block = if_tree.resolve(wrapper.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.block_parameters.should be_empty
    block.children.size.should eq(1)
    condition_value = if_tree.resolve(block.children.first)
    condition_value.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    condition_value.name.should eq("condition_value")
    branch = if_tree.resolve(if_node.children[1])
    branch.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    branch.name.should eq("branch_value")
    block_end = block.end_span.not_nil!
    if_end = if_node.end_span.not_nil!
    String.new(if_result.revision.bytes[block_end.start_byte.to_i...block_end.end_byte.to_i]).should eq("end")
    String.new(if_result.revision.bytes[if_end.start_byte.to_i...if_end.end_byte.to_i]).should eq("end")
    wrapper.span.end_byte.should be < branch.span.start_byte
    block_end.end_byte.should be < if_end.start_byte

    {
      {method_prefix_while_source, "method-prefix-while-condition-do-block"},
      {method_case_when_source, "method-case-when-condition-do-block"},
    }.each do |source, label|
      common_macro_expression_tree_free(source, label)
    end

    macro_source = <<-CR
      class MacroOutputIfConditionAuthority
        def run
          {{ if predicate() do
            condition_value
          end
            branch_value
          end }}
        end
      end
      CR
    common_macro_expression_unsupported(macro_source, "method-output-if-condition-do-block")
  end

  it "preserves macro name classification through a method-body do block" do
    source = "def run\n {{ f() do\n x\n end }}\n x\nend\n"
    result = common_macro_expression_complete(source, "method-output-do-macro-name-context")
    tree = result.tree.not_nil!
    macro_node = common_macro_expression_node(tree, "MacroOutputExpression")
    common_macro_expression_text(result.revision, macro_node).should eq("{{ f() do\n x\n end }}")
    macro_node.children.size.should eq(1)

    call_block = tree.resolve(macro_node.children.first)
    call_block.kind.to_s.should eq("CallWithBlock")
    call_block.children.size.should eq(2)
    call = tree.resolve(call_block.children.first)
    call.kind.to_s.should eq("Call")
    call.name.should eq("f")
    block = tree.resolve(call_block.children.last)
    block.kind.to_s.should eq("Block")
    block.children.size.should eq(1)
    block_name = tree.resolve(block.children.first)
    block_name.kind.to_s.should eq("Var")
    block_name.name.should eq("x")
    common_macro_expression_text(result.revision, block_name).should eq("x")

    later_x = tree.nodes.find do |node|
      node.kind.to_s == "Call" && node.name == "x" && node.span.start_byte > macro_node.span.end_byte &&
        common_macro_expression_text(result.revision, node) == "x"
    end
    later_x.should_not be_nil
    later_x.not_nil!.children.should be_empty
  end

  it "keeps actual macro @type assignment targets unsupported" do
    common_macro_expression_unsupported("{% @type = 1 %}", "control-actual-type-assignment")
    common_macro_expression_unsupported("{{ @type += 1 }}", "output-actual-type-op-assignment")
  end

  it "keeps special type-query spellings outside the macro-name path" do
    {
      {"{{ as }}", "output-as"},
      {"{{ as? }}", "output-as-question"},
      {"{{ is_a? }}", "output-is-a-question"},
      {"{{ responds_to? }}", "output-responds-to-question"},
    }.each do |source, label|
      common_macro_expression_unsupported(source, "special-type-query-#{label}")
    end
  end

  it "preserves the method rescue owner around a control macro" do
    source = <<-CR
      class MacroControlRescueOwner
        def run
          work
          {% x %}
        rescue Fault
          recover
        end
      end
      CR
    result = common_macro_expression_complete(source, "control-macro-method-rescue-owner")
    tree = result.tree.not_nil!

    method = tree.nodes.find do |node|
      node.kind.to_s == "MethodDef" && node.name == "run"
    end.not_nil!
    method.children.size.should eq(2)
    method_body = tree.resolve(method.children.last)
    method_body.kind.to_s.should eq("MethodBody")
    method_body.children.size.should eq(1)

    handler = tree.resolve(method_body.children.first)
    handler.kind.to_s.should eq("ExceptionHandler")
    handler.header_span.should be_nil
    handler.end_span.should be_nil
    handler.children.size.should eq(2)
    handler.span.end_byte.should eq(method.end_span.not_nil!.start_byte)
    method_end = method.end_span.not_nil!
    String.new(result.revision.bytes[method_end.start_byte.to_i...method_end.end_byte.to_i]).should eq("end")

    protected_body = tree.resolve(handler.children.first)
    protected_body.kind.to_s.should eq("Expressions")
    protected_body.children.size.should eq(2)
    tree.resolve(protected_body.children.first).name.should eq("work")
    macro_node = tree.resolve(protected_body.children.last)
    macro_node.kind.to_s.should eq("MacroExpression")
    common_macro_expression_text(result.revision, macro_node).should eq("{% x %}")
    macro_node.children.size.should eq(1)
    macro_name = tree.resolve(macro_node.children.first)
    macro_name.kind.to_s.should eq("Var")
    macro_name.name.should eq("x")

    rescue_arm = tree.resolve(handler.children.last)
    rescue_arm.kind.to_s.should eq("RescueArm")
    rescue_header = rescue_arm.header_span.not_nil!
    String.new(result.revision.bytes[rescue_header.start_byte.to_i...rescue_header.end_byte.to_i]).should eq("rescue Fault")
    rescue_arm.children.size.should eq(2)
    rescue_body = tree.resolve(rescue_arm.children.last)
    rescue_body.kind.to_s.should eq("Call")
    rescue_body.name.should eq("recover")
  end

  it "keeps class-variable compound assignment outside a macro wrapper corridor" do
    common_macro_expression_unsupported(
      "def run\n {% @@x += y %}\nend\n",
      "control-class-variable-op-assignment"
    )
  end

  it "keeps suffixed macro-body names generic while ordinary nil? remains a predicate" do
    {
      {"{% x.nil? %}\nx.nil?\n", "control-suffixed-name", "{% x.nil? %}", "MacroExpression"},
      {"{{ x.nil? }}\nx.nil?\n", "output-suffixed-name", "{{ x.nil? }}", "MacroOutputExpression"},
    }.each do |row|
      source, label, macro_source, macro_kind = row
      result = common_macro_expression_complete(source, label)
      tree = result.tree.not_nil!
      macro_node = common_macro_expression_node(tree, macro_kind)
      macro_node.span.start_byte.should eq(0_i64)
      macro_node.span.end_byte.should eq(12_i64)
      common_macro_expression_text(result.revision, macro_node).should eq(macro_source)

      macro_node.children.size.should eq(1)
      macro_call = tree.resolve(macro_node.children.first)
      macro_call.kind.to_s.should eq("Call")
      macro_call.name.should eq("nil?")
      macro_call.span.start_byte.should eq(3_i64)
      macro_call.span.end_byte.should eq(9_i64)
      macro_call.children.size.should eq(1)
      macro_receiver = tree.resolve(macro_call.children.first)
      macro_receiver.kind.to_s.should eq("Var")
      macro_receiver.name.should eq("x")
      common_macro_expression_text(result.revision, macro_receiver).should eq("x")

      ordinary_predicate = common_macro_expression_sibling(result, macro_node, "x.nil?")
      ordinary_predicate.kind.to_s.should eq("NilPredicate")
      ordinary_predicate.span.start_byte.should eq(13_i64)
      ordinary_predicate.span.end_byte.should eq(19_i64)
      ordinary_predicate.children.size.should eq(1)
      ordinary_receiver = tree.resolve(ordinary_predicate.children.first)
      ordinary_receiver.kind.to_s.should eq("Call")
      ordinary_receiver.name.should eq("x")
      ordinary_receiver.children.should be_empty
      common_macro_expression_text(result.revision, ordinary_receiver).should eq("x")
    end
  end

  it "propagates macro name classification through grouped, argument, and array contexts" do
    {
      {
        "{{ (x) }}\nx\n", "grouped-name", "{{ (x) }}", "ExpressionsParen",
        3_i64, 6_i64, 4_i64, 5_i64, 10_i64, 11_i64,
      },
      {
        "{{ f(x) }}\nx\n", "argument-name", "{{ f(x) }}", "Call",
        3_i64, 7_i64, 5_i64, 6_i64, 11_i64, 12_i64,
      },
      {
        "{{ [x] }}\nx\n", "array-name", "{{ [x] }}", "NonemptyArrayLiteral",
        3_i64, 6_i64, 4_i64, 5_i64, 10_i64, 11_i64,
      },
    }.each do |row|
      source, label, macro_source, body_kind, body_start, body_end, name_start, name_end, sibling_start, sibling_end = row
      result = common_macro_expression_complete(source, label)
      tree = result.tree.not_nil!
      macro_node = common_macro_expression_node(tree, "MacroOutputExpression")
      common_macro_expression_text(result.revision, macro_node).should eq(macro_source)
      macro_node.span.start_byte.should eq(0_i64)
      macro_node.span.end_byte.should eq(macro_source.bytesize.to_i64)
      macro_node.children.size.should eq(1)

      body = tree.resolve(macro_node.children.first)
      body.kind.to_s.should eq(body_kind)
      body.span.start_byte.should eq(body_start)
      body.span.end_byte.should eq(body_end)
      if body_kind == "Call"
        body.name.should eq("f")
      end
      body.children.size.should eq(1)
      name = tree.resolve(body.children.first)
      name.kind.to_s.should eq("Var")
      name.name.should eq("x")
      name.span.start_byte.should eq(name_start)
      name.span.end_byte.should eq(name_end)
      common_macro_expression_text(result.revision, name).should eq("x")

      sibling = common_macro_expression_sibling(result, macro_node, "x")
      sibling.kind.to_s.should eq("Call")
      sibling.name.should eq("x")
      sibling.children.should be_empty
      sibling.span.start_byte.should eq(sibling_start)
      sibling.span.end_byte.should eq(sibling_end)
    end
  end

  it "parses source-faithful begin controls at root, nominal, and method positions" do
    {
      {"{% begin %}body{% end %}\nsibling\n", "root-begin", true},
      {"{%\nbegin %}body{% end %}\nsibling\n", "root-begin-leading-newline", true},
      {"module Probe\n  {% begin %}body{% end %}\nend\n", "nominal-begin", false},
      {"def run\n  {% begin %}body{% end %}\nend\n", "method-begin", false},
    }.each do |row|
      source, label, has_sibling = row
      result = common_macro_expression_complete(source, label)
      tree = result.tree.not_nil!
      begin_nodes = tree.nodes.select { |node| node.kind.to_s == "MacroTemplateBegin" }
      begin_nodes.size.should eq(1), label
      begin_node = begin_nodes.first
      open_start = source.index("{").not_nil!.to_i64
      opener_end = source.index("%}", open_start).not_nil!.to_i64 + 2_i64
      close_start = source.rindex("{% end %}").not_nil!.to_i64
      begin_end = close_start + "{% end %}".bytesize.to_i64

      begin_node.span.start_byte.should eq(open_start), label
      begin_node.span.end_byte.should eq(begin_end), label
      begin_node.name.should be_nil, label
      begin_node.name_span.should be_nil, label
      common_macro_expression_text(result.revision, begin_node).should eq(source[open_start.to_i...begin_end.to_i]), label
      begin_node.children.size.should eq(1), label
      begin_body = tree.resolve(begin_node.children.first)
      begin_body.kind.to_s.should eq("MacroTemplateBody"), label
      begin_body.span.start_byte.should eq(opener_end), label
      begin_body.span.end_byte.should eq(close_start), label
      common_macro_expression_text(result.revision, begin_body).should eq("body"), label
      begin_node.end_span.should_not be_nil, label
      begin_node.end_span.not_nil!.start_byte.should eq(close_start + "{% end ".bytesize), label
      begin_node.end_span.not_nil!.end_byte.should eq(begin_end), label

      if has_sibling
        sibling = common_macro_expression_sibling(result, begin_node, "sibling")
        sibling.name.should eq("sibling")
      end
    end
  end

  it "keeps the begin keyword boundary horizontal and rejects malformed headers" do
    common_macro_expression_rejected("{% begin\n%}body{% end %}", "begin-keyword-newline")
    common_macro_expression_rejected("{% begin # comment\n%}body{% end %}", "begin-keyword-comment-newline")
    common_macro_expression_rejected("{% begin 1 %}body{% end %}", "begin-header-expression")
    common_macro_expression_rejected("{% begin %}body{% end\n%}", "begin-end-keyword-newline")
  end

  it "keeps unless branches in authored order with an exact closing token" do
    source = "macro render(flag)\n{% unless flag %}hidden{% else %}shown{% end %}\nend\n"
    result = common_macro_expression_complete(source, "declaration-unless-branches")
    tree = result.tree.not_nil!
    unless_node = tree.nodes.find { |node| node.kind.to_s == "MacroTemplateUnless" }
    unless_node.should_not be_nil
    unless_node = unless_node.not_nil!

    opener_start = source.byte_index("{% unless flag %}").not_nil!.to_i64
    close_start = source.byte_index("{% end %}").not_nil!.to_i64
    close_end = close_start + "{% end %}".bytesize.to_i64
    unless_node.span.start_byte.should eq(opener_start)
    unless_node.span.end_byte.should eq(close_end)
    common_macro_expression_text(result.revision, unless_node).should eq("{% unless flag %}hidden{% else %}shown{% end %}")
    unless_node.name.should be_nil
    unless_node.name_span.should be_nil
    unless_node.children.size.should eq(3)

    condition = tree.resolve(unless_node.children[0])
    condition.kind.to_s.should eq("Var")
    condition.name.should eq("flag")
    common_macro_expression_text(result.revision, condition).should eq("flag")

    primary = tree.resolve(unless_node.children[1])
    primary.kind.to_s.should eq("MacroTemplateBody")
    common_macro_expression_text(result.revision, primary).should eq("hidden")

    alternate = tree.resolve(unless_node.children[2])
    alternate.kind.to_s.should eq("MacroTemplateElse")
    alternate.children.size.should eq(1)
    alternate_body = tree.resolve(alternate.children.first)
    alternate_body.kind.to_s.should eq("MacroTemplateBody")
    common_macro_expression_text(result.revision, alternate_body).should eq("shown")
    primary.span.end_byte.should be <= alternate.span.start_byte
    alternate.span.end_byte.should be <= close_start

    unless_node.end_span.should_not be_nil
    unless_node.end_span.not_nil!.start_byte.should eq(close_end - 2_i64)
    unless_node.end_span.not_nil!.end_byte.should eq(close_end)
    String.new(result.revision.bytes[
      unless_node.end_span.not_nil!.start_byte.to_i...unless_node.end_span.not_nil!.end_byte.to_i,
    ]).should eq("%}")
    common_macro_expression_text(result.revision, tree.resolve(unless_node.children.last)).should contain("{% else %}")
  end

  it "admits standalone if and unless in root, module, and method positions" do
    cases = [
      {"{% if true %}yes{% end %}\nsibling\n", "root-if", "MacroTemplateIf", true},
      {"{% unless false %}yes{% end %}\nsibling\n", "root-unless", "MacroTemplateUnless", true},
      {"module Probe\n{% if true %}yes{% end %}\nend\n", "module-if", "MacroTemplateIf", false},
      {"module Probe\n{% unless false %}yes{% end %}\nend\n", "module-unless", "MacroTemplateUnless", false},
      {"def run\n{% if true %}yes{% end %}\nend\n", "method-if", "MacroTemplateIf", false},
      {"def run\n{% unless false %}yes{% end %}\nend\n", "method-unless", "MacroTemplateUnless", false},
    ]

    cases.each do |source, label, kind, has_sibling|
      result = common_macro_expression_complete(source, label)
      tree = result.tree.not_nil!
      node = tree.nodes.find { |candidate| candidate.kind.to_s == kind }
      node.should_not be_nil, label
      node = node.not_nil!
      opener = if kind == "MacroTemplateIf"
                 "{% if"
               else
                 "{% unless"
               end
      opener_start = source.byte_index(opener).not_nil!.to_i64
      close_start = source.byte_index("{% end %}", opener_start.to_i).not_nil!.to_i64
      close_end = close_start + "{% end %}".bytesize.to_i64
      node.span.start_byte.should eq(opener_start), label
      node.span.end_byte.should eq(close_end), label
      node.end_span.should_not be_nil, label
      node.end_span.not_nil!.start_byte.should eq(close_end - 2_i64), label
      node.end_span.not_nil!.end_byte.should eq(close_end), label
      String.new(result.revision.bytes[
        node.end_span.not_nil!.start_byte.to_i...node.end_span.not_nil!.end_byte.to_i,
      ]).should eq("%}"), label
      node.children.size.should eq(2), label

      condition = tree.resolve(node.children[0])
      condition.kind.to_s.should eq("BoolLiteral"), label
      body = tree.resolve(node.children[1])
      body.kind.to_s.should eq("MacroTemplateBody"), label
      common_macro_expression_text(result.revision, body).should eq("yes"), label

      if has_sibling
        sibling = common_macro_expression_sibling(result, node, "sibling")
        sibling.kind.to_s.should eq("Call"), label
      end
    end
  end

  it "carries standalone conditional assignments into the following root and method expression" do
    cases = [
      {"{% if true %}{% x = 1 %}{% end %}\nx\n", "root-if-assignment"},
      {"{% unless false %}{% x = 1 %}{% end %}\nx\n", "root-unless-assignment"},
      {"def run\n  {% if true %}{% x = 1 %}{% end %}\n  x\nend\n", "method-if-assignment"},
      {"def run\n  {% unless false %}{% x = 1 %}{% end %}\n  x\nend\n", "method-unless-assignment"},
    ]

    cases.each do |source, label|
      result = common_macro_expression_complete(source, label)
      tree = result.tree.not_nil!
      final_x = source.rindex("x\n").not_nil!.to_i64
      binding = tree.nodes.find do |node|
        node.kind.to_s == "Var" && node.name == "x" &&
          node.span.start_byte == final_x && node.span.end_byte == final_x + 1_i64
      end
      binding.should_not be_nil, label
    end
  end

  it "shares measured conditional header boundaries and rejects unless elsif" do
    accepted = [
      {"{%\nunless false %}yes{% end %}\nsibling\n", "unless-opener-newline"},
      {"{%\nif true %}yes{% end %}\nsibling\n", "if-opener-newline"},
      {"{% unless \\\n false \\\n %}yes{% end \\\n%}\nsibling\n", "unless-line-continuations"},
      {"{% if \\\n true \\\n %}yes{% end \\\n%}\nsibling\n", "if-line-continuations"},
    ]
    accepted.each do |source, label|
      common_macro_expression_complete(source, label)
    end

    rejected = [
      {"{% unless\nfalse %}yes{% end %}", "unless-after-keyword-newline"},
      {"{% unless # comment\nfalse %}yes{% end %}", "unless-after-keyword-comment-newline"},
      {"{% unless false %}yes{% end\n%}", "unless-after-end-newline"},
      {"{% if\ntrue %}yes{% end %}", "if-after-keyword-newline"},
      {"{% if # comment\ntrue %}yes{% end %}", "if-after-keyword-comment-newline"},
      {"{% if true %}yes{% end\n%}", "if-after-end-newline"},
      {"{% if true %}yes{% elsif\nfalse %}maybe{% end %}", "if-after-elsif-newline"},
      {"{% if true %}yes{% elsif # comment\nfalse %}maybe{% end %}", "if-after-elsif-comment-newline"},
      {"{% if true %}yes{% else\n%}no{% end %}", "if-after-else-newline"},
      {"{% if true %}yes{% else # comment\n%}no{% end %}", "if-after-else-comment-newline"},
      {"{% unless flag %}no{% else %}yes{% else %}again{% end %}", "unless-duplicate-else"},
      {"{% unless flag %}no\n", "unless-missing-end"},
      {"{% unless flag %no{% end %}\n", "unless-missing-control-close"},
      {"{% unless flag %}no{% end %}{% end %}\n", "unless-stray-duplicate-end"},
      {"{% unless flag %}no{% end %}\n{% end %}\n", "unless-stray-end-next-line"},
    ]
    rejected.each do |source, label|
      common_macro_expression_rejected(source, label)
    end

    [
      {"{% unless false\n%}yes{% end %}", "unless-before-close-newline"},
      {"{% unless false # comment\n%}yes{% end %}", "unless-before-close-comment-newline"},
      {"{% if true\n%}yes{% end %}", "if-before-close-newline"},
      {"{% if true # comment\n%}yes{% end %}", "if-before-close-comment-newline"},
    ].each do |source, label|
      # Pin rejects these raw-header layouts. The current inline-expression
      # fallback may classify them as Unsupported, so the guard is tree-free.
      common_macro_expression_tree_free(source, label)
    end

    common_macro_expression_rejected(
      "macro render(flag)\n{% unless flag %}hidden{% elsif other %}alternate{% end %}\nend\n",
      "declaration-unless-elsif"
    )
  end

  it "keeps inline template conditional expressions on the ordinary expression route" do
    {
      {"{% if true\n1\nend %}", "If"},
      {"{% unless false\n1\nend %}", "Unless"},
    }.each do |source, ordinary_kind|
      result = common_macro_expression_parse(source, "inline-ordinary-#{ordinary_kind}")
      result.status.should_not eq(AdamasV2::ParseStatus::Rejected), ordinary_kind
      result.issue.should_not be_nil if result.status == AdamasV2::ParseStatus::Unsupported
      if result.status == AdamasV2::ParseStatus::Complete
        tree = result.tree.not_nil!
        wrappers = tree.nodes.select { |node| node.kind.to_s == "MacroExpression" }
        wrappers.size.should eq(1), ordinary_kind
        wrapper = wrappers.first
        wrapper.children.size.should eq(1), ordinary_kind
        tree.resolve(wrapper.children.first).kind.to_s.should eq(ordinary_kind), ordinary_kind
        tree.nodes.any? { |node| node.kind.to_s.in?("MacroTemplateIf", "MacroTemplateUnless") }
          .should be_false, ordinary_kind
      else
        result.status.should eq(AdamasV2::ParseStatus::Unsupported), ordinary_kind
        result.tree.should be_nil, ordinary_kind
      end
    end
  end

  it "composes nested begin, if, and for controls with the following sibling" do
    source = "{% begin %}a{% begin %}b{% end %}{% if flag %}yes{% else %}no{% end %}" +
             "{% for item in items %}{{ item }}{% end %}z{% end %}\nsibling\n"
    result = common_macro_expression_complete(source, "nested-begin-controls")
    tree = result.tree.not_nil!
    begin_nodes = tree.nodes.select { |node| node.kind.to_s == "MacroTemplateBegin" }
    begin_nodes.size.should eq(2)
    outer_begin = begin_nodes.min_by(&.span.start_byte).not_nil!
    outer_begin.span.start_byte.should eq(0_i64)
    outer_begin.children.size.should eq(1)
    outer_body = tree.resolve(outer_begin.children.first)
    outer_body.kind.to_s.should eq("MacroTemplateBody")
    tree.nodes.count { |node| node.kind.to_s == "MacroTemplateIf" }.should eq(1)
    tree.nodes.count { |node| node.kind.to_s == "MacroTemplateFor" }.should eq(1)
    tree.nodes.count { |node| node.kind.to_s == "MacroTemplateOutput" }.should eq(1)
    common_macro_expression_sibling(result, outer_begin, "sibling").name.should eq("sibling")
  end

  it "keeps ordinary begin-rescue handlers distinct around a macro begin control" do
    source = "def run\n" +
             "  begin\n    before_work\n  rescue BeforeFault\n    before_recover\n  end\n" +
             "  {% begin %}macro_body{% end %}\n" +
             "  begin\n    after_work\n  rescue AfterFault\n    after_recover\n  end\n" +
             "end\n"
    result = common_macro_expression_complete(source, "macro-begin-with-ordinary-rescue")
    tree = result.tree.not_nil!

    handlers = tree.nodes.select { |node| node.kind.to_s == "ExceptionHandler" }
    handlers.size.should eq(2)
    rescue_headers = tree.nodes.select { |node| node.kind.to_s == "RescueArm" }.map do |arm|
      header = arm.header_span.not_nil!
      String.new(result.revision.bytes[header.start_byte.to_i...header.end_byte.to_i])
    end.sort
    rescue_headers.should eq(["rescue AfterFault", "rescue BeforeFault"])

    macro_begins = tree.nodes.select { |node| node.kind.to_s == "MacroTemplateBegin" }
    macro_begins.size.should eq(1)
    macro_begin = macro_begins.first
    common_macro_expression_text(result.revision, macro_begin).should eq("{% begin %}macro_body{% end %}")
  end
end
