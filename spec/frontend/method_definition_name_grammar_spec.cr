require "../spec_helper"

private def method_definition_name_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("method-definition-name-spec", "mem://method-definition-name/#{label}", "root"),
    source.to_slice,
  )
  begin
    AdamasV2::Parser.new(revision).parse
  rescue ex
    raise ArgumentError.new("#{label}: #{ex.message}")
  end
end

private def method_definition_name_source(name : String) : String
  if name == "~"
    "class OperatorMethodNameProbe\n  def ~ : Int32\n    1\n  end\nend\n"
  else
    "class OperatorMethodNameProbe\n  def #{name}(other : Int32) : Int32\n    other\n  end\nend\n"
  end
end

private def bare_method_definition_name_source(name : String) : String
  "class OperatorMethodNameProbe\n  def #{name} : Int32\n    1\n  end\nend\n"
end

private def method_definition_name_assert_span(
  result : AdamasV2::ParseResult,
  span : AdamasV2::SourceSpan,
  start_byte : Int64,
  expected : String,
) : Nil
  span.validate_for!(result.revision)
  span.start_byte.should eq(start_byte)
  span.end_byte.should eq(start_byte + expected.bytesize.to_i64)
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i]).should eq(expected)
end

private def method_definition_name_tree_with_forgery(
  result : AdamasV2::ParseResult,
  name_span : AdamasV2::SourceSpan,
  name : String? = nil,
) : AdamasV2::SyntaxTree
  tree = result.tree.not_nil!
  nodes = tree.nodes.map do |node|
    if node.kind.method_def?
      AdamasV2::SyntaxNode.new(
        node.ref,
        node.kind,
        node.span,
        name || node.name,
        node.value,
        node.children,
        call_form: node.call_form,
        name_span: name_span,
        path_is_absolute: node.path_is_absolute,
        is_struct: node.is_struct,
        is_abstract: node.is_abstract,
        visibility: node.visibility,
        end_span: node.end_span,
        integer_literal: node.integer_literal,
        block_parameters: node.block_parameters,
        header_span: node.header_span,
        multi_assignment_layout: node.multi_assignment_layout,
        external_parameter_name: node.external_parameter_name,
        float_literal: node.float_literal,
      )
    else
      node
    end
  end
  AdamasV2::SyntaxTree.new(result.revision, tree.arena_id, tree.root, nodes)
end

