require "../spec_helper"

module AdamasV2
  describe "setter result colon framing" do
    it "does not treat assignments and receiver calls as setter definitions" do
      ["h= : Int32", "receiver.def h= : Int32", "def h = : Int32", "def h=\n: Int32"].each do |source|
        revision = SourceRevision.capture(SourceUnitKey.new("setter", "mem://setter/colon", "root"), source.to_slice)
        RevisionLexicalFacts.new(revision, include_code_tokens: true).complete.should be_false, source
      end
    end
  end
end

private def method_header_result(
  source : String,
  budget : AdamasV2::ParseBudget = AdamasV2::ParseBudget.new,
  language_profile : AdamasV2::SourceLanguageProfile = AdamasV2::SourceLanguageProfile::Crystal,
) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("method-header", "mem://method-header/spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision, budget, language_profile: language_profile).parse
end

private def method_header_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def method_header_assert_complete(
  source : String,
  signature_text : String,
  parameter_names : Array(String),
  parameter_types : Array(String),
  result_type : String?,
  receiver : Bool = false,
) : Nil
  result = method_header_result(source)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  tree = result.tree.not_nil!
  tree.nodes.count(&.kind.method_def?).should eq(1)
  method = tree.nodes.find(&.kind.method_def?).not_nil!
  method.name.should eq("f")

  signature_index = receiver ? 1 : 0
  if receiver
    method.children.size.should eq(3)
    tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
  else
    method.children.size.should eq(2)
  end

  signature = tree.resolve(method.children[signature_index])
  signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
  signature_start = source.index(signature_text).not_nil!.to_i64
  signature.span.start_byte.should eq(signature_start)
  signature.span.end_byte.should eq(signature_start + signature_text.bytesize)
  method_header_text(result, signature.span).should eq(signature_text)
  signature.span.validate_for!(result.revision)

  has_result = !result_type.nil?
  signature.children.size.should eq(parameter_names.size + (has_result ? 1 : 0))
  parameter_names.each_with_index do |name, index|
    parameter = tree.resolve(signature.children[index])
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    parameter.name.should eq(name)
    parameter.name_span.not_nil!.validate_for!(result.revision)
    parameter.name_span.not_nil!.start_byte.should eq(parameter.span.start_byte)
    restriction = tree.resolve(parameter.children.first)
    expected_type = parameter_types[index]
    if expected_type == "self"
      restriction.kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    elsif expected_type.starts_with?("Array(") || expected_type.starts_with?("Hash(")
      restriction.kind.to_s.should eq("GenericType")
    else
      restriction.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    end
    method_header_text(result, restriction.span).should eq(expected_type)
    parameter.span.end_byte.should eq(restriction.span.end_byte)
  end

  if expected_result = result_type
    result_node = tree.resolve(signature.children.last)
    if expected_result == "self"
      result_node.kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    elsif expected_result == "self?"
      result_node.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
      tree.resolve(result_node.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    elsif expected_result == "Array(self)"
      result_node.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
      tree.resolve(result_node.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      tree.resolve(result_node.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    elsif expected_result.starts_with?("Array(") || expected_result.starts_with?("Hash(")
      result_node.kind.to_s.should eq("GenericType")
    else
      result_node.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    end
    method_header_text(result, result_node.span).should eq(expected_result)
    signature.span.end_byte.should eq(result_node.span.end_byte)
  end
end

private def method_header_assert_self_result(
  source : String,
  method_name : String,
  parameter_name : String,
  parameter_type : String,
  defaulted : Bool = false,
) : Nil
  result = method_header_result(source)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  tree = result.tree.not_nil!
  methods = tree.nodes.select(&.kind.method_def?)
  methods.size.should eq(1)
  method = methods.first
  method.name.should eq(method_name)
  method.children.size.should eq(2)

  signature = tree.resolve(method.children.first)
  signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
  signature.children.size.should eq(2)
  parameter = tree.resolve(signature.children.first)
  parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
  parameter.name.should eq(parameter_name)
  parameter.children.size.should eq(defaulted ? 2 : 1)
  restriction = tree.resolve(parameter.children.first)
  if parameter_type == "self"
    restriction.kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    restriction.value.should eq("self")
    restriction.children.should be_empty
    parameter_self_start = source.index("self").not_nil!.to_i64
    restriction.span.start_byte.should eq(parameter_self_start)
    restriction.span.end_byte.should eq(parameter_self_start + "self".bytesize)
  else
    restriction.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    method_header_text(result, restriction.span).should eq(parameter_type)
  end
  if defaulted
    default = tree.resolve(parameter.children.last)
    default.kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
    tree.resolve(default.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
  end

  result_type = tree.resolve(signature.children.last)
  result_type.kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
  result_type.value.should eq("self")
  result_type.children.should be_empty
  result_type.span.validate_for!(result.revision)
  self_start = source.rindex("self").not_nil!.to_i64
  result_type.span.start_byte.should eq(self_start)
  result_type.span.end_byte.should eq(self_start + "self".bytesize)
  method_header_text(result, result_type.span).should eq("self")
end

private def method_header_assert_unsupported(source : String) : Nil
  result = method_header_result(source)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
  result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  result.tree.should be_nil
  result.root.should be_nil
end

private def method_header_assert_tree_free(source : String) : Nil
  result = method_header_result(source)
  result.status.should_not eq(AdamasV2::ParseStatus::Complete)
  result.tree.should be_nil
  result.root.should be_nil
end

private def method_header_assert_rejected(source : String) : Nil
  result = method_header_result(source)
  result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
  result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
  result.tree.should be_nil
  result.root.should be_nil
end

private def method_header_rebase_tree(
  tree : AdamasV2::SyntaxTree,
  source : String,
  unit_name : String,
) : Tuple(AdamasV2::SourceRevision, AdamasV2::ArenaId, Array(AdamasV2::SyntaxNode), AdamasV2::NodeRef)
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("forged-method-header", "mem://method-header/#{unit_name}", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, unit_name)
  nodes = [] of AdamasV2::SyntaxNode
  rebase_span = ->(old_span : AdamasV2::SourceSpan?) do
    old_span.try { |span| AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte) }
  end
  tree.nodes.each do |node|
    ref = AdamasV2::NodeRef.new(arena, node.ref.index)
    children = node.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
    nodes << AdamasV2::SyntaxNode.new(
      ref,
      node.kind,
      AdamasV2::SourceSpan.new(revision, node.span.start_byte, node.span.end_byte),
      node.name,
      node.value,
      children,
      node.call_form,
      rebase_span.call(node.name_span),
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      rebase_span.call(node.end_span),
      node.integer_literal
    )
  end
  {revision, arena, nodes, AdamasV2::NodeRef.new(arena, tree.root.index)}
end

private def method_header_orphan_signature_parts(
  tree : AdamasV2::SyntaxTree,
  signature : AdamasV2::SyntaxNode,
) : Tuple(AdamasV2::ArenaId, Array(AdamasV2::SyntaxNode), AdamasV2::NodeRef)
  arena = AdamasV2::ArenaId.create(tree.revision, "orphan-multiline-method-signature")
  source_nodes = tree.nodes
  included = Array(Bool).new(source_nodes.size, false)
  pending = [signature.ref.index.to_i32]
  until pending.empty?
    index = pending.pop
    next if included[index]

    included[index] = true
    source_nodes[index].children.each { |child| pending << child.index.to_i32 }
  end

  mapped_indices = Hash(Int32, Int64).new
  included.each_with_index do |selected, index|
    mapped_indices[index.to_i32] = mapped_indices.size.to_i64 if selected
  end

  nodes = [] of AdamasV2::SyntaxNode
  source_nodes.each_with_index do |node, index|
    next unless included[index]

    children = node.children.map do |child|
      AdamasV2::NodeRef.new(arena, mapped_indices[child.index.to_i32])
    end
    nodes << AdamasV2::SyntaxNode.new(
      AdamasV2::NodeRef.new(arena, mapped_indices[index.to_i32]),
      node.kind,
      node.span,
      node.name,
      node.value,
      children,
      node.call_form,
      node.name_span,
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span,
      node.integer_literal,
      node.block_parameters,
      node.header_span,
      node.multi_assignment_layout,
      node.external_parameter_name
    )
  end

  root = AdamasV2::NodeRef.new(arena, mapped_indices[signature.ref.index.to_i32])
  {arena, nodes, root}
end

private def method_header_orphan_method_parts(
  tree : AdamasV2::SyntaxTree,
  method : AdamasV2::SyntaxNode,
) : Tuple(AdamasV2::ArenaId, Array(AdamasV2::SyntaxNode), AdamasV2::NodeRef)
  arena = AdamasV2::ArenaId.create(tree.revision, "orphan-self-result-method")
  source_nodes = tree.nodes
  included = Array(Bool).new(source_nodes.size, false)
  pending = [method.ref.index.to_i32]
  until pending.empty?
    index = pending.pop
    next if included[index]

    included[index] = true
    source_nodes[index].children.each { |child| pending << child.index.to_i32 }
  end

  mapped_indices = Hash(Int32, Int64).new
  included.each_with_index do |selected, index|
    mapped_indices[index.to_i32] = mapped_indices.size.to_i64 if selected
  end

  nodes = [] of AdamasV2::SyntaxNode
  source_nodes.each_with_index do |node, index|
    next unless included[index]

    children = node.children.map do |child|
      AdamasV2::NodeRef.new(arena, mapped_indices[child.index.to_i32])
    end
    nodes << AdamasV2::SyntaxNode.new(
      AdamasV2::NodeRef.new(arena, mapped_indices[index.to_i32]),
      node.kind,
      node.span,
      node.name,
      node.value,
      children,
      node.call_form,
      node.name_span,
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span,
      node.integer_literal,
      node.block_parameters,
      node.header_span,
      node.multi_assignment_layout,
      node.external_parameter_name
    )
  end

  root = AdamasV2::NodeRef.new(arena, mapped_indices[method.ref.index.to_i32])
  {arena, nodes, root}
end

private def method_header_forged_receiver_parts(
  source : String,
) : Tuple(AdamasV2::SourceRevision, AdamasV2::ArenaId, Array(AdamasV2::SyntaxNode), AdamasV2::NodeRef)
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("forged-method-header", "mem://method-header/forged", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "forged-receiver-signature")
  nodes = [] of AdamasV2::SyntaxNode
  span = ->(start_byte : Int64, end_byte : Int64) { AdamasV2::SourceSpan.new(revision, start_byte, end_byte) }
  append = ->(kind : AdamasV2::SyntaxNodeKind, node_span : AdamasV2::SourceSpan, name : String?, value : String?, children : Array(AdamasV2::NodeRef), call_form : AdamasV2::CallForm?, name_span : AdamasV2::SourceSpan?, end_span : AdamasV2::SourceSpan?) do
    ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    nodes << AdamasV2::SyntaxNode.new(
      ref,
      kind,
      node_span,
      name,
      value,
      children,
      call_form,
      name_span,
      false,
      false,
      false,
      nil,
      end_span
    )
    ref
  end

  method_start = source.index("def self.f(").not_nil!.to_i64
  receiver_start = source.index("self", method_start.to_i).not_nil!.to_i64
  name_start = source.index("f(", method_start.to_i).not_nil!.to_i64
  open_start = (name_start + 1).to_i64
  close_start = source.index(")", open_start.to_i).not_nil!.to_i64
  parameter_start = source.index("value", open_start.to_i).not_nil!.to_i64
  restriction_start = source.index("Int32", parameter_start.to_i).not_nil!.to_i64
  restriction_end = restriction_start + "Int32".bytesize.to_i64
  default_start = source.index("= true", restriction_end.to_i).try(&.to_i64)
  default_value_start = source.index("true", restriction_end.to_i).try(&.to_i64)
  default_end = default_value_start.try { |start| start + "true".bytesize.to_i64 }
  result_start = source.index("Int32", (close_start + 1).to_i).try(&.to_i64)
  result_end = result_start.try { |start| start + "Int32".bytesize.to_i64 }
  body_value_start = source.index("value", (close_start + 1).to_i).not_nil!.to_i64
  body_value_end = body_value_start + "value".bytesize.to_i64
  end_start = source.index("\nend", body_value_start.to_i).not_nil!.to_i64 + 1
  end_finish = end_start + "end".bytesize.to_i64

  receiver_ref = append.call(
    AdamasV2::SyntaxNodeKind::MethodSelfReceiver,
    span.call(receiver_start, receiver_start + "self".bytesize.to_i64),
    nil,
    "self",
    [] of AdamasV2::NodeRef,
    nil,
    nil,
    nil
  )
  restriction_segment = append.call(
    AdamasV2::SyntaxNodeKind::PathSegment,
    span.call(restriction_start, restriction_end),
    "Int32",
    nil,
    [] of AdamasV2::NodeRef,
    nil,
    nil,
    nil
  )
  restriction_ref = append.call(
    AdamasV2::SyntaxNodeKind::Path,
    span.call(restriction_start, restriction_end),
    nil,
    nil,
    [restriction_segment],
    nil,
    nil,
    nil
  )

  parameter_children = [restriction_ref]
  parameter_end = restriction_end
  if default_start && default_value_start && default_end
    default_value_ref = append.call(
      AdamasV2::SyntaxNodeKind::BoolLiteral,
      span.call(default_value_start, default_end),
      nil,
      "true",
      [] of AdamasV2::NodeRef,
      nil,
      nil,
      nil
    )
    default_ref = append.call(
      AdamasV2::SyntaxNodeKind::ParameterDefault,
      span.call(default_start, default_end),
      nil,
      nil,
      [default_value_ref],
      nil,
      nil,
      nil
    )
    parameter_children << default_ref
    parameter_end = default_end
  end
  parameter_name_span = span.call(parameter_start, parameter_start + "value".bytesize.to_i64)
  parameter_ref = append.call(
    AdamasV2::SyntaxNodeKind::MethodParameter,
    span.call(parameter_start, parameter_end),
    "value",
    nil,
    parameter_children,
    nil,
    parameter_name_span,
    nil
  )

  signature_children = [parameter_ref]
  signature_end = close_start + 1
  if result_start && result_end
    result_segment = append.call(
      AdamasV2::SyntaxNodeKind::PathSegment,
      span.call(result_start, result_end),
      "Int32",
      nil,
      [] of AdamasV2::NodeRef,
      nil,
      nil,
      nil
    )
    result_ref = append.call(
      AdamasV2::SyntaxNodeKind::Path,
      span.call(result_start, result_end),
      nil,
      nil,
      [result_segment],
      nil,
      nil,
      nil
    )
    signature_children << result_ref
    signature_end = result_end
  end
  signature_ref = append.call(
    AdamasV2::SyntaxNodeKind::MethodSignature,
    span.call(open_start, signature_end),
    nil,
    nil,
    signature_children,
    nil,
    nil,
    nil
  )
  body_value_ref = append.call(
    AdamasV2::SyntaxNodeKind::Var,
    span.call(body_value_start, body_value_end),
    "value",
    nil,
    [] of AdamasV2::NodeRef,
    nil,
    nil,
    nil
  )
  body_ref = append.call(
    AdamasV2::SyntaxNodeKind::MethodBody,
    span.call(body_value_start, body_value_end),
    nil,
    nil,
    [body_value_ref],
    nil,
    nil,
    nil
  )
  name_span = span.call(name_start, name_start + 1)
  method_ref = append.call(
    AdamasV2::SyntaxNodeKind::MethodDef,
    span.call(method_start, end_finish),
    "f",
    nil,
    [receiver_ref, signature_ref, body_ref],
    nil,
    name_span,
    span.call(end_start, end_finish)
  )

  {revision, arena, nodes, method_ref}
end

describe "parenthesized nominal method headers" do
  it "preserves an unannotated setter header control" do
    source = "class Probe\n  def callback=(value : Int32)\n    @callback = value\n  end\nend\n"
    result = method_header_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    method.name.should eq("callback=")
    method_header_text(result, method.name_span.not_nil!).should eq("callback=")
    signature = tree.resolve(method.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.children.size.should eq(1)
    parameter = tree.resolve(signature.children.first)
    parameter.name.should eq("value")
    method_header_text(result, tree.resolve(parameter.children.first).span).should eq("Int32")
  end

  it "admits typed setter results without stealing the following method" do
    source = "class Probe\n  def template_begin_parser=(parser : MacroTemplateBeginContinuation) : Nil\n    @template_begin_parser = parser\n  end\n\n  def self.forwarded=(parser : AdamasV2::MacroExpressionParser) : Nil\n    @expression_parser = parser\n  end\n\n  def after : Nil\n    nil\n  end\nend\n"
    result = method_header_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    methods = tree.nodes.select(&.kind.method_def?)
    methods.map(&.name).should eq(["template_begin_parser=", "forwarded=", "after"])

    methods.each do |method|
      signature_index = method.children.any? { |child| tree.resolve(child).kind.method_self_receiver? } ? 1 : 0
      signature = tree.resolve(method.children[signature_index])
      signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
      result_type = tree.resolve(signature.children.last)
      result_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      method_header_text(result, result_type.span).should eq("Nil")
      result_type.span.start_byte.should eq(source.byte_index("Nil", method.span.start_byte.to_i).not_nil!.to_i64)
      method_header_text(result, method.name_span.not_nil!).should eq(method.name)
    end

    direct = methods[0]
    direct.children.size.should eq(2)
    direct_signature = tree.resolve(direct.children.first)
    direct_parameter = tree.resolve(direct_signature.children.first)
    direct_parameter.name.should eq("parser")
    method_header_text(result, tree.resolve(direct_parameter.children.first).span).should eq("MacroTemplateBeginContinuation")
    direct_body = tree.resolve(direct.children.last)
    direct_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    method_header_text(result, direct_body.span).should eq("@template_begin_parser = parser")

    receiver = methods[1]
    receiver.children.size.should eq(3)
    tree.resolve(receiver.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    receiver_signature = tree.resolve(receiver.children[1])
    receiver_parameter = tree.resolve(receiver_signature.children.first)
    method_header_text(result, tree.resolve(receiver_parameter.children.first).span).should eq("AdamasV2::MacroExpressionParser")
    receiver_body = tree.resolve(receiver.children.last)
    receiver_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    method_header_text(result, receiver_body.span).should eq("@expression_parser = parser")

    after = methods[2]
    after.span.start_byte.should be > receiver.span.end_byte
    method_header_text(result, tree.resolve(after.children.last).span).should eq("nil")

    method_header_assert_rejected(
      "class Probe\n  def callback=(parser : Int32) : )\n    parser\n  end\nend\n"
    )
  end

  it "admits contextual keyword setter names with typed results" do
    source = "class Probe\n  def type=(arg : Int32) : Nil\n    @value = arg\n  end\n\n  def if=(arg : Int32) : Nil\n    @value = arg\n  end\n\n  def end=(arg : Int32) : Nil\n    @value = arg\n  end\nend\n"
    result = method_header_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    methods = tree.nodes.select(&.kind.method_def?)
    methods.map(&.name).should eq(["type=", "if=", "end="])
    methods.each do |method|
      method_header_text(result, method.name_span.not_nil!).should eq(method.name)
      signature = tree.resolve(method.children.first)
      method_header_text(result, tree.resolve(signature.children.last).span).should eq("Nil")
      method_header_text(result, tree.resolve(method.children.last).span).should eq("@value = arg")
    end
  end

  it "keeps a typed root setter in the MethodDef profile" do
    source = "def callback=(value : Int32) : Int32\n  value\nend\n"
    parsed = method_header_result(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    tree.nodes.count { |node| node.kind.to_s == "MethodDef" && node.name == "callback=" }.should eq(1)
    tree.nodes.any? { |node| node.kind.to_s == "FunctionDef" && node.name == "callback=" }.should be_false
    method = tree.nodes.find { |node| node.kind.to_s == "MethodDef" && node.name == "callback=" }.not_nil!
    method_header_text(parsed, method.name_span.not_nil!).should eq("callback=")
    signature = tree.resolve(method.children.first)
    method_header_text(parsed, tree.resolve(signature.children.last).span).should eq("Int32")
    method_header_text(parsed, tree.resolve(method.children.last).span).should eq("value")
  end

  it "keeps a result colon after a bare setter name in both language profiles" do
    [
      {"def h= : Int32\n  1\nend\n", "h=", "Int32"},
      {"def h=: UInt64\n  1_u64\nend\n", "h=", "UInt64"},
      {"# café\nf.def\ndef\n  h= : Int32\n  read(value: 1)\nend\n", "h=", "Int32"},
      {"class Probe\n  def self.\n    type= : Int32\n    1\n  end\nend\n", "type=", "Int32"},
      {"class Probe\n  def []= : Int32\n    1\n  end\nend\n", "[]=", "Int32"},
    ].each do |source, name, result_type|
      AdamasV2::SourceLanguageProfile.each do |profile|
        parsed = method_header_result(source, language_profile: profile)
        parsed.status.should eq(AdamasV2::ParseStatus::Complete), "#{profile}: #{parsed.issue.try(&.message)}"
        tree = parsed.tree.not_nil!
        tree.nodes.none?(&.kind.function_def?).should be_true
        method = tree.nodes.find(&.kind.method_def?).not_nil!
        method.name.should eq(name)
        method_header_text(parsed, method.name_span.not_nil!).should eq(name)
        signature = tree.resolve(method.children[-2])
        signature.children.size.should eq(1)
        method_header_text(parsed, tree.resolve(signature.children.first).span).should eq(result_type)
      end
    end
  end

  it "rejects a forged root FunctionDef setter projection" do
    source = "def callbackx(value : Int32) : Int32\n  value\nend\n"
    parsed = method_header_result(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    function = tree.nodes.find { |node| node.kind.to_s == "FunctionDef" && node.name == "callbackx" }.not_nil!
    AdamasV2::SyntaxTree.new(parsed.revision, tree.arena_id, tree.root, tree.nodes)

    forged_source = source.sub("callbackx", "callback=")
    revision, arena, nodes, root = method_header_rebase_tree(tree, forged_source, "root-function-setter")
    original = nodes[function.ref.index.to_i32]
    nodes[function.ref.index.to_i32] = AdamasV2::SyntaxNode.new(
      original.ref,
      AdamasV2::SyntaxNodeKind::FunctionDef,
      original.span,
      "callback=",
      original.value,
      original.children,
      original.call_form,
      original.name_span,
      original.path_is_absolute,
      original.is_struct,
      original.is_abstract,
      original.visibility,
      original.end_span,
      original.integer_literal
    )

    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
    end
    error.message.not_nil!.should contain("FunctionDef")
  end

  it "rejects setter suffix lookalikes and gaps before the assignment token" do
    {
      "question-suffix" => "class Probe\n  def value?=(arg : Int32) : Nil\n    arg\n  end\nend\n",
      "bang-suffix"     => "class Probe\n  def value!=(arg : Int32) : Nil\n    arg\n  end\nend\n",
      "horizontal-gap"  => "class Probe\n  def value =(arg : Int32) : Nil\n    arg\n  end\nend\n",
      "newline-gap"     => "class Probe\n  def value\n    =(arg : Int32) : Nil\n    arg\n  end\nend\n",
      "comment-gap"     => "class Probe\n  def value # gap\n    =(arg : Int32) : Nil\n    arg\n  end\nend\n",
    }.each do |_label, source|
      result = method_header_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected), "#{_label}: #{result.issue.try(&.message)}"
      result.tree.should be_nil
      result.root.should be_nil
    end
  end

  it "binds the setter equals byte to the authored MethodDef name" do
    source = "class Probe\n  def callback=(value : Int32)\n    value\n  end\nend\n"
    parsed = method_header_result(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    method_header_text(parsed, method.name_span.not_nil!).should eq("callback=")
    AdamasV2::SyntaxTree.new(parsed.revision, tree.arena_id, tree.root, tree.nodes)

    forged_source = source.sub("callback=", "callback ")
    revision, arena, nodes, root = method_header_rebase_tree(tree, forged_source, "setter-equals-span")
    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
    end
    error.message.not_nil!.should contain("MethodDef requires its exact name")
  end

  it "preserves a single-line ordinary control" do
    method_header_assert_complete(
      "class Box\n  def f(value : Int32) : Int32\n    value\n  end\nend\n",
      "(value : Int32) : Int32", ["value"], ["Int32"], "Int32"
    )
  end

  it "admits an ordinary newline after the opening parenthesis" do
    method_header_assert_complete(
      "class Box\n  def f(\n    value : Int32) : Int32\n    value\n  end\nend\n",
      "(\n    value : Int32) : Int32", ["value"], ["Int32"], "Int32"
    )
  end

  it "admits an ordinary newline after the parameter colon" do
    method_header_assert_complete(
      "class Box\n  def f(value :\n    Int32) : Int32\n    value\n  end\nend\n",
      "(value :\n    Int32) : Int32", ["value"], ["Int32"], "Int32"
    )
  end

  it "admits an ordinary newline after a parameter comma" do
    method_header_assert_complete(
      "class Box\n  def f(first : Int32,\n        second : Int32) : Int32\n    second\n  end\nend\n",
      "(first : Int32,\n        second : Int32) : Int32", ["first", "second"], ["Int32", "Int32"], "Int32"
    )
  end

  it "admits combined ordinary multiline positions" do
    method_header_assert_complete(
      "class Box\n  def f(\n    first :\n      Int32,\n    second : String\n  ) : String\n    second\n  end\nend\n",
      "(\n    first :\n      Int32,\n    second : String\n  ) : String", ["first", "second"], ["Int32", "String"], "String"
    )
  end

  it "admits a receiver-free self result on the pinned LexScanContext method shape" do
    source = "class LexScanContext\n  def with_base_decision(decision : Int32) : self\n    decision\n  end\nend\n"
    method_header_assert_self_result(source, "with_base_decision", "decision", "Int32")
  end

  it "admits a receiver-free self result without parameters" do
    source = "class Box\n  def f : self\n    nil\n  end\nend\n"
    result = method_header_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    signature = tree.resolve(method.children.first)
    signature.children.size.should eq(1)
    self_result = tree.resolve(signature.children.first)
    self_result.kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    self_result.value.should eq("self")
    self_result.children.should be_empty
    method_header_text(result, self_result.span).should eq("self")
  end

  it "preserves a receiver-free Self parameter when the result is Self" do
    source = "class Box\n  def f(other : self) : self\n    other\n  end\nend\n"
    method_header_assert_self_result(source, "f", "other", "self")
  end

  it "admits receiver-free self results with a defaulted Bool parameter" do
    source = "class Box\n  def f(enabled : Bool = false) : self\n    enabled\n  end\nend\n"
    method_header_assert_self_result(source, "f", "enabled", "Bool", defaulted: true)
  end

  it "admits self results through the existing private and protected method wrappers" do
    {
      {"private", "private def f(value : Int32) : self"},
      {"protected", "protected def f(value : Int32) : self"},
    }.each do |visibility, header|
      source = "class Box\n  #{header}\n    value\n  end\nend\n"
      method_header_assert_self_result(source, "f", "value", "Int32")
      tree = method_header_result(source).tree.not_nil!
      wrapper = tree.nodes.find(&.kind.visibility_modifier?).not_nil!
      wrapper.visibility.to_s.downcase.should eq(visibility)
      tree.resolve(wrapper.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    end
  end

  it "admits receiver-free self results under existing module, struct, and abstract-class owners" do
    {
      "module Box"         => "module Box\n  def f(value : Int32) : self\n    value\n  end\nend\n",
      "struct Box"         => "struct Box\n  def f(value : Int32) : self\n    value\n  end\nend\n",
      "abstract class Box" => "abstract class Box\n  def f(value : Int32) : self\n    value\n  end\nend\n",
    }.each do |owner, source|
      method_header_assert_self_result(source, "f", "value", "Int32")
      tree = method_header_result(source).tree.not_nil!
      owner_node = tree.resolve(tree.root)
      owner_node.kind.should eq(owner.starts_with?("module") ? AdamasV2::SyntaxNodeKind::ModuleDef : AdamasV2::SyntaxNodeKind::ClassDef)
      owner_node.is_abstract.should eq(owner.starts_with?("abstract"))
      owner_node.is_struct.should eq(owner.starts_with?("struct"))
    end
  end

  it "admits Self composition in method and function result type slots" do
    method_header_assert_complete(
      "class Box\n  def f(value : Int32) : Array(self)\n    value\n  end\nend\n",
      "(value : Int32) : Array(self)", ["value"], ["Int32"], "Array(self)"
    )
    method_header_assert_complete(
      "class Box\n  def f(value : Int32) : self?\n    value\n  end\nend\n",
      "(value : Int32) : self?", ["value"], ["Int32"], "self?"
    )

    source = "def f(value : Int32) : self\n  value\nend\n"
    result = method_header_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    function = tree.nodes.find(&.kind.function_def?).not_nil!
    signature = tree.resolve(function.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionSignature)
    result_type = tree.resolve(signature.children.last)
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    result_type.value.should eq("self")
    method_header_text(result, result_type.span).should eq("self")

    lib_source = "lib Lib\n  fun f(value : Int32) : self\nend\n"
    lib_result = method_header_result(lib_source)
    lib_result.status.should eq(AdamasV2::ParseStatus::Complete), lib_result.issue.try(&.message)
    lib_tree = lib_result.tree.not_nil!
    library = lib_tree.nodes.find { |node| node.kind.to_s == "LibDef" }.not_nil!
    lib_body = lib_tree.resolve(library.children.last)
    lib_body.kind.to_s.should eq("LibBody")
    lib_body.children.size.should eq(1)

    lib_function = lib_tree.resolve(lib_body.children.first)
    lib_function.kind.to_s.should eq("LibFunctionDecl")
    lib_function.name.should eq("f")
    lib_function.name_span.not_nil!.validate_for!(lib_result.revision)
    method_header_text(lib_result, lib_function.name_span.not_nil!).should eq("f")

    lib_result_type = lib_tree.resolve(lib_function.children.last)
    lib_result_type.kind.to_s.should eq("LibFunctionResult")
    method_header_text(lib_result, lib_result_type.span).should eq(": self")
    lib_result_type.children.size.should eq(1)
    lib_self = lib_tree.resolve(lib_result_type.children.first)
    lib_self.kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    lib_self.value.should eq("self")
    lib_self.span.validate_for!(lib_result.revision)
    self_start = lib_source.rindex("self").not_nil!.to_i64
    lib_self.span.start_byte.should eq(self_start)
    lib_self.span.end_byte.should eq(self_start + "self".bytesize)
    method_header_text(lib_result, lib_self.span).should eq("self")
  end

  it "admits a module method with multiline parameters" do
    method_header_assert_complete(
      "module Box\n  def f(first : Int32,\n        second : String) : String\n    second\n  end\nend\n",
      "(first : Int32,\n        second : String) : String", ["first", "second"], ["Int32", "String"], "String"
    )
  end

  it "preserves a single-line receiver control" do
    method_header_assert_complete(
      "class Box\n  def self.f(value : Int32) : Int32\n    value\n  end\nend\n",
      "(value : Int32) : Int32", ["value"], ["Int32"], "Int32", true
    )
  end

  it "admits receiver newlines after the opening parenthesis and before the close" do
    method_header_assert_complete(
      "class Box\n  def self.f(\n    value : Int32\n  ) : Int32\n    value\n  end\nend\n",
      "(\n    value : Int32\n  ) : Int32", ["value"], ["Int32"], "Int32", true
    )
  end

  it "admits a receiver newline after a parameter comma" do
    method_header_assert_complete(
      "class Box\n  def self.f(first : Int32,\n             second : Int32) : Int32\n    second\n  end\nend\n",
      "(first : Int32,\n             second : Int32) : Int32", ["first", "second"], ["Int32", "Int32"], "Int32", true
    )
  end

  it "admits combined receiver multiline positions" do
    method_header_assert_complete(
      "class Box\n  def self.f(\n    first :\n      Int32,\n    second : String\n  ) : String\n    second\n  end\nend\n",
      "(\n    first :\n      Int32,\n    second : String\n  ) : String", ["first", "second"], ["Int32", "String"], "String", true
    )
  end

  it "admits repeated line breaks before an ordinary parameter close" do
    method_header_assert_complete(
      "class Box\n  def f(value : Int32\n\n) : Int32\n    value\n  end\nend\n",
      "(value : Int32\n\n) : Int32", ["value"], ["Int32"], "Int32"
    )
  end

  it "admits an empty receiver parameter list with an explicit typed result" do
    method_header_assert_complete(
      "class Box\n  def self.f() : Int32\n    1\n  end\nend\n",
      "() : Int32", [] of String, [] of String, "Int32", true
    )
  end

  it "admits an empty receiver parameter list with a self result" do
    method_header_assert_complete(
      "class Box\n  def self.f() : self\n    1\n  end\nend\n",
      "() : self", [] of String, [] of String, "self", true
    )
  end

  it "admits an empty receiver parameter list without a result restriction" do
    method_header_assert_complete(
      "class Box\n  def self.f()\n    1\n  end\nend\n",
      "()", [] of String, [] of String, nil, true
    )
  end

  it "admits typed receiver parameters without a result restriction" do
    method_header_assert_complete(
      "class Box\n  def self.f(value : Int32)\n    value\n  end\nend\n",
      "(value : Int32)", ["value"], ["Int32"], nil, true
    )
  end

  it "admits a receiver method with no parameter list or result restriction" do
    source = "class Box\n  def self.f\n    1\n  end\nend\n"
    result = method_header_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    method.name.should eq("f")
    method.children.size.should eq(3)
    tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    signature = tree.resolve(method.children[1])
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.children.should be_empty
    body = tree.resolve(method.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    body_value = tree.resolve(body.children.first)
    body_value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    body_value.value.should eq("1")
    method_header_text(result, method.span).should eq("def self.f\n    1\n  end")
  end

  it "admits a Self-typed receiver parameter in the existing method header" do
    method_header_assert_complete(
      "class Box\n  def self.f(value : self) : Int32\n    value\n  end\nend\n",
      "(value : self) : Int32", ["value"], ["self"], "Int32", true
    )
  end

  it "preserves the ordinary generic parameter and result control" do
    method_header_assert_complete(
      "class Box\n  def f(first : Int32,\n        values : Array(Int32)) : Array(Int32)\n    values\n  end\nend\n",
      "(first : Int32,\n        values : Array(Int32)) : Array(Int32)", ["first", "values"], ["Int32", "Array(Int32)"], "Array(Int32)"
    )
  end

  it "keeps the measured final-type-before-close row source-owned" do
    source = "class Box\n  def f(x : Int32\n)\n    x\n  end\nend\n"
    signature = "(x : Int32\n)"
    result = method_header_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    header = tree.resolve(method.children.first)
    header.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    start = source.index(signature).not_nil!.to_i64
    header.span.start_byte.should eq(start)
    header.span.end_byte.should eq(start + signature.bytesize)
    method_header_text(result, header.span).should eq(signature)
    header.span.validate_for!(result.revision)
    parameter = tree.resolve(header.children.first)
    method_header_text(result, parameter.span).should eq("x : Int32")
    method_header_text(result, tree.resolve(parameter.children.first).span).should eq("Int32")
  end

  it "admits a receiver Generic parameter in the existing single-line layout" do
    method_header_assert_complete(
      "class Box\n  def self.f(values : Array(Int32)) : Int32\n    1\n  end\nend\n",
      "(values : Array(Int32)) : Int32", ["values"], ["Array(Int32)"], "Int32", true
    )
  end

  it "admits a receiver parameter with a self result and preserves the zero-parameter self control" do
    parameterized = method_header_result("class Box\n  def self.f(value : Int32) : self\n    value\n  end\nend\n")
    parameterized.status.should eq(AdamasV2::ParseStatus::Complete), parameterized.issue.try(&.message)
    parameterized_signature = parameterized.tree.not_nil!.resolve(
      parameterized.tree.not_nil!.nodes.find(&.kind.method_def?).not_nil!.children[1]
    )
    parameterized_signature.children.size.should eq(2)
    parameterized.tree.not_nil!.resolve(parameterized_signature.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)

    source = "class Box\n  def self.f : self\n    1\n  end\nend\n"
    result = method_header_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    signature = tree.resolve(method.children[1])
    signature.children.size.should eq(1)
    tree.resolve(signature.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
  end

  it "projects receiver defaults, untyped formals, and external names through the common signature" do
    source = "class Box\n  def self.f(value : Int32 = 1) : Int32\n    value\n  end\nend\n"
    result = method_header_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    method.children.size.should eq(3)
    tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    signature = tree.resolve(method.children[1])
    signature.children.map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::MethodParameter,
      AdamasV2::SyntaxNodeKind::Path,
    ])
    parameter = tree.resolve(signature.children.first)
    parameter.children.map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::Path,
      AdamasV2::SyntaxNodeKind::ParameterDefault,
    ])
    parameter.name.should eq("value")
    parameter.name_span.not_nil!.validate_for!(result.revision)
    default = tree.resolve(parameter.children.last)
    default.span.validate_for!(result.revision)
    default.span.start_byte.should eq(source.index("= 1").not_nil!.to_i64)
    method_header_text(result, default.span).should eq("= 1")
    tree.resolve(default.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)

    untyped = method_header_result("class Box\n  def self.f(value) : Int32\n    value\n  end\nend\n")
    untyped.status.should eq(AdamasV2::ParseStatus::Complete), untyped.issue.try(&.message)
    untyped_tree = untyped.tree.not_nil!
    untyped_parameter = untyped_tree.nodes.find(&.kind.method_parameter?).not_nil!
    untyped_parameter.children.should be_empty
    untyped_parameter.name.should eq("value")

    alias_source = "class Box\n  def self.f(label value : Int32 = 1) : Int32\n    value\n  end\nend\n"
    aliased = method_header_result(alias_source)
    aliased.status.should eq(AdamasV2::ParseStatus::Complete), aliased.issue.try(&.message)
    aliased_parameter = aliased.tree.not_nil!.nodes.find(&.kind.method_parameter?).not_nil!
    metadata = aliased_parameter.external_parameter_name.not_nil!
    metadata.name.should eq("label")
    metadata.span.validate_for!(aliased.revision)
    method_header_text(aliased, metadata.span).should eq("label")
    aliased_parameter.name.should eq("value")
    aliased_parameter.children.map { |ref| aliased.tree.not_nil!.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::Path,
      AdamasV2::SyntaxNodeKind::ParameterDefault,
    ])

    method_header_assert_unsupported("class Box\n  def self.f(@value : Int32) : Int32\n    @value\n  end\nend\n")
  end

  it "binds each default after parsing it in receiver signatures" do
    source = "class Box\n  def self.f(first : Int32 = 1, second : Int32 = first, third : Int32 = third)\n    second\n  end\nend\n"
    result = method_header_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    signature = tree.resolve(method.children[1])
    signature.children.size.should eq(3)

    first, second, third = signature.children.map { |ref| tree.resolve(ref) }
    [first, second, third].each do |parameter|
      parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
      parameter.children.size.should eq(2)
      parameter.span.validate_for!(result.revision)
      parameter.name_span.not_nil!.validate_for!(result.revision)
    end
    first_default = tree.resolve(first.children.last)
    tree.resolve(first_default.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    second_default = tree.resolve(second.children.last)
    prior_reference = tree.resolve(second_default.children.first)
    prior_reference.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    prior_reference.name.should eq("first")
    third_default = tree.resolve(third.children.last)
    own_reference = tree.resolve(third_default.children.first)
    own_reference.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    own_reference.name.should eq("third")
  end

  it "admits source-owned receiver defaults through a visibility wrapper" do
    source = "class Box\n  private def self.f(first : Int32 = 1, second : Int32 = first)\n    second\n  end\nend\n"
    result = method_header_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    visibility = tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    method = tree.resolve(visibility.children.first)
    method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    method.children.size.should eq(3)
    signature = tree.resolve(method.children[1])
    first, second = signature.children.map { |ref| tree.resolve(ref) }
    first.children.map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::Path,
      AdamasV2::SyntaxNodeKind::ParameterDefault,
    ])
    prior_reference = tree.resolve(tree.resolve(second.children.last).children.first)
    prior_reference.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    prior_reference.name.should eq("first")
  end

  it "admits direct multiline defaults, typed instance variables and untyped parameters" do
    default_result = method_header_result("class Box\n  def f(value : Int32 = 1\n) : Int32\n    value\n  end\nend\n")
    default_result.status.should eq(AdamasV2::ParseStatus::Complete), default_result.issue.try(&.message)
    default_tree = default_result.tree.not_nil!
    default_parameter = default_tree.nodes.find(&.kind.method_parameter?).not_nil!
    default_parameter.children.map { |ref| default_tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::Path,
      AdamasV2::SyntaxNodeKind::ParameterDefault,
    ])

    untyped_result = method_header_result("class Box\n  def f(value\n) : Int32\n    value\n  end\nend\n")
    untyped_result.status.should eq(AdamasV2::ParseStatus::Complete), untyped_result.issue.try(&.message)
    untyped_result.tree.not_nil!.nodes.find(&.kind.method_parameter?).not_nil!.children.should be_empty
    ivar_result = method_header_result("class Box\n  def f(@value : Int32\n) : Int32\n    @value\n  end\nend\n")
    ivar_result.status.should eq(AdamasV2::ParseStatus::Complete), ivar_result.issue.try(&.message)
    ivar_tree = ivar_result.tree.not_nil!
    ivar_parameter = ivar_tree.nodes.find(&.kind.instance_variable_parameter?).not_nil!
    ivar_parameter.children.map { |ref| ivar_tree.resolve(ref).kind }.should eq([AdamasV2::SyntaxNodeKind::Path])
    untyped_default = method_header_result("class Box\n  def f(value = 1\n) : Int32\n    value\n  end\nend\n")
    untyped_default.status.should eq(AdamasV2::ParseStatus::Complete), untyped_default.issue.try(&.message)
    default_only = untyped_default.tree.not_nil!
    default_only.nodes.find(&.kind.method_parameter?).not_nil!.children.map { |ref| default_only.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::ParameterDefault,
    ])
  end

  it "keeps unmeasured comment, CRLF, and newline-before-comma gaps tree-free" do
    method_header_assert_tree_free("class Box\n  def f(\n    # unmeasured header comment\n    value : Int32) : Int32\n    value\n  end\nend\n")
    method_header_assert_tree_free("class Box\n  def f(value :\r\n    Int32) : Int32\n    value\n  end\nend\n")
    method_header_assert_tree_free("class Box\n  def f(value : Int32\n, second : Int32) : Int32\n    second\n  end\nend\n")
    method_header_assert_tree_free("class Box\n  def f(value : Int32 = 1\n, second : Int32 = 2) : Int32\n    value\n  end\nend\n")
    method_header_assert_tree_free("class Box\n  def f(@first : Int32\n, @second : Int32)\n  end\nend\n")
  end

  it "admits typed multiline signatures under a private visibility wrapper" do
    method_header_assert_complete(
      "class Box\n  private def f(value : Int32\n) : Int32\n    value\n  end\nend\n",
      "(value : Int32\n) : Int32", ["value"], ["Int32"], "Int32"
    )

    default_source = "class Box\n  private def f(value : Int32 = 1\n) : Int32\n    value\n  end\nend\n"
    default_result = method_header_result(default_source)
    default_result.status.should eq(AdamasV2::ParseStatus::Complete), default_result.issue.try(&.message)
    default_tree = default_result.tree.not_nil!
    default_method = default_tree.nodes.find(&.kind.method_def?).not_nil!
    default_method.children.size.should eq(2)
    default_parameter = default_tree.nodes.find(&.kind.method_parameter?).not_nil!
    default_tree.resolve(default_parameter.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)

    ivar_source = "class Box\n  private def f(@value : Int32\n) : Int32\n    @value\n  end\nend\n"
    ivar_result = method_header_result(ivar_source)
    ivar_result.status.should eq(AdamasV2::ParseStatus::Complete), ivar_result.issue.try(&.message)
    ivar_tree = ivar_result.tree.not_nil!
    ivar_method = ivar_tree.nodes.find(&.kind.method_def?).not_nil!
    ivar_method.children.size.should eq(2)
    ivar_parameter = ivar_tree.nodes.find(&.kind.instance_variable_parameter?).not_nil!
    ivar_tree.resolve(ivar_parameter.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
  end

  it "admits a final comma after one typed parameter without publishing a comma node" do
    source = "class Box\n  def f(value : Int32 ,) : Int32\n    value\n  end\nend\n"
    method_header_assert_complete(source, "(value : Int32 ,) : Int32", ["value"], ["Int32"], "Int32")
    result = method_header_result(source)
    tree = result.tree.not_nil!
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    signature = tree.resolve(method.children.first)
    signature.children.map { |child| tree.resolve(child).kind }.should eq([
      AdamasV2::SyntaxNodeKind::MethodParameter,
      AdamasV2::SyntaxNodeKind::Path,
    ])
    AdamasV2::SyntaxTree.new(result.revision, tree.arena_id, tree.root, tree.nodes)
  end

  it "admits one final comma after multiple parameters while retaining child order" do
    method_header_assert_complete(
      "class Box\n  def f(first : Int32, second : String,) : Int32\n    first\n  end\nend\n",
      "(first : Int32, second : String,) : Int32", ["first", "second"], ["Int32", "String"], "Int32"
    )
  end

  it "rejects a comma-only parameter list without publishing a tree" do
    method_header_assert_rejected("class Box\n  def f(,) : Int32\n    1\n  end\nend\n")
  end

  it "rejects a leading comma before the first parameter" do
    method_header_assert_rejected("class Box\n  def f(, value : Int32) : Int32\n    value\n  end\nend\n")
  end

  it "rejects a doubled comma after a typed parameter" do
    method_header_assert_rejected("class Box\n  def f(value : Int32,,) : Int32\n    value\n  end\nend\n")
  end

  it "rejects a second comma separated by horizontal trivia" do
    method_header_assert_rejected("class Box\n  def f(value : Int32, ,) : Int32\n    value\n  end\nend\n")
  end

  it "rejects a newline before the final comma" do
    method_header_assert_rejected("class Box\n  def f(value : Int32\n ,) : Int32\n    value\n  end\nend\n")
  end

  it "keeps a comment after the final comma tree-free in this slice" do
    method_header_assert_tree_free("class Box\n  def f(value : Int32, # trailing gap\n  ) : Int32\n    value\n  end\nend\n")
  end

  it "keeps a CRLF gap after the final comma tree-free" do
    method_header_assert_tree_free("class Box\n  def f(value : Int32,\r\n  ) : Int32\n    value\n  end\nend\n")
  end

  it "admits a final comma after a multiline default on a direct nominal method" do
    result = method_header_result("class Box\n  def f(value : Int32 = 1,\n  ) : Int32\n    value\n  end\nend\n")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    parameter = tree.nodes.find(&.kind.method_parameter?).not_nil!
    parameter.children.map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::Path,
      AdamasV2::SyntaxNodeKind::ParameterDefault,
    ])
  end

  it "admits a final comma after a multiline untyped parameter" do
    result = method_header_result("class Box\n  def f(value,\n  ) : Int32\n    value\n  end\nend\n")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.tree.not_nil!.nodes.select(&.kind.method_parameter?).map(&.name).should eq(["value"])
  end

  it "admits a final comma after a multiline instance-variable parameter" do
    result = method_header_result("class Box\n  def f(@value : Int32,\n  ) : Int32\n    @value\n  end\nend\n")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    parameter = tree.nodes.find(&.kind.instance_variable_parameter?).not_nil!
    parameter.children.map { |ref| tree.resolve(ref).kind }.should eq([AdamasV2::SyntaxNodeKind::Path])
  end

  it "admits a multiline final comma through a visibility wrapper" do
    source = "class Box\n  private def f(value : Int32,\n  ) : Int32\n    value\n  end\nend\n"
    result = method_header_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    method.children.size.should eq(2)
    signature = tree.resolve(method.children.first)
    signature.children.map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::MethodParameter,
      AdamasV2::SyntaxNodeKind::Path,
    ])
  end

  it "preserves required-after-default rejection when the list has a final comma" do
    method_header_assert_rejected("class Box\n  def f(value : Int32 = 1, required : Int32,) : Int32\n    required\n  end\nend\n")
  end

  it "admits receiver defaults through the final-comma route" do
    source = "class Box\n  def self.f(value : Int32 = 1,) : Int32\n    value\n  end\nend\n"
    result = method_header_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    parameter = tree.nodes.find(&.kind.method_parameter?).not_nil!
    parameter.children.map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::Path,
      AdamasV2::SyntaxNodeKind::ParameterDefault,
    ])
  end

  it "admits receiver untyped parameters through the final-comma route" do
    source = "class Box\n  def self.f(value,) : Int32\n    value\n  end\nend\n"
    result = method_header_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    parameter = tree.nodes.find(&.kind.method_parameter?).not_nil!
    parameter.children.should be_empty
    parameter.name.should eq("value")
  end

  it "keeps receiver instance-variable parameters outside the final-comma route" do
    method_header_assert_unsupported("class Box\n  def self.f(@value : Int32,) : Int32\n    @value\n  end\nend\n")
  end

  it "admits a receiver Generic parameter with the existing final parameter comma" do
    method_header_assert_complete(
      "class Box\n  def self.f(values : Array(Int32),) : Int32\n    1\n  end\nend\n",
      "(values : Array(Int32),) : Int32", ["values"], ["Array(Int32)"], "Int32", true
    )
  end

  it "rejects forged newline-before-comma and doubled-comma spans with unchanged children" do
    valid_source = "class Box\n  def f(value : Int32 ,) : Int32\n    value\n  end\nend\n"
    valid = method_header_result(valid_source)
    valid.status.should eq(AdamasV2::ParseStatus::Complete), valid.issue.try(&.message)
    valid_tree = valid.tree.not_nil!
    method = valid_tree.resolve(valid_tree.root)
    method.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    signature = valid_tree.nodes.find(&.kind.method_signature?).not_nil!
    signature.children.map { |child| valid_tree.resolve(child).kind }.should eq([
      AdamasV2::SyntaxNodeKind::MethodParameter,
      AdamasV2::SyntaxNodeKind::Path,
    ])

    AdamasV2::SyntaxTree.new(valid.revision, valid_tree.arena_id, valid_tree.root, valid_tree.nodes)

    [
      {"newline-before-comma", valid_source.sub("Int32 ,)", "Int32\n,)")},
      {"doubled-comma", valid_source.sub("Int32 ,)", "Int32,,)")},
    ].each do |label, forged_source|
      revision, arena, nodes, root = method_header_rebase_tree(valid_tree, forged_source, label)
      error = expect_raises(ArgumentError) do
        AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
      end
      error.message.not_nil!.should eq("MethodSignature requires source-ordered parameters and an optional result type")
    end
  end

  it "preserves source-authentic multiline defaults beneath a visibility wrapper" do
    source = "class Box\n  private def f(first : Int32 = 1, second : Int32 = 2) : Int32\n    first\n  end\nend\n"
    parsed = method_header_result(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    forged_source = source.sub(", ", ",\n")
    revision, arena, nodes, root = method_header_rebase_tree(parsed.tree.not_nil!, forged_source, "private-default")

    tree = AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
    tree.resolve(tree.root).kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    tree.nodes.find(&.kind.visibility_modifier?).not_nil!.children.should eq([
      tree.nodes.find(&.kind.method_def?).not_nil!.ref,
    ])
  end

  it "preserves source-authentic multiline instance-variable parameters beneath a visibility wrapper" do
    source = "class Box\n  private def initialize(@first : Int32, @second : Int32)\n  end\nend\n"
    parsed = method_header_result(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    forged_source = source.sub(", ", ",\n")
    revision, arena, nodes, root = method_header_rebase_tree(parsed.tree.not_nil!, forged_source, "private-ivar")

    tree = AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
    tree.resolve(tree.root).kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    method.children.size.should eq(2)
    tree.nodes.find(&.kind.visibility_modifier?).not_nil!.children.should eq([method.ref])
  end

  it "rejects a multiline default signature forged as an orphan tree root at the owner boundary" do
    source = "class Box\n  def f(first : Int32 = 1,\n      second : Int32 = 2) : Int32\n    first\n  end\nend\n"
    parsed = method_header_result(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    signature = tree.nodes.find(&.kind.method_signature?).not_nil!
    arena, nodes, root = method_header_orphan_signature_parts(tree, signature)

    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(parsed.revision, arena, root, nodes)
    end
    error.message.not_nil!.should eq("multiline default or instance-variable parameters require a direct receiver-free nominal MethodDef")
  end

  it "rejects a multiline default signature under a receiver-bearing MethodDef at the owner boundary" do
    source = "def self.f(value : Int32 = true\n) : Int32\n  value\nend"
    revision, arena, nodes, method_ref = method_header_forged_receiver_parts(source)

    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, arena, method_ref, nodes)
    end
    error.message.not_nil!.should eq("receiver-bearing MethodDef must be a direct NominalBody member")
  end

  it "rejects a forged root self receiver without a direct nominal owner" do
    source = "def self.f(value : Int32)\n  value\nend"
    revision, arena, nodes, method_ref = method_header_forged_receiver_parts(source)

    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, arena, method_ref, nodes)
    end
    error.message.not_nil!.should eq("receiver-bearing MethodDef must be a direct NominalBody member")
  end

  it "rejects a forged defaulted receiver parameter at the source owner boundary" do
    source = "def self.f(value : Int32 = true) : Int32\n  value\nend"
    revision, arena, nodes, method_ref = method_header_forged_receiver_parts(source)

    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, arena, method_ref, nodes)
    end
    error.message.not_nil!.should eq("receiver-bearing MethodDef must be a direct NominalBody member")
  end

  it "keeps external receiver metadata under direct nominal source ownership" do
    source = "class Box\n  def self.f(label value : Int32 = 1) : Int32\n    value\n  end\nend\n"
    parsed = method_header_result(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    method = parsed.tree.not_nil!.nodes.find(&.kind.method_def?).not_nil!
    arena, nodes, root = method_header_orphan_method_parts(parsed.tree.not_nil!, method)

    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(parsed.revision, arena, root, nodes)
    end
    error.message.not_nil!.should eq("receiver-bearing MethodDef must be a direct NominalBody member")
  end

  it "rejects forged receiver-default spans and defaults outside a formal slot" do
    source = "class Box\n  def self.f(value : Int32 = 1) : Int32\n    value\n  end\nend\n"
    parsed = method_header_result(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    default = tree.nodes.find(&.kind.parameter_default?).not_nil!
    forged_nodes = tree.nodes
    forged_nodes[default.ref.index.to_i32] = AdamasV2::SyntaxNode.new(
      default.ref,
      default.kind,
      AdamasV2::SourceSpan.new(parsed.revision, default.span.start_byte - 1, default.span.end_byte),
      default.name,
      default.value,
      default.children,
      default.call_form,
      default.name_span,
      default.path_is_absolute,
      default.is_struct,
      default.is_abstract,
      default.visibility,
      default.end_span,
      default.integer_literal,
      default.block_parameters,
      default.header_span,
      default.multi_assignment_layout,
      default.external_parameter_name
    )

    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(parsed.revision, tree.arena_id, tree.root, forged_nodes)
    end
    error.message.not_nil!.should eq("ParameterDefault requires one exact same-line source-owned expression and no payload")

    orphan_source = "= true"
    orphan_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("orphan-method-default", "mem://method-header/orphan-default", "root"),
      orphan_source.to_slice
    )
    orphan_arena = AdamasV2::ArenaId.create(orphan_revision, "orphan-method-default")
    expression_ref = AdamasV2::NodeRef.new(orphan_arena, 0_i64)
    default_ref = AdamasV2::NodeRef.new(orphan_arena, 1_i64)
    orphan_nodes = [
      AdamasV2::SyntaxNode.new(
        expression_ref,
        AdamasV2::SyntaxNodeKind::BoolLiteral,
        AdamasV2::SourceSpan.new(orphan_revision, 2_i64, 6_i64),
        nil,
        "true",
        [] of AdamasV2::NodeRef
      ),
      AdamasV2::SyntaxNode.new(
        default_ref,
        AdamasV2::SyntaxNodeKind::ParameterDefault,
        AdamasV2::SourceSpan.new(orphan_revision, 0_i64, 6_i64),
        nil,
        nil,
        [expression_ref]
      ),
    ]
    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(orphan_revision, orphan_arena, default_ref, orphan_nodes)
    end
    error.message.not_nil!.should eq("ParameterDefault must be child slot 1 of a typed method parameter")
  end
end
