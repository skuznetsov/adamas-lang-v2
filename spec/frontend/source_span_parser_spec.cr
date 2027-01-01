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

private def parse_source_span_probe(
  source : String,
  budget : AdamasV2::ParseBudget = AdamasV2::ParseBudget.new,
) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("source-span-parser-boundary", "mem://source-span/parser-boundary", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision, budget).parse
end

private def source_span_parser_assert_nominal_name_path(
  tree : AdamasV2::SyntaxTree,
  owner : AdamasV2::SyntaxNode,
  expected_names : Array(String),
) : Nil
  owner.children.should_not be_empty
  path = tree.resolve(owner.children.first)
  path.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
  path.path_is_absolute.should be_false
  path.children.size.should eq(expected_names.size)
  path.span.validate_for!(tree.revision)

  names = [] of String
  path.children.each_with_index do |segment_ref, index|
    segment = tree.resolve(segment_ref)
    segment.kind.should eq(AdamasV2::SyntaxNodeKind::PathSegment)
    segment.name.should_not be_nil
    name = segment.name.not_nil!
    names << name
    segment.span.validate_for!(tree.revision)
    String.new(tree.revision.bytes[segment.span.start_byte.to_i...segment.span.end_byte.to_i]).should eq(
      expected_names[index]
    )
  end
  names.should eq(expected_names)
  String.new(tree.revision.bytes[path.span.start_byte.to_i...path.span.end_byte.to_i]).should eq(
    expected_names.join("::")
  )
end

private def reject_forged_nilable_type(
  source : String,
  child_kind : AdamasV2::SyntaxNodeKind = AdamasV2::SyntaxNodeKind::Path,
  child_start : Int64 = 0_i64,
  child_end : Int64 = 1_i64,
  node_start : Int64 = 0_i64,
  node_end : Int64 = source.bytesize.to_i64,
  include_child : Bool = true,
  name : String? = nil,
  value : String? = nil,
  call_form : AdamasV2::CallForm? = nil,
) : Nil
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("forged-nilable-type", "mem://source-span/forged-nilable-type", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "forged-nilable-type-tree")
  span = ->(start_byte : Int64, end_byte : Int64) { AdamasV2::SourceSpan.new(revision, start_byte, end_byte) }
  nodes = [] of AdamasV2::SyntaxNode
  children = [] of AdamasV2::NodeRef

  if include_child
    if child_kind.path?
      segment_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
      nodes << AdamasV2::SyntaxNode.new(
        segment_ref,
        AdamasV2::SyntaxNodeKind::PathSegment,
        span.call(child_start, child_end),
        "A",
        nil,
        [] of AdamasV2::NodeRef
      )
      path_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
      nodes << AdamasV2::SyntaxNode.new(
        path_ref,
        AdamasV2::SyntaxNodeKind::Path,
        span.call(child_start, child_end),
        nil,
        nil,
        [segment_ref]
      )
      children << path_ref
    else
      child_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
      nodes << AdamasV2::SyntaxNode.new(
        child_ref,
        child_kind,
        span.call(child_start, child_end),
        "A",
        nil,
        [] of AdamasV2::NodeRef
      )
      children << child_ref
    end
  end

  node_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  nodes << AdamasV2::SyntaxNode.new(
    node_ref,
    AdamasV2::SyntaxNodeKind::NilableType,
    span.call(node_start, node_end),
    name,
    value,
    children,
    call_form
  )

  expect_raises(ArgumentError) do
    AdamasV2::SyntaxTree.new(revision, arena, node_ref, nodes)
  end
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

private def reject_forged_read_instance_var(
  source : String,
  receiver_kind : AdamasV2::SyntaxNodeKind = AdamasV2::SyntaxNodeKind::Var,
  receiver_start : Int64 = 0_i64,
  receiver_end : Int64 = 1_i64,
  receiver_name : String? = "x",
  read_name : String = "@field",
  name_start : Int64 = 2_i64,
  name_end : Int64 = 8_i64,
  include_name_span : Bool = true,
  call_form : AdamasV2::CallForm? = nil,
  path_is_absolute : Bool = false,
  is_struct : Bool = false,
  is_abstract : Bool = false,
  visibility : AdamasV2::DeclarationVisibility? = nil,
  include_end_span : Bool = false,
  end_span_start : Int64 = 8_i64,
  end_span_end : Int64 = 8_i64,
  read_start : Int64 = 0_i64,
  read_end : Int64 = 8_i64,
  child_count : Int32 = 1,
  value : String? = nil,
) : Nil
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("forged-read-instance-var", "mem://source-span/forged-read-instance-var", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "forged-read-instance-var-tree")
  span = ->(start_byte : Int64, end_byte : Int64) { AdamasV2::SourceSpan.new(revision, start_byte, end_byte) }
  nodes = [] of AdamasV2::SyntaxNode
  child_refs = [] of AdamasV2::NodeRef

  if child_count > 0
    receiver_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    nodes << AdamasV2::SyntaxNode.new(
      receiver_ref,
      receiver_kind,
      span.call(receiver_start, receiver_end),
      receiver_name,
      nil,
      [] of AdamasV2::NodeRef
    )
    child_refs << receiver_ref
  end
  if child_count > 1
    extra_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    nodes << AdamasV2::SyntaxNode.new(
      extra_ref,
      AdamasV2::SyntaxNodeKind::Var,
      span.call(1_i64, 2_i64),
      "extra",
      nil,
      [] of AdamasV2::NodeRef
    )
    child_refs << extra_ref
  end

  read_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  read = AdamasV2::SyntaxNode.new(
    read_ref,
    AdamasV2::SyntaxNodeKind::ReadInstanceVar,
    span.call(read_start, read_end),
    read_name,
    value,
    child_refs,
    call_form,
    include_name_span ? span.call(name_start, name_end) : nil,
    path_is_absolute,
    is_struct,
    is_abstract,
    visibility,
    include_end_span ? span.call(end_span_start, end_span_end) : nil
  )
  nodes << read

  expect_raises(ArgumentError) do
    AdamasV2::SyntaxTree.new(revision, arena, read_ref, nodes)
  end