describe "method definition operator-name grammar" do
  it "rejects mismatched token pairs and names outside the bounded token rule" do
    AdamasV2::MethodDefinitionNameGrammar.matches_token?(AdamasV2::LexTokenKind::ShiftRight, "<<").should be_false
    AdamasV2::MethodDefinitionNameGrammar.matches_token?(AdamasV2::LexTokenKind::Plus, "-").should be_false
    AdamasV2::MethodDefinitionNameGrammar.token_kind_for("/").should be_nil
    ["!", "+=", "=", "?", "**", "[]", "[]?", "[]=", "&-=", "&->", "&&-", "&*=", "&**"].each do |spelling|
      AdamasV2::MethodDefinitionNameGrammar.valid_operator_spelling?(spelling).should be_false
    end
    [AdamasV2::LexTokenKind::Bang, AdamasV2::LexTokenKind::PlusAssign, AdamasV2::LexTokenKind::Assign].each do |kind|
      AdamasV2::MethodDefinitionNameGrammar.operator_token?(kind).should be_false
    end
  end

  it "admits the measured names with exact complete name spans" do
    operators = ["==", "!=", "<", "<=", ">", ">=", "<<", ">>", "+", "-", "*", "&", "|", "^", "~", "//", "&+", "&-", "&*", "==="]
    operators.each_with_index do |name, index|
      source = method_definition_name_source(name)
      result = method_definition_name_parse(source, "operator-#{index}-#{name}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{name}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      definition = tree.nodes.find(&.kind.method_def?).not_nil!
      definition.name.should eq(name)
      span = definition.name_span.not_nil!
      span.validate_for!(result.revision)
      String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i]).should eq(name)
      span.end_byte.should eq(span.start_byte + name.bytesize.to_i64)
    end
  end

  it "reports recognized root operator names as Unsupported and keeps pseudo-method ! rejected" do
    operators = AdamasV2::MethodDefinitionNameGrammar::OPERATOR_TOKENS.map { |entry| entry[0] }
    operators.each_with_index do |name, index|
      source = if name == "~"
                 "def ~ : Int32\n  1\nend\n"
               else
                 "def #{name}(other : Int32) : Int32\n  other\nend\n"
               end
      result = method_definition_name_parse(source, "root-operator-#{index}-#{name}")
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{name}: #{result.issue.try(&.message)}"
      result.tree.should be_nil, name
      result.root.should be_nil, name
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax), name
      issue.message.should eq("method name '#{name}' is outside the parser slice"), name
      method_definition_name_assert_span(
        result,
        issue.range.as(AdamasV2::SourceSpan),
        source.index(name).not_nil!.to_i64,
        name
      )
    end

    bang_source = "def ! : Bool\n  true\nend\n"
    bang_result = method_definition_name_parse(bang_source, "root-pseudo-method-bang")
    bang_result.status.should eq(AdamasV2::ParseStatus::Rejected), bang_result.issue.try(&.message)
    bang_issue = bang_result.issue.not_nil!
    bang_issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
    bang_issue.message.should eq("'!' is a pseudo-method and can't be redefined")
    method_definition_name_assert_span(
      bang_result,
      bang_issue.range.as(AdamasV2::SourceSpan),
      bang_source.index("!").not_nil!.to_i64,
      "!"
    )

    suffixed_source = "def foo! : Int32\n  1\nend\n"
    suffixed_result = method_definition_name_parse(suffixed_source, "root-suffixed-identifier")
    suffixed_result.status.should eq(AdamasV2::ParseStatus::Unsupported), suffixed_result.issue.try(&.message)
    suffixed_result.issue.not_nil!.message.should eq("function name form is outside the parser slice")
    method_definition_name_assert_span(
      suffixed_result,
      suffixed_result.issue.not_nil!.range.as(AdamasV2::SourceSpan),
      suffixed_source.index("foo!").not_nil!.to_i64,
      "foo!"
    )
  end

  it "admits contiguous indexer names through the shared method header" do
    cases = [
      {"instance-get", "class OperatorMethodNameProbe\n  def [](index : Int32) : Int32\n    index\n  end\nend\n", "[]"},
      {"instance-set", "class OperatorMethodNameProbe\n  def []=(index : Int32, value : Int32) : Int32\n    value\n  end\nend\n", "[]="},
      {"instance-predicate", "class OperatorMethodNameProbe\n  def []?(index : Int32) : Bool\n    true\n  end\nend\n", "[]?"},
      {"self-get", "class OperatorMethodNameProbe\n  def self.[](index : Int32) : Int32\n    index\n  end\nend\n", "[]"},
      {"protected-module-predicate", "module OperatorMethodNameProbe\n  protected def []?(index : Int32) : Bool\n    true\n  end\nend\n", "[]?"},
    ]

    cases.each do |label, source, expected_name|
      result = method_definition_name_parse(source, "indexer-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      definition = result.tree.not_nil!.nodes.find do |node|
        node.kind.method_def? && node.name == expected_name
      end.not_nil!
      definition.name.should eq(expected_name)
      span = definition.name_span.not_nil!
      span.validate_for!(result.revision)
      String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i]).should eq(expected_name)
      span.end_byte.should eq(span.start_byte + expected_name.bytesize.to_i64)
    end
  end

  it "locates unsupported bare indexer and spaceship names at the root and in nominal methods" do
    ["[]", "<=>"].each do |name|
      [
        {"root", "def #{name} : Int32\n  1\nend\n"},
        {"nominal", bare_method_definition_name_source(name)},
      ].each do |owner, source|
        result = method_definition_name_parse(source, "unsupported-bare-name-#{owner}-#{name}")
        result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
        result.tree.should be_nil
        result.root.should be_nil
        issue = result.issue.not_nil!
        issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
        issue.message.should eq("method name '#{name}' is outside the parser slice")
        span = issue.range.as(AdamasV2::SourceSpan)
        span.validate_for!(result.revision)
        span_text = String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
        span_text.should eq(name)
      end
    end
  end

  it "locates an unsupported backtick name without consuming the definition suffix" do
    [
      "# café\ndef `(command)\n  command\nend\n42\n",
      "# café\nclass Probe\n  def self.`(command)\n    command\n  end\nend\n42\n",
    ].each_with_index do |source, index|
      result = method_definition_name_parse(source, "unsupported-backtick-name-#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
      result.tree.should be_nil
      result.root.should be_nil
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
      issue.message.should eq("method name '`' is outside the parser slice")
      span = issue.range.as(AdamasV2::SourceSpan)
      span.validate_for!(result.revision)
      span.start_byte.should eq(source.byte_index("`").not_nil!.to_i64)
      span.end_byte.should eq(span.start_byte + 1)
    end
  end

  it "uses the exact method-name refusal for unsupported root indexer definitions" do
    cases = [
      {"bare-get-no-result", "def []\n  1\nend\n", "[]"},
      {"bare-get", "def [] : Int32\n  1\nend\n", "[]"},
      {"indexed-get", "def [](i)\n  i\nend\n", "[]"},
      {"setter", "def []=(i, value)\n  value\nend\n", "[]="},
      {"predicate", "def []?(i)\n  true\nend\n", "[]?"},
    ]

    cases.each do |label, source, name|
      result = method_definition_name_parse(source, "unsupported-root-indexer-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
      result.tree.should be_nil
      result.root.should be_nil
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
      issue.message.should eq("method name '#{name}' is outside the parser slice")
      span = issue.range.as(AdamasV2::SourceSpan)
      span.validate_for!(result.revision)
      String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i]).should eq(name)
    end
  end

  it "applies the shared === method-name rule across represented header owners" do
    sources = [
      {"module-instance", "module OperatorMethodNameProbe\n  def ===(other : T) : Bool\n    true\n  end\nend\n"},
      {"struct-instance", "struct OperatorMethodNameProbe\n  def ===(other : T) : Bool\n    true\n  end\nend\n"},
      {"self-receiver", "class OperatorMethodNameProbe\n  def self.===(other : Int32) : Bool\n    true\n  end\nend\n"},
      {"receiver-free-self-type", "class OperatorMethodNameProbe\n  def ===(other : self) : Bool\n    true\n  end\nend\n"},
    ]

    sources.each do |label, source|
      result = method_definition_name_parse(source, "triple-equal-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      definition = tree.nodes.find { |node| node.kind == AdamasV2::SyntaxNodeKind::MethodDef }.not_nil!
      definition.name.should eq("===")
      span = definition.name_span.not_nil!
      span.validate_for!(result.revision)
      String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i]).should eq("===")
      span.end_byte.should eq(span.start_byte + 3_i64)
    end

    abstract_source = "abstract class OperatorMethodNameProbe\n  abstract def ===(other : Int32) : Bool\nend\n"
    abstract_result = method_definition_name_parse(abstract_source, "triple-equal-abstract")
    abstract_result.status.should eq(AdamasV2::ParseStatus::Complete), abstract_result.issue.try(&.message)
    abstract_definition = abstract_result.tree.not_nil!.nodes.find { |node| node.kind == AdamasV2::SyntaxNodeKind::AbstractMethodDef }.not_nil!
    abstract_definition.name.should eq("===")
    abstract_span = abstract_definition.name_span.not_nil!
    abstract_span.validate_for!(abstract_result.revision)
    String.new(abstract_result.revision.bytes[abstract_span.start_byte.to_i...abstract_span.end_byte.to_i]).should eq("===")
    abstract_span.end_byte.should eq(abstract_span.start_byte + 3_i64)
  end

  it "frames bare bitwise, comparison, and wrapping arithmetic names as method headers" do
    ["&", "&+", "&-", "&*", "==="].each do |name|
      result = method_definition_name_parse(bare_method_definition_name_source(name), "bare-#{name}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      definition = result.tree.not_nil!.nodes.find(&.kind.method_def?).not_nil!
      definition.name.should eq(name)
      span = definition.name_span.not_nil!
      span.validate_for!(result.revision)
      String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i]).should eq(name)
    end
  end

  it "keeps the full operator-name source span authoritative" do
    [{"<<", ">>"}, {"===", "=="}].each do |name, mismatch|
      source = method_definition_name_source(name)
      result = method_definition_name_parse(source, "forged-span-#{name}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      definition = result.tree.not_nil!.nodes.find(&.kind.method_def?).not_nil!
      span = definition.name_span.not_nil!

      shortened = AdamasV2::SourceSpan.new(result.revision, span.start_byte, span.end_byte - 1)
      expect_raises(ArgumentError) do
        method_definition_name_tree_with_forgery(result, shortened)
      end

      expect_raises(ArgumentError) do
        method_definition_name_tree_with_forgery(result, span, mismatch)
      end
    end

    composite_source = method_definition_name_source("[]?")
    composite_result = method_definition_name_parse(composite_source, "composite-name-span")
    composite_result.status.should eq(AdamasV2::ParseStatus::Complete), composite_result.issue.try(&.message)
    composite_definition = composite_result.tree.not_nil!.nodes.find(&.kind.method_def?).not_nil!
    composite_span = composite_definition.name_span.not_nil!
    method_definition_name_tree_with_forgery(composite_result, composite_span)

    shortened = AdamasV2::SourceSpan.new(
      composite_result.revision,
      composite_span.start_byte,
      composite_span.end_byte - 1,
    )
    expect_raises(ArgumentError) do
      method_definition_name_tree_with_forgery(composite_result, shortened)
    end
    expect_raises(ArgumentError) do
      method_definition_name_tree_with_forgery(composite_result, composite_span, "[]")
    end
  end

  it "admits === expression while keeping malformed spellings outside the method-name slice" do
    expression_source = "class OperatorMethodNameProbe\n  def compare(left, right) : Bool\n    left === right\n  end\nend\n"
    expression_result = method_definition_name_parse(expression_source, "triple-equal-expression")
    expression_result.status.should eq(AdamasV2::ParseStatus::Complete), expression_result.issue.try(&.message)
    expression_tree = expression_result.tree.not_nil!
    method = expression_tree.nodes.find(&.kind.method_def?).not_nil!
    body = expression_tree.resolve(method.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    body.children.size.should eq(1)
    expression = expression_tree.resolve(body.children.first)
    expression.call_form.should eq(AdamasV2::CallForm::Operator)
    expression.name.should eq("===")
    expression.children.size.should eq(2)
    left = expression_tree.resolve(expression.children.first)
    right = expression_tree.resolve(expression.children.last)
    left.kind.var?.should be_true
    left.name.should eq("left")
    right.kind.var?.should be_true
    right.name.should eq("right")
    operator_span = expression.name_span.not_nil!
    operator_span.validate_for!(expression_result.revision)
    String.new(expression_result.revision.bytes[operator_span.start_byte.to_i...operator_span.end_byte.to_i]).should eq("===")
    operator_span.end_byte.should eq(operator_span.start_byte + 3)

    ["====", "!=="].each do |name|
      result = method_definition_name_parse(method_definition_name_source(name), "unsupported-operator-#{name}")
      result.status.complete?.should be_false, name
      result.tree.should be_nil, name
      result.root.should be_nil, name
    end

    spaced_source = "class OperatorMethodNameProbe\n  def == =(other : Int32) : Int32\n    other\n  end\nend\n"
    spaced_result = method_definition_name_parse(spaced_source, "spaced-equals-name")
    spaced_result.status.complete?.should be_false
    spaced_result.tree.should be_nil
    spaced_result.root.should be_nil
  end

  it "keeps Pin-accepted but unrepresented slash and pseudo or compound names outside the parser slice" do
    ["/", "!", "+="].each do |name|
      result = method_definition_name_parse(method_definition_name_source(name), "unsupported-#{name.bytesize}-#{name.hash}")
      result.status.complete?.should be_false, name
      result.tree.should be_nil, name
      result.root.should be_nil, name
    end
  end

  it "keeps whitespace or comments inside composite brackets outside the name grammar" do
    ["[ ]", "[\n]", "[# split\n]"].each_with_index do |spelling, index|
      source = "class OperatorMethodNameProbe\n  def #{spelling} : Int32\n    1\n  end\nend\n"
      result = method_definition_name_parse(source, "split-indexer-name-#{index}")
      result.status.complete?.should be_false, spelling
      result.tree.should be_nil, spelling
      result.root.should be_nil, spelling
      result.issue.try(&.message).should_not eq("method name '[]' is outside the parser slice")
    end

    ["[] ?(index : Int32) : Bool", "[] =(index : Int32) : Int32"].each_with_index do |spelling, index|
      source = "class OperatorMethodNameProbe\n  def #{spelling}\n    1\n  end\nend\n"
      result = method_definition_name_parse(source, "split-indexer-suffix-#{index}")
      result.status.complete?.should be_false, spelling
      result.tree.should be_nil, spelling
      result.issue.try(&.message).should_not eq("method name '[]' is outside the parser slice")
    end
  end

  it "keeps receiver-header colons distinct from ordinary shift calls and named-argument colons" do
    receiver_source = "class OperatorMethodNameProbe\n  def self.<<(right : Int32) : self\n    self\n  end\nend\n"
    receiver_result = method_definition_name_parse(receiver_source, "receiver-header-colons")
    receiver_result.status.should eq(AdamasV2::ParseStatus::Complete), receiver_result.issue.try(&.message)
    receiver_tree = receiver_result.tree.not_nil!
    receiver_method = receiver_tree.nodes.find(&.kind.method_def?).not_nil!
    receiver_tree.resolve(receiver_method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    receiver_span = receiver_method.name_span.not_nil!
    String.new(receiver_result.revision.bytes[receiver_span.start_byte.to_i...receiver_span.end_byte.to_i]).should eq("<<")

    call_source = "class OperatorMethodNameProbe\n  def use\n    consume(value: left << right)\n  end\nend\n"
    call_result = method_definition_name_parse(call_source, "call-colon")
    call_result.status.should eq(AdamasV2::ParseStatus::Complete), call_result.issue.try(&.message)
    call_tree = call_result.tree.not_nil!
    shift = call_tree.nodes.find { |node| node.kind.call? && node.name == "<<" }.not_nil!
    shift.call_form.should eq(AdamasV2::CallForm::Operator)
    named_call = call_tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    named_argument = call_tree.resolve(named_call.children.first)
    named_argument.kind.should eq(AdamasV2::SyntaxNodeKind::NamedArgument)
  end
end
