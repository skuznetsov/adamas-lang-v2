require "../spec_helper"
require "json"
require "digest/sha256"

private def source_span_pin_node_count(node : JSON::Any) : Int32
  count = 1
  if children = node["children"]?
    children.as_a.each do |child|
      count += source_span_pin_node_count(child["node"])
    end
  end
  count
end

private def parse_source_span_probe(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("source-span-parser-boundary", "mem://source-span/parser-boundary", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def parse_source_span_method_expression(expression : String) : {AdamasV2::SyntaxTree, AdamasV2::SyntaxNode}
  source = "class Probe\n  def value\n    #{expression}\n  end\nend\n"
  parsed = parse_source_span_probe(source)
  parsed.status.should eq(AdamasV2::ParseStatus::Complete)
  tree = parsed.tree.not_nil!
  method = tree.nodes.find(&.kind.method_def?).not_nil!
  method_body = tree.resolve(method.children.last)
  {tree, tree.resolve(method_body.children.first)}
end

describe "SourceSpan whole-unit syntax contract" do
  it "parses the four frozen receiver-qualified method fixtures with exact child roles" do
    ["class_path", "class_self", "module_self", "struct_self"].each do |name|
      fixture = JSON.parse(File.read("spec/frontend/fixtures/parser_source_span_receiver_method/#{name}.json"))
      source = fixture["source"].as_s
      Digest::SHA256.hexdigest(source).should eq(fixture["source_sha256"].as_s)

      result = parse_source_span_probe(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete)
      tree = result.tree.not_nil!
      method = tree.nodes.find(&.kind.method_def?).not_nil!
      method.name.should eq("issue")
      method.children.size.should eq(3)
      receiver = tree.resolve(method.children.first)
      receiver.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
      String.new(result.revision.bytes[receiver.span.start_byte.to_i...receiver.span.end_byte.to_i]).should eq("self")

      signature = tree.resolve(method.children[1])
      signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
      signature.children.size.should eq(1)
      result_type = tree.resolve(signature.children.first)
      expected_type = name == "class_path" ? AdamasV2::SyntaxNodeKind::Path : AdamasV2::SyntaxNodeKind::SelfType
      result_type.kind.should eq(expected_type)

      cursor = 0_i64
      AdamasV2::Lexer.new(result.revision).lex.raw_ledger.each do |entry|
        entry.start_byte.should eq(cursor)
        cursor = entry.end_byte
      end
      cursor.should eq(result.revision.byte_size)
    end
  end

  it "keeps neighboring receiver, body-self, and unqualified-self forms unsupported and tree-free" do
    sources = [
      "class Probe\n  def A.issue : Int32\n    1\n  end\nend\n",
      "class Probe\n  def self.issue(x : Int32) : Int32\n    1\n  end\nend\n",
      "class Probe\n  def self.issue() : Int32\n    1\n  end\nend\n",
      "class Probe\n  def issue : self\n    1\n  end\nend\n",
      "class Probe\n  def issue\n    self\n  end\nend\n",
      "class Probe\n  private def self.issue : Int32\n    1\n  end\nend\n",
    ]
    sources.each do |source|
      result = parse_source_span_probe(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported)
      result.tree.should be_nil
      result.root.should be_nil
    end

    malformed = parse_source_span_probe("class Probe\n  def self..issue : Int32\n    1\n  end\nend\n")
    malformed.status.should_not eq(AdamasV2::ParseStatus::Complete)
    malformed.tree.should be_nil
    malformed.root.should be_nil
  end

  it "completes the exact source and checks frozen pin metadata" do
    fixture = JSON.parse(File.read("spec/frontend/fixtures/parser_source_span.json"))
    source = fixture["source"].as_s
    source.bytesize.should eq(1_299)
    Digest::SHA256.hexdigest(source).should eq(fixture["source_sha256"].as_s)

    pin = fixture["pin"]
    pin["commit"].as_s.should eq("73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef")
    pin["node_count"].as_i.should eq(125)
    source_span_pin_node_count(pin["ast"]).should eq(125)

    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("source-span-parser-spec", "mem://source-span", "root"),
      source.to_slice
    )
    lexed = AdamasV2::Lexer.new(revision).lex
    lexed.status.should eq(AdamasV2::LexStatus::Complete)
    lexed.reconstruct(revision).should eq(source.to_slice)

    cursor = 0_i64
    lexed.raw_ledger.each do |entry|
      entry.start_byte.should eq(cursor)
      entry.end_byte.should be >= entry.start_byte
      cursor = entry.end_byte
    end
    cursor.should eq(revision.byte_size)

    result = AdamasV2::Parser.new(revision).parse
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    result.tree.should_not be_nil
  end

  it "rejects malformed receiver-call punctuation without publishing a tree" do
    [
      "obj.foo(,)",
      "obj.foo(1,,2)",
      "obj.(1)",
      "obj. .",
    ].each do |expression|
      source = "class Probe\n  def call\n    #{expression}\n  end\nend\n"
      result = parse_source_span_probe(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected)
      result.tree.should be_nil
    end
  end

  it "rejects malformed logical And only on the admitted nominal expression route" do
    malformed_nominal = [
      "class Probe\n  def truth\n    true &&\n  end\nend\n",
      "class Probe\n  def truth\n    && false\n  end\nend\n",
      "class Probe\n  def truth\n    true\n    && false\n  end\nend\n",
      "class Probe\n  def truth\n    true # comment\n    && false\n  end\nend\n",
      "class Probe\n  def truth\n    true &&& false\n  end\nend\n",
    ]
    malformed_nominal.each do |source|
      result = parse_source_span_probe(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected)
      result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression)
      result.tree.should be_nil
      result.root.should be_nil
    end

    and_assignment = parse_source_span_probe("class Probe\n  def truth\n    @@flag &&= false\n  end\nend\n")
    and_assignment.status.should eq(AdamasV2::ParseStatus::Unsupported)
    and_assignment.tree.should be_nil
    and_assignment.root.should be_nil

    function_scalar_control = parse_source_span_probe("def truth() : Bool\n  true\nend\n")
    function_scalar_control.status.should eq(AdamasV2::ParseStatus::Complete)
    function_scalar_control.tree.should_not be_nil

    deferred_function = parse_source_span_probe("def truth() : Bool\n  true && false\nend\n")
    deferred_function.status.should eq(AdamasV2::ParseStatus::Unsupported)
    deferred_function.tree.should be_nil
    deferred_function.root.should be_nil

    untyped_receiver = parse_source_span_probe(
      "class Probe\n  def self.truth\n    true && false\n  end\nend\n"
    )
    untyped_receiver.status.should eq(AdamasV2::ParseStatus::Unsupported)
    untyped_receiver.tree.should be_nil
    untyped_receiver.root.should be_nil
  end

  it "preserves pin-valid Unicode method and typed-parameter identifiers" do
    method_source = "class Probe\n  def 名\n    1\n  end\nend\n"
    method_result = parse_source_span_probe(method_source)
    method_result.status.should eq(AdamasV2::ParseStatus::Complete)
    method_tree = method_result.tree.not_nil!
    method = method_tree.nodes.find(&.kind.method_def?).not_nil!
    method.name.should eq("名")
    method.name_span.should_not be_nil
    name_span = method.name_span.not_nil!
    (name_span.end_byte - name_span.start_byte).should eq("名".bytesize.to_i64)

    parameter_source = "class Probe\n  def value(名 : Int32)\n    名\n  end\nend\n"
    parameter_result = parse_source_span_probe(parameter_source)
    parameter_result.status.should eq(AdamasV2::ParseStatus::Complete)
    parameter_tree = parameter_result.tree.not_nil!
    parameter = parameter_tree.nodes.find(&.kind.method_parameter?).not_nil!
    parameter.name.should eq("名")
    body_var = parameter_tree.nodes.find { |node| node.kind.var? && node.name == "名" }.not_nil!
    body_var.span.start_byte.should be > parameter.span.start_byte
  end

  it "rejects empty and repeated method-parameter slots without publishing a tree" do
    [
      "class Probe\n  def value(,)\n    1\n  end\nend\n",
      "class Probe\n  def value(x : Int32,, y : Int32)\n    1\n  end\nend\n",
    ].each do |source|
      result = parse_source_span_probe(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected)
      result.tree.should be_nil
    end
  end

  it "rejects malformed method names and missing type paths" do
    sources = [
      "class Probe\n  def 1\n  end\nend\n",
      "class Probe\n  def value(x :)\n  end\nend\n",
      "class Probe\n  def value :\n  end\nend\n",
      "class Probe\n  def value() :\n  end\nend\n",
    ]

    results = sources.map { |source| parse_source_span_probe(source) }
    results.map(&.status).should eq(Array.new(sources.size, AdamasV2::ParseStatus::Rejected))
    results.each { |result| result.tree.should be_nil }
  end

  it "keeps generic and self method types valid-but-unsupported" do
    sources = [
      "class Probe\n  def value(x : Array(Int32))\n    x\n  end\nend\n",
      "class Probe\n  def value : Array(Int32)\n    1\n  end\nend\n",
      "class Probe\n  def value : self\n    1\n  end\nend\n",
    ]

    results = sources.map { |source| parse_source_span_probe(source) }
    results.map(&.status).should eq(Array.new(sources.size, AdamasV2::ParseStatus::Unsupported))
    results.each { |result| result.tree.should be_nil }
  end

  it "continues to accept method annotations with simple constant paths" do
    source = "class Probe\n  def value(x : Int32) : Int32\n    x\n  end\nend\n"
    result = parse_source_span_probe(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    tree.nodes.count(&.kind.method_parameter?).should eq(1)
    tree.nodes.count(&.kind.method_signature?).should eq(1)
  end

  it "parses all frozen operator-name and Self-parameter SourceSpan witnesses" do
    fixture_paths = Dir.glob("spec/frontend/fixtures/parser_source_span_operator_method/*.json").sort
    fixture_paths.size.should eq(17)
    observed_operators = Set(String).new
    observed_self_parameters = 0
    observed_receivers = 0

    fixture_paths.each do |fixture_path|
      fixture = JSON.parse(File.read(fixture_path))
      source = fixture["source"].as_s
      Digest::SHA256.hexdigest(source).should eq(fixture["source_sha256"].as_s), fixture_path

      parsed = parse_source_span_probe(source)
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), fixture_path
      tree = parsed.tree.not_nil!
      method = tree.nodes.find(&.kind.method_def?).not_nil!
      method.name_span.should_not be_nil
      method_name = method.name.not_nil!
      name_span = method.name_span.not_nil!
      String.new(parsed.revision.bytes[name_span.start_byte.to_i...name_span.end_byte.to_i]).should eq(method.name)
      observed_operators << method_name if method_name.in?("==", "!=", "<", "<=", ">", ">=")

      signature_index = tree.resolve(method.children.first).kind.method_self_receiver? ? 1 : 0
      observed_receivers += 1 if signature_index == 1
      signature = tree.resolve(method.children[signature_index])
      signature.children.each do |child_ref|
        child = tree.resolve(child_ref)
        next unless child.kind.method_parameter?
        restriction = tree.resolve(child.children.first)
        if restriction.kind.self_type?
          observed_self_parameters += 1
          restriction.value.should eq("self")
          restriction.children.should be_empty
          restriction.integer_literal.should be_nil
          source_slice = String.new(parsed.revision.bytes[restriction.span.start_byte.to_i...restriction.span.end_byte.to_i])
          source_slice.should eq("self")
        else
          restriction.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
        end
        child.span.start_byte.should eq(child.name_span.not_nil!.start_byte)
        child.span.end_byte.should eq(restriction.span.end_byte)
      end

      pin_ast = fixture["pin"]["ast"]
      source_span_pin_node_count(pin_ast).should eq(fixture["pin"]["node_count"].as_i)
    end

    observed_operators.should eq(Set{"==", "!=", "<", "<=", ">", ">="})
    observed_self_parameters.should eq(4)
    observed_receivers.should eq(2)
  end

  it "keeps Self parameter admission to direct receiver-free nominal methods" do
    admitted = parse_source_span_probe("class A\n  def value(other : self)\n    other\n  end\nend\n")
    admitted.status.should eq(AdamasV2::ParseStatus::Complete)
    admitted.tree.not_nil!.nodes.count(&.kind.self_type?).should eq(1)

    unsupported_sources = [
      "class A\n  def self.value(other : self) : Bool\n    true\n  end\nend\n",
      "class A\n  def value(@other : self)\n    @other\n  end\nend\n",
      "class A\n  def value : self\n    1\n  end\nend\n",
      "class A\n  private def value(other : self)\n    other\n  end\nend\n",
      "def value(other : self)\n  other\nend\n",
      "class A\n  def value\n    self\n  end\nend\n",
    ]
    unsupported_sources.each do |source|
      result = parse_source_span_probe(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), source
      result.tree.should be_nil
      result.root.should be_nil
      result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    end

    private_path_control = parse_source_span_probe("class A\n  private def value(other : Int32)\n    other\n  end\nend\n")
    private_path_control.status.should eq(AdamasV2::ParseStatus::Complete)
  end

  it "accepts no-parentheses method result paths with exact signature spans" do
    fixture = JSON.parse(File.read("spec/frontend/fixtures/parser_source_span_method_signature/no_parens_int32.json"))
    source = fixture["source"].as_s
    source.bytesize.should eq(44)
    Digest::SHA256.hexdigest(source).should eq(fixture["source_sha256"].as_s)

    result = parse_source_span_probe(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    method.name.should eq("issue")
    method.children.size.should eq(2)

    signature = tree.resolve(method.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.span.start_byte.should eq(20_i64)
    signature.span.end_byte.should eq(27_i64)
    signature.children.size.should eq(1)
    result_type = tree.resolve(signature.children.first)
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    result_type.span.start_byte.should eq(22_i64)
    result_type.span.end_byte.should eq(27_i64)
    String.new(result.revision.bytes[result_type.span.start_byte.to_i...result_type.span.end_byte.to_i]).should eq("Int32")

    method_body = tree.resolve(method.children.last)
    method_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    tree.resolve(method_body.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)

    parenthesized = parse_source_span_probe("class A\n  def issue() : Int32\n    1\n  end\nend\n")
    parenthesized.status.should eq(AdamasV2::ParseStatus::Complete)
    parenthesized_tree = parenthesized.tree.not_nil!
    parenthesized_method = parenthesized_tree.nodes.find(&.kind.method_def?).not_nil!
    parenthesized_signature = parenthesized_tree.resolve(parenthesized_method.children.first)
    parenthesized_signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    parenthesized_signature.span.start_byte.should eq(19_i64)
    parenthesized_signature.span.end_byte.should eq(29_i64)
    parenthesized_signature.children.size.should eq(1)
    parenthesized_result = parenthesized_tree.resolve(parenthesized_signature.children.first)
    parenthesized_result.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    parenthesized_result.span.start_byte.should eq(24_i64)
    parenthesized_result.span.end_byte.should eq(29_i64)
    String.new(parenthesized.revision.bytes[parenthesized_result.span.start_byte.to_i...parenthesized_result.span.end_byte.to_i]).should eq("Int32")
    parenthesized_tree.nodes.count(&.kind.method_parameter?).should eq(0)
  end

  it "validates semicolon separators in populated and empty nominal methods" do
    source = "class Probe\n  def value; 1; end\n  def empty; end\nend\n"
    result = parse_source_span_probe(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    tree.nodes.count(&.kind.method_def?).should eq(2)
  end

  it "keeps valid call forms outside this slice unsupported and tree-free" do
    sources = [
      "class Probe\n  def call\n    obj.foo(1,)\n  end\nend\n",
      "class Probe\n  def call\n    if true\n      1\n    else\n      2\n    end\n  end\nend\n",
    ]

    sources.each do |source|
      result = parse_source_span_probe(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported)
      result.tree.should be_nil
    end
  end

  it "preserves pinned equality-over-relational precedence in nominal methods" do
    tree, root = parse_source_span_method_expression("1 < 2 == true")
    root.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    root.name.should eq("<")
    right = tree.resolve(root.children.last)
    right.name.should eq("==")

    tree, root = parse_source_span_method_expression("1 == 2 < 3")
    root.name.should eq("<")
    left = tree.resolve(root.children.first)
    left.name.should eq("==")
  end

  it "constructs the typed UInt64 literal through the nominal expression parser" do
    source = "class Probe\n  def value\n    9_223_372_036_854_775_808_u64\n  end\nend\n"
    result = parse_source_span_probe(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    literal = tree.nodes.find(&.kind.number_literal?).not_nil!
    payload = literal.integer_literal.not_nil!
    payload.kind.should eq(AdamasV2::IntegerLiteralKind::DecimalUInt64)
    payload.value.should eq(9_223_372_036_854_775_808_u64)
    payload.value.should be_a(UInt64)
    payload.raw_spelling.should eq("9_223_372_036_854_775_808_u64")
    literal.value.should eq("9223372036854775808")
    literal.span.end_byte.should eq(literal.span.start_byte + payload.raw_spelling.bytesize.to_i64)
    String.new(result.revision.bytes[literal.span.start_byte.to_i...literal.span.end_byte.to_i]).should eq(payload.raw_spelling)
  end

  it "keeps rejected and valid-but-deferred UInt64 neighbors tree-free" do
    ["01_u64", "0_0_u64", "1__0_u64", "1__u64", "18_446_744_073_709_551_616_u64"].each do |source|
      result = parse_source_span_probe(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected)
      result.tree.should be_nil
    end

    ["1u64", "+1_u64", "0x1_u64", "18_446_744_073_709_551_615"].each do |source|
      result = parse_source_span_probe(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported)
      result.tree.should be_nil
    end

    ["-1_u64", "1_U64", "0_u64x", "0_u64 x"].each do |source|
      result = parse_source_span_probe(source)
      result.status.should_not eq(AdamasV2::ParseStatus::Complete)
      result.tree.should be_nil
    end
  end

  it "validates semicolon-separated block controls in nominal methods" do
    source = "class Probe\n  def value\n    if true; 1; end\n  end\nend\n"
    parsed = parse_source_span_probe(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = parsed.tree.not_nil!
    control = tree.nodes.find(&.kind.if?).not_nil!
    control.end_span.should_not be_nil
    control.span.end_byte.should eq(control.end_span.not_nil!.end_byte)
    tree.resolve(control.children[0]).kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    tree.resolve(control.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    tree.resolve(control.children[2]).kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
  end
end