end

describe "SourceSpan whole-unit syntax contract" do
  it "admits pin-accepted receiver-qualified instance-variable reads" do
    fixture = JSON.parse(File.read("spec/frontend/fixtures/parser_source_span_receiver_ivar/read_and_chain.json"))
    source = fixture["source"].as_s
    Digest::SHA256.hexdigest(source).should eq(fixture["source_sha256"].as_s)
    fixture["pin"]["commit"].as_s.should eq("73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef")
    fixture["pin"]["parse_status"].as_s.should eq("accepted")
    fixture["pin"]["read_nodes"].as_a.map { |node| node["kind"].as_s }.should contain("Crystal::ReadInstanceVar")

    parsed = parse_source_span_probe(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    parsed.tree.should_not be_nil
  end

  it "preserves receiver-read topology, UTF-8 byte spans, CRLF locations, and suffix calls" do
    fixture = JSON.parse(File.read("spec/frontend/fixtures/parser_source_span_receiver_ivar/read_and_chain.json"))
    source = fixture["source"].as_s
    result = parse_source_span_probe(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    reads = tree.nodes.select(&.kind.read_instance_var?)
    reads.size.should eq(4)

    first = reads.find { |node| node.name == "@café" }.not_nil!
    first.name_span.should_not be_nil
    String.new(result.revision.bytes[first.name_span.not_nil!.start_byte.to_i...first.name_span.not_nil!.end_byte.to_i]).should eq("@café")
    first.span.start_byte.should eq(tree.resolve(first.children.first).span.start_byte)
    first.span.end_byte.should eq(first.name_span.not_nil!.end_byte)

    repeated = reads.find { |node| node.name == "@next" }.not_nil!
    nested = tree.resolve(repeated.children.first)
    nested.kind.should eq(AdamasV2::SyntaxNodeKind::ReadInstanceVar)
    nested.name.should eq("@field")
    repeated.span.start_byte.should eq(nested.span.start_byte)
    repeated.span.end_byte.should eq(repeated.name_span.not_nil!.end_byte)

    method_call = tree.nodes.find { |node| node.kind.call? && node.name == "existing_method" }.not_nil!
    method_call.call_form.should eq(AdamasV2::CallForm::Receiver)
    tree.resolve(method_call.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::ReadInstanceVar)

    prefix = String.new(result.revision.bytes[0...first.span.start_byte.to_i])
    first_line = prefix.count('\n') + 1
    first_column = prefix.split('\n').last.not_nil!.size + 1
    first_line.should eq(3)
    first_column.should eq(5)
  end

  it "admits shared nilable paths with byte-exact repeated and horizontal suffix spans" do
    source = "# π\r\ndef f(value : String ?) : T\t?\r\n  value\r\nend\r\n"
    result = parse_source_span_probe(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    signature = tree.resolve(tree.resolve(tree.root).children.first)
    parameter = tree.resolve(signature.children.first)
    parameter_type = tree.resolve(parameter.children.first)
    parameter_type.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    parameter_start = source[0...source.index("String ?").not_nil!].bytesize.to_i64
    parameter_type.span.start_byte.should eq(parameter_start)
    parameter_type.span.end_byte.should eq(parameter_start + "String ?".bytesize.to_i64)
    String.new(result.revision.bytes[parameter_type.span.start_byte.to_i...parameter_type.span.end_byte.to_i]).should eq("String ?")

    result_type = tree.resolve(signature.children.last)
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    result_start = source[0...source.index("T\t?").not_nil!].bytesize.to_i64
    result_type.span.start_byte.should eq(result_start)
    result_type.span.end_byte.should eq(result_start + "T\t?".bytesize.to_i64)
    String.new(result.revision.bytes[result_type.span.start_byte.to_i...result_type.span.end_byte.to_i]).should eq("T\t?")

    nominal_source = "class Box\n  @value : String\n  @global : ::Root::Cell??\n  def read(value : Foo::Bar??) : ::Root::Cell?\n    value\n  end\n  def get : ::Root::Cell?\n    1\n  end\nend\n"
    nominal = parse_source_span_probe(nominal_source)
    nominal.status.should eq(AdamasV2::ParseStatus::Complete), nominal.issue.try(&.message)
    nominal_tree = nominal.tree.not_nil!
    nominal_type_declaration = nominal_tree.nodes.find do |node|
      node.kind.type_declaration? && nominal_tree.resolve(node.children.last).kind.nilable_type?
    end.not_nil!
    nominal_tree.resolve(nominal_type_declaration.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    nominal_method = nominal_tree.nodes.find { |node| node.kind.method_def? && node.name == "read" }.not_nil!
    method_signature = nominal_tree.resolve(nominal_method.children.first)
    method_parameter = nominal_tree.resolve(method_signature.children.first)
    method_parameter_type = nominal_tree.resolve(method_parameter.children.first)
    method_parameter_type.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    method_result_type = nominal_tree.resolve(method_signature.children.last)
    method_result_type.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    no_parens = nominal_tree.nodes.find { |node| node.kind.method_def? && node.name == "get" }.not_nil!
    no_parens_signature = nominal_tree.resolve(no_parens.children.first)
    nominal_tree.resolve(no_parens_signature.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    nominal_tree.nodes.each { |node| node.span.validate_for!(nominal.revision) }
  end

  it "reports a missing ternary true arm at the semicolon after Foo?" do
    legacy_question_source = "class Box\n  def value : T?\n    Foo?; 1\n  end\nend\n"
    legacy_question = parse_source_span_probe(legacy_question_source)
    legacy_question.status.should eq(AdamasV2::ParseStatus::Unsupported)
    legacy_question.tree.should be_nil
    legacy_question.root.should be_nil
    legacy_question_issue = legacy_question.issue.not_nil!
    legacy_question_issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    semicolon_start = legacy_question_source.index(";").not_nil!.to_i64
    legacy_question_issue.range.start_byte.should eq(semicolon_start)
    legacy_question_issue.range.end_byte.should eq(semicolon_start + 1)
    legacy_question_source.byte_slice(semicolon_start.to_i32, 1).should eq(";")
  end

  it "admits a nullable root result with an exact Symbol body span" do
    source = "def value() : ::Root::Cell?\n  :foo\nend\n"
    result = parse_source_span_probe(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    definition = tree.nodes.find { |node| node.kind.function_def? && node.name == "value" }.not_nil!
    definition.children.size.should eq(2)
    signature = tree.resolve(definition.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionSignature)
    signature.children.size.should eq(1)
    result_type = tree.resolve(signature.children.first)
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    result_type.children.size.should eq(1)
    result_path = tree.resolve(result_type.children.first)
    result_path.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    String.new(
      result.revision.bytes[result_path.span.start_byte.to_i...result_path.span.end_byte.to_i]
    ).should eq("::Root::Cell")
    String.new(
      result.revision.bytes[result_type.span.start_byte.to_i...result_type.span.end_byte.to_i]
    ).should eq("::Root::Cell?")

    body = tree.resolve(definition.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionBody)
    body.children.size.should eq(1)
    symbol = tree.resolve(body.children.first)
    symbol.kind.should eq(AdamasV2::SyntaxNodeKind::SymbolLiteral)
    symbol.children.should be_empty
    symbol_start = source.index(":foo").not_nil!.to_i64
    symbol.span.validate_for!(result.revision)
    symbol.span.start_byte.should eq(symbol_start)
    symbol.span.end_byte.should eq(symbol_start + ":foo".bytesize)
    String.new(
      result.revision.bytes[symbol.span.start_byte.to_i...symbol.span.end_byte.to_i]
    ).should eq(":foo")
  end

  it "does not admit nullable suffixes across newline or comment-newline gaps" do
    sources = [
      "def f(value : String\n?) : String\n  value\nend\n",
      "def f(value : String # gap\n?) : String\n  value\nend\n",
    ]
    sources.each do |source|
      result = parse_source_span_probe(source)
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), source
      result.tree.should be_nil
      result.root.should be_nil
    end
  end

  it "admits the deepest typed-function nullable chain below the default AST depth limit" do
    AdamasV2::ParseBudget.new.max_ast_depth.should eq(256)
    source_for = ->(count : Int32) do
      "def f(value : T#{"?" * count}) : Int32\n  value\nend\n"
    end
    lower = 0
    upper = 257
    while upper - lower > 1
      middle = (lower + upper) // 2
      result = parse_source_span_probe(source_for.call(middle))
      if result.status.complete?
        lower = middle
      else
        result.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
        result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::AstDepthLimit)
        result.tree.should be_nil
        upper = middle
      end
    end

    legal = parse_source_span_probe(source_for.call(lower))
    legal.status.should eq(AdamasV2::ParseStatus::Complete)
    legal.tree.not_nil!.nodes.count(&.kind.nilable_type?).should eq(lower)
    lower.should eq(251)

    first_over = parse_source_span_probe(source_for.call(upper))
    first_over.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    first_over.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::AstDepthLimit)
    first_over.tree.should be_nil
    upper.should eq(lower + 1)
    upper.should eq(252)
  end

  it "rejects forged nilable nodes with wrong child, suffix, gap, span, or metadata" do
    reject_forged_nilable_type("A ?", child_kind: AdamasV2::SyntaxNodeKind::Var)
    reject_forged_nilable_type("A ", node_end: 2_i64)
    reject_forged_nilable_type("A\n?", node_end: 3_i64)
    reject_forged_nilable_type("A #comment\n?", node_end: 12_i64)
    reject_forged_nilable_type(" A?", child_start: 1_i64, child_end: 2_i64, node_start: 0_i64, node_end: 3_i64)
    reject_forged_nilable_type("A ?", include_child: false)
    reject_forged_nilable_type("A ?", call_form: AdamasV2::CallForm::Receiver)
    reject_forged_nilable_type("A ?", name: "bad")
    reject_forged_nilable_type("A ?", value: "bad")
  end

  it "keeps valid-but-excluded spellings and malformed postfix forms tree-free" do
    sources = [
      "class Probe\n  def value\n    receiver.@_field\n  end\nend\n",
      "class Probe\n  def value\n    receiver\n      .@field\n  end\nend\n",
      "class Probe\n  def value\n    receiver.\n      @field\n  end\nend\n",
      "class Probe\n  def value\n    receiver # hidden\n      .@field\n  end\nend\n",
      "class Probe\n  def value\n    receiver. # hidden\n      @field\n  end\nend\n",
      "class Probe\n  def value\n    receiver.@field = 1\n  end\nend\n",
      "class Probe\n  def value\n    receiver.\n  end\nend\n",
      "class Probe\n  def value\n    receiver.@\n  end\nend\n",
    ]
    sources.each do |source|
      result = parse_source_span_probe(source)
      result.status.should_not eq(AdamasV2::ParseStatus::Complete)
      result.tree.should be_nil
      result.root.should be_nil
    end
  end

  it "reads an instance variable whose name starts with an uppercase letter" do
    result = parse_source_span_probe("class Probe\n  def value\n    receiver.@Field\n  end\nend\n")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.tree.not_nil!.nodes.find(&.kind.read_instance_var?).not_nil!.name.should eq("@Field")
  end

  it "rejects forged non-expression, empty, malformed-span, hidden-dot, and metadata read nodes" do
    reject_forged_read_instance_var(
      "X.@field", AdamasV2::SyntaxNodeKind::PathSegment, receiver_name: "X"
    )
    reject_forged_read_instance_var(
      ".@field", AdamasV2::SyntaxNodeKind::NominalBody,
      receiver_start: 0_i64, receiver_end: 0_i64, receiver_name: nil,
      name_start: 1_i64, name_end: 7_i64, read_end: 7_i64
    )
    reject_forged_read_instance_var(
      ".@field", receiver_start: 0_i64, receiver_end: 0_i64, name_start: 1_i64, name_end: 7_i64,
      read_end: 7_i64
    )
    reject_forged_read_instance_var("x.@field", read_name: "@other")
    reject_forged_read_instance_var("x.@field", read_end: 7_i64)
    reject_forged_read_instance_var("x.@field", include_name_span: false)
    reject_forged_read_instance_var("x.@field", name_start: 1_i64, name_end: 7_i64)
    reject_forged_read_instance_var("x @field", name_start: 2_i64, name_end: 8_i64)
    reject_forged_read_instance_var("x # hidden\n.@field", name_start: 12_i64, name_end: 18_i64, read_end: 18_i64)
    reject_forged_read_instance_var("x.@field", child_count: 0)
    reject_forged_read_instance_var("x.@field", child_count: 2)
    reject_forged_read_instance_var("x.@field", value: "unrelated")
    reject_forged_read_instance_var("x.@field", call_form: AdamasV2::CallForm::Receiver)
    reject_forged_read_instance_var("x.@field", path_is_absolute: true)
    reject_forged_read_instance_var("x.@field", is_struct: true)
    reject_forged_read_instance_var("x.@field", is_abstract: true)
    reject_forged_read_instance_var("x.@field", visibility: AdamasV2::DeclarationVisibility::Private)
    reject_forged_read_instance_var("x.@field", include_end_span: true)
  end

  it "rejects a nonempty independently valid NominalBody as a read receiver" do
    source = "x.foo.@field"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("forged-nominal-body-read", "mem://source-span/forged-nominal-body-read", "root"),
      source.to_slice
    )
    arena = AdamasV2::ArenaId.create(revision, "forged-nominal-body-read-tree")
    span = ->(start_byte : Int64, end_byte : Int64) { AdamasV2::SourceSpan.new(revision, start_byte, end_byte) }
    var_ref = AdamasV2::NodeRef.new(arena, 0_i64)
    call_ref = AdamasV2::NodeRef.new(arena, 1_i64)
    body_ref = AdamasV2::NodeRef.new(arena, 2_i64)
    nodes = [
      AdamasV2::SyntaxNode.new(var_ref, AdamasV2::SyntaxNodeKind::Var, span.call(0_i64, 1_i64), "x", nil, [] of AdamasV2::NodeRef),
      AdamasV2::SyntaxNode.new(
        call_ref, AdamasV2::SyntaxNodeKind::Call, span.call(0_i64, 5_i64), "foo", nil, [var_ref],
        AdamasV2::CallForm::Receiver, span.call(2_i64, 5_i64)
      ),
      AdamasV2::SyntaxNode.new(body_ref, AdamasV2::SyntaxNodeKind::NominalBody, span.call(0_i64, 5_i64), nil, nil, [call_ref]),
    ]
    AdamasV2::SyntaxTree.new(revision, arena, body_ref, nodes).root.should eq(body_ref)

    read_ref = AdamasV2::NodeRef.new(arena, 3_i64)
    nodes << AdamasV2::SyntaxNode.new(
      read_ref, AdamasV2::SyntaxNodeKind::ReadInstanceVar, span.call(0_i64, 12_i64), "@field", nil, [body_ref],
      name_span: span.call(6_i64, 12_i64)
    )
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, arena, read_ref, nodes)
    end
  end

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

  it "accepts a receiver method with an empty parenthesized parameter list" do
    source = "class Probe\n  def self.issue() : Int32\n    1\n  end\nend\n"
    result = parse_source_span_probe(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    method.children.size.should eq(3)
    tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    signature = tree.resolve(method.children[1])
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.children.size.should eq(1)
    signature_start = source.index("() : Int32").not_nil!.to_i64
    signature.span.start_byte.should eq(signature_start)
    signature.span.end_byte.should eq(signature_start + "() : Int32".bytesize)
    String.new(result.revision.bytes[signature.span.start_byte.to_i...signature.span.end_byte.to_i]).should eq("() : Int32")
    result_type = tree.resolve(signature.children.first)
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    String.new(result.revision.bytes[result_type.span.start_byte.to_i...result_type.span.end_byte.to_i]).should eq("Int32")
  end

  it "accepts a receiver method with a typed parameter and explicit result" do
    source = "class Probe\n  def self.issue(x : Int32) : Int32\n    x\n  end\nend\n"
    result = parse_source_span_probe(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    method.children.size.should eq(3)
    tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    signature = tree.resolve(method.children[1])
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.children.size.should eq(2)
    signature_start = source.index("(x : Int32) : Int32").not_nil!.to_i64
    signature.span.start_byte.should eq(signature_start)
    signature.span.end_byte.should eq(signature_start + "(x : Int32) : Int32".bytesize)
    String.new(result.revision.bytes[signature.span.start_byte.to_i...signature.span.end_byte.to_i]).should eq("(x : Int32) : Int32")

    parameter = tree.resolve(signature.children.first)
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    parameter.name.should eq("x")
    restriction = tree.resolve(parameter.children.first)
    restriction.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    String.new(result.revision.bytes[restriction.span.start_byte.to_i...restriction.span.end_byte.to_i]).should eq("Int32")
    result_type = tree.resolve(signature.children.last)
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    String.new(result.revision.bytes[result_type.span.start_byte.to_i...result_type.span.end_byte.to_i]).should eq("Int32")
  end

  it "keeps a non-self qualified receiver unsupported" do
    source = "class Probe\n  def A.issue : Int32\n    1\n  end\nend\n"
    result = parse_source_span_probe(source)
    result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    result.tree.should be_nil
    result.root.should be_nil
  end

  it "admits ordinary body self as a Var distinct from SelfType" do
    [
      "class Probe\n  def issue\n    self\n  end\nend\n",
      "class A\n  def value\n    self\n  end\nend\n",
    ].each do |source|
      result = parse_source_span_probe(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      self_values = tree.nodes.select { |node| node.kind.var? && node.name == "self" }
      self_values.size.should eq(1)
      self_value = self_values.first
      self_value.span.validate_for!(result.revision)
      String.new(result.revision.bytes[self_value.span.start_byte.to_i...self_value.span.end_byte.to_i]).should eq("self")
      tree.nodes.count(&.kind.self_type?).should eq(0)
    end
  end

  it "admits a private nominal self method without a result restriction" do
    source = "class Probe\n  private def self.issue\n    1\n  end\nend\n"
    result = parse_source_span_probe(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    methods = tree.nodes.select { |node| node.kind.method_def? && node.name == "issue" }
    methods.size.should eq(1)
    method = methods.first
    method.children.size.should eq(3)
    method.name_span.not_nil!.validate_for!(result.revision)
    method.name_span.not_nil!.start_byte.should eq(source.index("issue").not_nil!.to_i64)
    String.new(result.revision.bytes[method.name_span.not_nil!.start_byte.to_i...method.name_span.not_nil!.end_byte.to_i]).should eq("issue")
    method_start = source.index("def self.issue").not_nil!.to_i64
    method.span.start_byte.should eq(method_start)
    method_text = String.new(result.revision.bytes[method.span.start_byte.to_i...method.span.end_byte.to_i])
    method_text.should eq("def self.issue\n    1\n  end")

    receiver = tree.resolve(method.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    receiver.span.validate_for!(result.revision)
    String.new(result.revision.bytes[receiver.span.start_byte.to_i...receiver.span.end_byte.to_i]).should eq("self")
    signature = tree.resolve(method.children[1])
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.children.should be_empty
    body = tree.resolve(method.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    body.children.size.should eq(1)
    value = tree.resolve(body.children.first)
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    value.value.should eq("1")
    value.span.validate_for!(result.revision)
    value.span.start_byte.should eq(source.index("1").not_nil!.to_i64)
    value.span.end_byte.should eq(value.span.start_byte + 1)
    String.new(result.revision.bytes[value.span.start_byte.to_i...value.span.end_byte.to_i]).should eq("1")

    wrappers = tree.nodes.select do |node|
      node.kind.visibility_modifier? && node.children == [method.ref]
    end
    wrappers.size.should eq(1)
    wrapper = wrappers.first
    wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
    wrapper.span.validate_for!(result.revision)
    wrapper.span.start_byte.should eq(source.index("private").not_nil!.to_i64)
    wrapper_text = String.new(result.revision.bytes[wrapper.span.start_byte.to_i...wrapper.span.end_byte.to_i])
    wrapper_text.should start_with("private")

    parents = Array(Int32).new(tree.nodes.size, -1)
    tree.nodes.each_with_index do |parent, parent_index|
      parent.children.each { |child| parents[child.index.to_i32] = parent_index.to_i32 }
    end
    wrapper_parent_index = parents[wrapper.ref.index.to_i32]
    wrapper_parent_index.should be >= 0
    nominal_body = tree.nodes[wrapper_parent_index]
    nominal_body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    nominal_body.children.should contain(wrapper.ref)
    owner_index = parents[wrapper_parent_index]
    owner_index.should be >= 0
    owner = tree.nodes[owner_index]
    owner.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    owner.children.last.should eq(nominal_body.ref)
  end

  it "admits an unqualified method Self result" do
    self_result_source = "class Probe\n  def issue : self\n    1\n  end\nend\n"
    self_result = parse_source_span_probe(self_result_source)
    self_result.status.should eq(AdamasV2::ParseStatus::Complete), self_result.issue.try(&.message)
    self_tree = self_result.tree.not_nil!
    self_method = self_tree.nodes.find { |node| node.kind.method_def? && node.name == "issue" }.not_nil!
    self_signature = self_tree.resolve(self_method.children.first)
    self_type = self_tree.resolve(self_signature.children.last)
    self_type.kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    self_type.value.should eq("self")
    self_type.children.should be_empty
    String.new(self_result.revision.bytes[self_type.span.start_byte.to_i...self_type.span.end_byte.to_i]).should eq("self")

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

  it "rejects malformed logical And and preserves the admitted function expression route" do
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

    and_assignment_source = "class Probe\n  def truth\n    @@flag &&= false\n  end\nend\n"
    and_assignment = parse_source_span_probe(and_assignment_source)
    and_assignment.status.should eq(AdamasV2::ParseStatus::Complete), and_assignment.issue.try(&.message)
    and_assignment.issue.should be_nil
    and_assignment_tree = and_assignment.tree.not_nil!
    and_assignment_write = and_assignment_tree.nodes.find(&.kind.op_assign?).not_nil!
    and_assignment_write.name.should eq("&&")
    and_assignment_write.children.size.should eq(2)
    and_assignment_target = and_assignment_tree.resolve(and_assignment_write.children.first)
    and_assignment_target.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
    and_assignment_target.name.should eq("@@flag")
    and_assignment_value = and_assignment_tree.resolve(and_assignment_write.children.last)
    and_assignment_value.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    and_assignment_value.value.should eq("false")
    operator_start = and_assignment_source.index("&&=").not_nil!.to_i64
    operator_span = and_assignment_write.name_span.not_nil!
    operator_span.start_byte.should eq(operator_start)
    operator_span.end_byte.should eq(operator_start + 3_i64)

    function_scalar_control = parse_source_span_probe("def truth() : Bool\n  true\nend\n")
    function_scalar_control.status.should eq(AdamasV2::ParseStatus::Complete)
    function_scalar_control.tree.should_not be_nil

    deferred_function = parse_source_span_probe("def truth() : Bool\n  true && false\nend\n")
    deferred_function.status.should eq(AdamasV2::ParseStatus::Complete), deferred_function.issue.try(&.message)
    deferred_function_tree = deferred_function.tree.not_nil!
    function_body = deferred_function_tree.nodes.find(&.kind.function_body?).not_nil!
    function_body.children.size.should eq(1)
    deferred_function_root = deferred_function_tree.resolve(function_body.children.first)
    deferred_function_root.kind.should eq(AdamasV2::SyntaxNodeKind::And)
    deferred_function_root.children.size.should eq(2)
    deferred_function_left = deferred_function_tree.resolve(deferred_function_root.children[0])
    deferred_function_left.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    deferred_function_left.value.should eq("true")
    deferred_function_right = deferred_function_tree.resolve(deferred_function_root.children[1])
    deferred_function_right.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    deferred_function_right.value.should eq("false")
    deferred_function_root.span.start_byte.should eq("def truth() : Bool\n  ".bytesize)
    deferred_function_root.span.end_byte.should eq(deferred_function_root.span.start_byte + "true && false".bytesize)
    String.new(deferred_function.revision.bytes[deferred_function_root.span.start_byte.to_i...deferred_function_root.span.end_byte.to_i]).should eq("true && false")

    untyped_receiver_source = "class Probe\n  def self.truth\n    true && false\n  end\nend\n"
    untyped_receiver = parse_source_span_probe(untyped_receiver_source)
    untyped_receiver.status.should eq(AdamasV2::ParseStatus::Complete), untyped_receiver.issue.try(&.message)
    untyped_receiver.issue.should be_nil

    untyped_receiver_tree = untyped_receiver.tree.not_nil!
    untyped_receiver_method = untyped_receiver_tree.nodes.find do |node|
      node.kind.method_def? && node.name == "truth"
    end.not_nil!
    untyped_receiver_method.children.size.should eq(3)
    method_span = untyped_receiver_method.span
    String.new(untyped_receiver_tree.revision.bytes[method_span.start_byte.to_i...method_span.end_byte.to_i]).should eq(
      "def self.truth\n    true && false\n  end"
    )
    untyped_receiver_node = untyped_receiver_tree.resolve(untyped_receiver_method.children[0])
    untyped_receiver_node.kind.method_self_receiver?.should be_true
    untyped_receiver_text = String.new(
      untyped_receiver_tree.revision.bytes[untyped_receiver_node.span.start_byte.to_i...untyped_receiver_node.span.end_byte.to_i]
    )
    untyped_receiver_text.should eq("self")
    untyped_receiver_method.name_span.should_not be_nil
    name_span = untyped_receiver_method.name_span.not_nil!
    String.new(untyped_receiver_tree.revision.bytes[name_span.start_byte.to_i...name_span.end_byte.to_i]).should eq("truth")

    untyped_receiver_signature = untyped_receiver_tree.resolve(untyped_receiver_method.children[1])
    untyped_receiver_signature.kind.method_signature?.should be_true
    untyped_receiver_signature.children.should be_empty
    untyped_receiver_body = untyped_receiver_tree.resolve(untyped_receiver_method.children[2])
    untyped_receiver_body.kind.method_body?.should be_true
    untyped_receiver_body.children.size.should eq(1)
    untyped_receiver_and = untyped_receiver_tree.resolve(untyped_receiver_body.children.first)
    untyped_receiver_and.kind.should eq(AdamasV2::SyntaxNodeKind::And)
    untyped_receiver_and.children.size.should eq(2)
    untyped_receiver_left = untyped_receiver_tree.resolve(untyped_receiver_and.children[0])
    untyped_receiver_left.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    untyped_receiver_left.value.should eq("true")
    untyped_receiver_right = untyped_receiver_tree.resolve(untyped_receiver_and.children[1])
    untyped_receiver_right.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    untyped_receiver_right.value.should eq("false")
    expression_start = untyped_receiver_source.index("true && false").not_nil!.to_i64
    untyped_receiver_and.span.start_byte.should eq(expression_start)
    untyped_receiver_and.span.end_byte.should eq(expression_start + "true && false".bytesize.to_i64)
    String.new(
      untyped_receiver_tree.revision.bytes[
        untyped_receiver_and.span.start_byte.to_i...untyped_receiver_and.span.end_byte.to_i,
      ]
    ).should eq("true && false")
    String.new(
      untyped_receiver_tree.revision.bytes[
        untyped_receiver_left.span.start_byte.to_i...untyped_receiver_left.span.end_byte.to_i,
      ]
    ).should eq("true")
    String.new(
      untyped_receiver_tree.revision.bytes[
        untyped_receiver_right.span.start_byte.to_i...untyped_receiver_right.span.end_byte.to_i,
      ]
    ).should eq("false")

    class_owner = untyped_receiver_tree.nodes.find(&.kind.class_def?).not_nil!
    class_owner.children.size.should eq(2)
    source_span_parser_assert_nominal_name_path(untyped_receiver_tree, class_owner, ["Probe"])
    class_owner.span.validate_for!(untyped_receiver.revision)
    String.new(
      untyped_receiver.revision.bytes[class_owner.span.start_byte.to_i...class_owner.span.end_byte.to_i]
    ).should eq("class Probe\n  def self.truth\n    true && false\n  end\nend")
    nominal_body = untyped_receiver_tree.resolve(class_owner.children.last)
    nominal_body.kind.nominal_body?.should be_true
    nominal_body.children.should eq([untyped_receiver_method.ref])
    class_owner.children.last.should eq(nominal_body.ref)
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

  it "admits generic receiver-free nominal method types and exact Self results" do
    parameter_source = "class Probe\n  def value(x : Array(Int32))\n    x\n  end\nend\n"
    parameter_result = parse_source_span_probe(parameter_source)
    parameter_result.status.should eq(AdamasV2::ParseStatus::Complete), parameter_result.issue.try(&.message)
    parameter_tree = parameter_result.tree.not_nil!
    parameter = parameter_tree.nodes.find(&.kind.method_parameter?).not_nil!
    parameter_type = parameter_tree.resolve(parameter.children.first)
    parameter_type.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    String.new(parameter_result.revision.bytes[parameter_type.span.start_byte.to_i...parameter_type.span.end_byte.to_i]).should eq("Array(Int32)")

    result_source = "class Probe\n  def value : Array(Int32)\n    1\n  end\nend\n"
    result = parse_source_span_probe(result_source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "value" }.not_nil!
    signature = tree.resolve(method.children.first)
    result_type = tree.resolve(signature.children.last)
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    String.new(result.revision.bytes[result_type.span.start_byte.to_i...result_type.span.end_byte.to_i]).should eq("Array(Int32)")

    self_result = parse_source_span_probe("class Probe\n  def value : self\n    1\n  end\nend\n")
    self_result.status.should eq(AdamasV2::ParseStatus::Complete), self_result.issue.try(&.message)
    self_tree = self_result.tree.not_nil!
    self_method = self_tree.nodes.find { |node| node.kind.method_def? && node.name == "value" }.not_nil!
    self_signature = self_tree.resolve(self_method.children.first)
    self_type = self_tree.resolve(self_signature.children.last)
    self_type.kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    self_type.value.should eq("self")
    self_type.children.should be_empty
    String.new(self_result.revision.bytes[self_type.span.start_byte.to_i...self_type.span.end_byte.to_i]).should eq("self")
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

  it "admits the common Self type in parameter and result slots across existing method owners" do
    accepted_sources = [
      {"ordinary method", "class A\n  def value(other : self) : self\n    other\n  end\nend\n", AdamasV2::SyntaxNodeKind::MethodDef, AdamasV2::SyntaxNodeKind::MethodParameter},
      {"self receiver", "class A\n  def self.value(other : self) : self\n    other\n  end\nend\n", AdamasV2::SyntaxNodeKind::MethodDef, AdamasV2::SyntaxNodeKind::MethodParameter},
      {"visibility wrapper", "class A\n  private def value(other : self) : self\n    other\n  end\nend\n", AdamasV2::SyntaxNodeKind::MethodDef, AdamasV2::SyntaxNodeKind::MethodParameter},
      {"ivar parameter", "class A\n  def value(@other : self) : self\n    @other\n  end\nend\n", AdamasV2::SyntaxNodeKind::MethodDef, AdamasV2::SyntaxNodeKind::InstanceVariableParameter},
      {"top-level function", "def value(other : self) : self\n  other\nend\n", AdamasV2::SyntaxNodeKind::FunctionDef, AdamasV2::SyntaxNodeKind::Parameter},
    ]
    accepted_sources.each do |label, source, owner_kind, formal_kind|
      result = parse_source_span_probe(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      tree.nodes.count(&.kind.self_type?).should eq(2), label
      owner = tree.nodes.find { |node| node.kind == owner_kind }.not_nil!
      signature_kind = owner_kind == AdamasV2::SyntaxNodeKind::FunctionDef ? AdamasV2::SyntaxNodeKind::FunctionSignature : AdamasV2::SyntaxNodeKind::MethodSignature
      signature = tree.resolve(owner.children.find { |ref| tree.resolve(ref).kind == signature_kind }.not_nil!)
      signature.children.size.should eq(2), label
      formal = tree.resolve(signature.children.first)
      formal.kind.should eq(formal_kind), label
      tree.resolve(formal.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::SelfType), label
      tree.resolve(signature.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::SelfType), label
      self_nodes = tree.nodes.select(&.kind.self_type?)
      self_nodes.size.should eq(2), label
      self_nodes.each do |self_type|
        self_type.span.validate_for!(result.revision)
        String.new(result.revision.bytes[self_type.span.start_byte.to_i...self_type.span.end_byte.to_i]).should eq("self"), label
      end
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

  it "preserves a receiver call with a trailing argument comma" do
    result = parse_source_span_probe("class Probe\n  def call\n    obj.foo(1,)\n  end\nend\n")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    call = tree.nodes.find { |node| node.kind.call? && node.name == "foo" }.not_nil!
    call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    call.children.size.should eq(2)
    receiver = tree.resolve(call.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    receiver.call_form.should eq(AdamasV2::CallForm::Implicit)
    receiver.name.should eq("obj")
    receiver.children.should be_empty
    argument = tree.resolve(call.children.last)
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    argument.value.should eq("1")
    call.span.start_byte.should eq("class Probe\n  def call\n    ".bytesize)
    call.span.end_byte.should eq(call.span.start_byte + "obj.foo(1,)".bytesize)
    String.new(result.revision.bytes[call.span.start_byte.to_i...call.span.end_byte.to_i]).should eq("obj.foo(1,)")
    String.new(result.revision.bytes[call.name_span.not_nil!.start_byte.to_i...call.name_span.not_nil!.end_byte.to_i]).should eq("foo")
  end

  it "preserves source-owned explicit if/else branches inside nominal methods" do
    source = "class Probe\n  def call\n    if true\n      1\n    else\n      2\n    end\n  end\nend\n"
    result = parse_source_span_probe(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    control = tree.nodes.find(&.kind.if?).not_nil!
    condition, then_body, else_body = control.children.map { |ref| tree.resolve(ref) }
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    then_body.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    else_body.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    String.new(result.revision.bytes[control.span.start_byte.to_i...condition.span.start_byte.to_i]).should eq("if ")
    String.new(result.revision.bytes[condition.span.start_byte.to_i...condition.span.end_byte.to_i]).should eq("true")
    String.new(result.revision.bytes[then_body.span.start_byte.to_i...then_body.span.end_byte.to_i]).should eq("1")
    String.new(result.revision.bytes[else_body.span.start_byte.to_i...else_body.span.end_byte.to_i]).should eq("2")
    control.span.end_byte.should eq(control.end_span.not_nil!.end_byte)
    String.new(result.revision.bytes[control.end_span.not_nil!.start_byte.to_i...control.end_span.not_nil!.end_byte.to_i]).should eq("end")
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
