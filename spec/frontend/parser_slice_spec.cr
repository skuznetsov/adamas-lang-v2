require "../spec_helper"

private def parser_slice_result(
  source : String,
  budget : AdamasV2::ParseBudget = AdamasV2::ParseBudget.new,
  *,
  language_profile : AdamasV2::SourceLanguageProfile = AdamasV2::SourceLanguageProfile::Crystal,
)
  unit = AdamasV2::SourceUnitKey.new("parser-spec", "mem://parser-slice", "root")
  revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
  AdamasV2::Parser.new(revision, budget, language_profile: language_profile).parse
end

private def parser_span_text(span : AdamasV2::SourceSpan, revision : AdamasV2::SourceRevision) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def parser_slice_assert_prefix_if_without_else(source : String) : Nil
  result = parser_slice_result(source)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  result.issue.should be_nil

  tree = result.tree.not_nil!
  result.root.should eq(tree.root)
  control = tree.resolve(tree.root)
  control.kind.should eq(AdamasV2::SyntaxNodeKind::If)
  control.span.start_byte.should eq(0_i64)
  control.span.end_byte.should eq(source.bytesize.to_i64)
  parser_span_text(control.span, result.revision).should eq(source)
  control.children.size.should eq(3)

  condition, then_body, else_body = control.children.map { |ref| tree.resolve(ref) }
  condition.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
  condition.value.should eq("true")
  parser_span_text(condition.span, result.revision).should eq("true")
  then_body.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
  then_body.value.should eq("1")
  parser_span_text(then_body.span, result.revision).should eq("1")
  else_body.kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
  else_body.children.should be_empty

  ending = control.end_span.not_nil!
  parser_span_text(ending, result.revision).should eq("end")
  control.span.end_byte.should eq(ending.end_byte)
  else_body.span.start_byte.should eq(ending.start_byte)
  else_body.span.end_byte.should eq(ending.start_byte)
end

private def parser_slice_assert_prefix_if_empty_then_with_else(source : String) : Nil
  result = parser_slice_result(source)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  result.issue.should be_nil

  tree = result.tree.not_nil!
  result.root.should eq(tree.root)
  control = tree.resolve(tree.root)
  control.kind.should eq(AdamasV2::SyntaxNodeKind::If)
  control.span.start_byte.should eq(0_i64)
  control.span.end_byte.should eq(source.bytesize.to_i64)
  parser_span_text(control.span, result.revision).should eq(source)
  control.children.size.should eq(3)

  condition, then_body, else_body = control.children.map { |ref| tree.resolve(ref) }
  condition.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
  condition.value.should eq("true")
  parser_span_text(condition.span, result.revision).should eq("true")
  then_body.kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
  then_body.children.should be_empty
  else_start = source.index("else").not_nil!.to_i64
  then_body.span.start_byte.should eq(else_start)
  then_body.span.end_byte.should eq(else_start)
  else_body.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
  else_body.value.should eq("2")
  parser_span_text(else_body.span, result.revision).should eq("2")

  ending = control.end_span.not_nil!
  parser_span_text(ending, result.revision).should eq("end")
  control.span.end_byte.should eq(ending.end_byte)
end

private def parser_slice_assert_prefix_if_with_both_arms_empty(source : String) : Nil
  result = parser_slice_result(source)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  result.issue.should be_nil

  tree = result.tree.not_nil!
  result.root.should eq(tree.root)
  control = tree.resolve(tree.root)
  control.kind.should eq(AdamasV2::SyntaxNodeKind::If)
  control.span.start_byte.should eq(0_i64)
  control.span.end_byte.should eq(source.bytesize.to_i64)
  parser_span_text(control.span, result.revision).should eq(source)
  control.children.size.should eq(3)

  condition, then_body, else_body = control.children.map { |ref| tree.resolve(ref) }
  condition.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
  condition.value.should eq("true")
  parser_span_text(condition.span, result.revision).should eq("true")
  then_body.kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
  then_body.children.should be_empty
  else_body.kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
  else_body.children.should be_empty
  ending = control.end_span.not_nil!
  ending_start = ending.start_byte
  then_body.span.start_byte.should eq(ending_start)
  then_body.span.end_byte.should eq(ending_start)
  else_body.span.start_byte.should eq(ending_start)
  else_body.span.end_byte.should eq(ending_start)
  parser_span_text(ending, result.revision).should eq("end")
  control.span.end_byte.should eq(ending.end_byte)
  source.includes?("else").should be_false
end

private def reject_forged_call_block_keyword(
  source : String,
  do_start : Int64,
  end_start : Int64,
  end_finish : Int64,
) : Nil
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("forged-block-keyword", "mem://parser-slice/forged-block-keyword", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "forged-block-keyword-tree")
  span = ->(start_byte : Int64, finish_byte : Int64) { AdamasV2::SourceSpan.new(revision, start_byte, finish_byte) }
  receiver_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  call_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  block_ref = AdamasV2::NodeRef.new(arena, 2_i64)
  wrapper_ref = AdamasV2::NodeRef.new(arena, 3_i64)
  receiver = AdamasV2::SyntaxNode.new(
    receiver_ref,
    AdamasV2::SyntaxNodeKind::Var,
    span.call(0_i64, 1_i64),
    "x",
    nil,
    [] of AdamasV2::NodeRef
  )
  call = AdamasV2::SyntaxNode.new(
    call_ref,
    AdamasV2::SyntaxNodeKind::Call,
    span.call(0_i64, 5_i64),
    "foo",
    nil,
    [receiver_ref],
    AdamasV2::CallForm::Receiver,
    span.call(2_i64, 5_i64)
  )
  block = AdamasV2::SyntaxNode.new(
    block_ref,
    AdamasV2::SyntaxNodeKind::Block,
    span.call(do_start, end_finish),
    nil,
    nil,
    [] of AdamasV2::NodeRef,
    end_span: span.call(end_start, end_finish)
  )
  wrapper = AdamasV2::SyntaxNode.new(
    wrapper_ref,
    AdamasV2::SyntaxNodeKind::CallWithBlock,
    span.call(0_i64, end_finish),
    nil,
    nil,
    [call_ref, block_ref]
  )

  expect_raises(ArgumentError) do
    AdamasV2::SyntaxTree.new(revision, arena, wrapper_ref, [receiver, call, block, wrapper])
  end
end

private def reject_forged_number_literal(
  source : String,
  node_value : String,
  raw_spelling : String,
  payload_value : Int64 | UInt64,
  kind : AdamasV2::IntegerLiteralKind,
  span_start : Int64 = 0_i64,
  span_end : Int64 = -1_i64,
) : Nil
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("forged-number", "mem://parser-slice/forged-number", "root"),
    source.to_slice
  )
  finish = span_end < 0 ? revision.byte_size : span_end
  arena = AdamasV2::ArenaId.create(revision, "forged-number-tree")
  ref = AdamasV2::NodeRef.new(arena, 0_i64)
  node = AdamasV2::SyntaxNode.new(
    ref,
    AdamasV2::SyntaxNodeKind::NumberLiteral,
    AdamasV2::SourceSpan.new(revision, span_start, finish),
    nil,
    node_value,
    [] of AdamasV2::NodeRef,
    integer_literal: AdamasV2::IntegerLiteralPayload.new(raw_spelling, payload_value, kind)
  )
  expect_raises(ArgumentError) do
    AdamasV2::SyntaxTree.new(revision, arena, ref, [node])
  end
end

private def append_forged_receiver_path(
  revision : AdamasV2::SourceRevision,
  arena : AdamasV2::ArenaId,
  nodes : Array(AdamasV2::SyntaxNode),
  name : String,
  start_byte : Int64,
) : AdamasV2::NodeRef
  segment_span = AdamasV2::SourceSpan.new(revision, start_byte, start_byte + name.bytesize.to_i64)
  segment_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  nodes << AdamasV2::SyntaxNode.new(
    segment_ref,
    AdamasV2::SyntaxNodeKind::PathSegment,
    segment_span,
    name,
    nil,
    [] of AdamasV2::NodeRef
  )
  path_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  nodes << AdamasV2::SyntaxNode.new(
    path_ref,
    AdamasV2::SyntaxNodeKind::Path,
    segment_span,
    nil,
    nil,
    [segment_ref]
  )
  path_ref
end

private def reject_forged_receiver_method_signature(source : String, expected_message : String) : Nil
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("forged-receiver-signature", "mem://parser-slice/forged-receiver", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "forged-receiver-signature-tree")
  nodes = [] of AdamasV2::SyntaxNode
  ref_at = -> { AdamasV2::NodeRef.new(arena, nodes.size.to_i64) }
  span = ->(start_byte : Int64, end_byte : Int64) { AdamasV2::SourceSpan.new(revision, start_byte, end_byte) }

  receiver_start = source.index("self").not_nil!.to_i64
  receiver_span = span.call(receiver_start, receiver_start + 4)
  receiver_ref = ref_at.call
  nodes << AdamasV2::SyntaxNode.new(
    receiver_ref,
    AdamasV2::SyntaxNodeKind::MethodSelfReceiver,
    receiver_span,
    nil,
    "self",
    [] of AdamasV2::NodeRef
  )

  method_name_start = source.index("issue").not_nil!.to_i64
  method_name_end = method_name_start + "issue".bytesize.to_i64
  has_parameters = source.includes?("(x")
  has_parentheses = source.includes?("(")
  has_result = source.includes?(": Int32")
  signature_children = [] of AdamasV2::NodeRef

  if has_parameters
    parameter_name_start = source.index("x").not_nil!.to_i64
    parameter_type_start = source.index("Int32").not_nil!.to_i64
    parameter_type = append_forged_receiver_path(revision, arena, nodes, "Int32", parameter_type_start)
    parameter_type_end = parameter_type_start + "Int32".bytesize.to_i64
    parameter_ref = ref_at.call
    nodes << AdamasV2::SyntaxNode.new(
      parameter_ref,
      AdamasV2::SyntaxNodeKind::MethodParameter,
      span.call(parameter_name_start, parameter_type_end),
      "x",
      nil,
      [parameter_type],
      name_span: span.call(parameter_name_start, parameter_name_start + 1)
    )
    signature_children << parameter_ref
  end

  signature_start = if has_parentheses
                      source.index("(").not_nil!.to_i64
                    elsif has_result
                      source.index(":").not_nil!.to_i64
                    else
                      method_name_end
                    end
  signature_end = if has_result
                    result_type_start = if has_parameters
                                          source.index("Int32", source.index("Int32").not_nil! + 1).not_nil!.to_i64
                                        else
                                          source.index("Int32").not_nil!.to_i64
                                        end
                    result_type = append_forged_receiver_path(revision, arena, nodes, "Int32", result_type_start)
                    signature_children << result_type
                    result_type_start + "Int32".bytesize.to_i64
                  elsif has_parentheses
                    source.index(")").not_nil!.to_i64 + 1
                  else
                    method_name_end
                  end

  signature_ref = ref_at.call
  nodes << AdamasV2::SyntaxNode.new(
    signature_ref,
    AdamasV2::SyntaxNodeKind::MethodSignature,
    span.call(signature_start, signature_end),
    nil,
    nil,
    signature_children
  )

  end_start = source.bytesize.to_i64 - 3
  body_ref = ref_at.call
  nodes << AdamasV2::SyntaxNode.new(
    body_ref,
    AdamasV2::SyntaxNodeKind::MethodBody,
    span.call(end_start, end_start),
    nil,
    nil,
    [] of AdamasV2::NodeRef
  )

  method_ref = ref_at.call
  method_span = span.call(0_i64, revision.byte_size)
  nodes << AdamasV2::SyntaxNode.new(
    method_ref,
    AdamasV2::SyntaxNodeKind::MethodDef,
    method_span,
    "issue",
    nil,
    [receiver_ref, signature_ref, body_ref],
    name_span: span.call(method_name_start, method_name_end),
    end_span: span.call(end_start, end_start + 3)
  )

  error = expect_raises(ArgumentError) do
    AdamasV2::SyntaxTree.new(revision, arena, method_ref, nodes)
  end
  error.message.should eq(expected_message)
end

private def append_forged_receiver_method(
  revision : AdamasV2::SourceRevision,
  arena : AdamasV2::ArenaId,
  nodes : Array(AdamasV2::SyntaxNode),
  source : String,
  corrupt_receiver_span : Bool = false,
) : AdamasV2::NodeRef
  span = ->(start_byte : Int64, end_byte : Int64) { AdamasV2::SourceSpan.new(revision, start_byte, end_byte) }
  method_start = source.index("def self.issue").not_nil!.to_i64
  receiver_start = source.index("self", method_start.to_i).not_nil!.to_i64
  name_start = source.index("issue", method_start.to_i).not_nil!.to_i64
  name_end = name_start + "issue".bytesize.to_i64
  colon_start = source.index(":", name_end.to_i).not_nil!.to_i64
  result_start = source.index("Int32", colon_start.to_i).not_nil!.to_i64
  result_end = result_start + "Int32".bytesize.to_i64
  end_start = source.index("end", result_end.to_i).not_nil!.to_i64

  receiver_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  receiver_span = corrupt_receiver_span ? span.call(receiver_start + 1, receiver_start + 4) : span.call(receiver_start, receiver_start + 4)
  nodes << AdamasV2::SyntaxNode.new(
    receiver_ref,
    AdamasV2::SyntaxNodeKind::MethodSelfReceiver,
    receiver_span,
    nil,
    "self",
    [] of AdamasV2::NodeRef
  )
  result_ref = append_forged_receiver_path(revision, arena, nodes, "Int32", result_start)
  signature_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  nodes << AdamasV2::SyntaxNode.new(
    signature_ref,
    AdamasV2::SyntaxNodeKind::MethodSignature,
    span.call(colon_start, result_end),
    nil,
    nil,
    [result_ref]
  )
  body_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  nodes << AdamasV2::SyntaxNode.new(
    body_ref,
    AdamasV2::SyntaxNodeKind::MethodBody,
    span.call(end_start, end_start),
    nil,
    nil,
    [] of AdamasV2::NodeRef
  )
  method_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  nodes << AdamasV2::SyntaxNode.new(
    method_ref,
    AdamasV2::SyntaxNodeKind::MethodDef,
    span.call(method_start, end_start + 3),
    "issue",
    nil,
    [receiver_ref, signature_ref, body_ref],
    name_span: span.call(name_start, name_end),
    end_span: span.call(end_start, end_start + 3)
  )
  method_ref
end

private def reject_forged_receiver_method_span(source : String) : Nil
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("forged-receiver-span", "mem://parser-slice/forged-receiver-span", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "forged-receiver-span-tree")
  nodes = [] of AdamasV2::SyntaxNode
  method_ref = append_forged_receiver_method(revision, arena, nodes, source, corrupt_receiver_span: true)

  error = expect_raises(ArgumentError) do
    AdamasV2::SyntaxTree.new(revision, arena, method_ref, nodes)
  end
  error.message.should eq("MethodSelfReceiver and SelfType must own one exact self token and no children")
end

private def reject_forged_receiver_signature_gap(source : String) : String
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("forged-receiver-signature-gap", "mem://parser-slice/forged-receiver-gap", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "forged-receiver-signature-gap-tree")
  nodes = [] of AdamasV2::SyntaxNode
  method_ref = append_forged_receiver_method(revision, arena, nodes, source)
  method = nodes[method_ref.index.to_i32]
  body_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  nodes << AdamasV2::SyntaxNode.new(
    body_ref,
    AdamasV2::SyntaxNodeKind::NominalBody,
    method.span,
    nil,
    nil,
    [method_ref]
  )
  path_start = source.index("Probe").not_nil!.to_i64
  path_ref = append_forged_receiver_path(revision, arena, nodes, "Probe", path_start)
  class_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  class_end_start = revision.byte_size - 3
  nodes << AdamasV2::SyntaxNode.new(
    class_ref,
    AdamasV2::SyntaxNodeKind::ClassDef,
    AdamasV2::SourceSpan.new(revision, 0_i64, revision.byte_size),
    nil,
    nil,
    [path_ref, body_ref],
    end_span: AdamasV2::SourceSpan.new(revision, class_end_start, revision.byte_size)
  )

  error = expect_raises(ArgumentError) do
    AdamasV2::SyntaxTree.new(revision, arena, class_ref, nodes)
  end
  error.message.not_nil!
end

private def reject_forged_receiver_method_owner(source : String, wrapper_kind : AdamasV2::SyntaxNodeKind?) : String
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("forged-receiver-owner", "mem://parser-slice/forged-receiver-owner", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "forged-receiver-owner-tree")
  nodes = [] of AdamasV2::SyntaxNode
  method_ref = append_forged_receiver_method(revision, arena, nodes, source)
  method = nodes[method_ref.index.to_i32]
  root = method_ref

  if wrapper = wrapper_kind
    root = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    wrapper_span = if wrapper.visibility_modifier?
                     AdamasV2::SourceSpan.new(revision, 0_i64, revision.byte_size)
                   else
                     method.span
                   end
    nodes << AdamasV2::SyntaxNode.new(
      root,
      wrapper,
      wrapper_span,
      nil,
      nil,
      [method_ref],
      visibility: wrapper.visibility_modifier? ? AdamasV2::DeclarationVisibility::Private : nil
    )
  end

  error = expect_raises(ArgumentError) do
    AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
  end
  error.message.not_nil!
end

describe AdamasV2::Parser do
  it "rejects a typed receiver signature without its required nominal owner" do
    reject_forged_receiver_method_signature(
      "def self.issue(x : Int32) : Int32\nend",
      "receiver-bearing MethodDef must be a direct NominalBody member"
    )
  end

  it "rejects an empty parenthesized receiver signature without its required nominal owner" do
    reject_forged_receiver_method_signature(
      "def self.issue() : Int32\nend",
      "receiver-bearing MethodDef must be a direct NominalBody member"
    )
  end

  it "requires a nominal owner for a receiver method without a result restriction" do
    reject_forged_receiver_method_signature(
      "def self.issue\nend",
      "receiver-bearing MethodDef must be a direct NominalBody member"
    )
  end

  it "rejects a receiver leaf whose span does not own the authored self token" do
    reject_forged_receiver_method_span("def self.issue : Int32\nend")
  end

  it "rejects call syntax hidden in a receiver method signature gap under a valid class owner" do
    parser_slice_result("class Probe\n  def self.issue : Int32\n  end\nend").status.should eq(AdamasV2::ParseStatus::Complete)
    {
      "class Probe\n  def self.issue() : Int32\n  end\nend",
      "class Probe\n  def self.issue # : Int32\n  end\nend",
    }.each do |source|
      reject_forged_receiver_signature_gap(source).should eq("MethodDef requires its exact name, signature, body, and owned end")
    end
  end

  it "requires receiver methods to sit directly in a uniquely owned nominal body" do
    standalone = "def self.issue : Int32\nend"
    reject_forged_receiver_method_owner(standalone, nil).should contain("direct NominalBody member")
    reject_forged_receiver_method_owner(standalone, AdamasV2::SyntaxNodeKind::NominalBody).should contain("final member body")
    reject_forged_receiver_method_owner(standalone, AdamasV2::SyntaxNodeKind::EnumBody).should contain("member body")
    reject_forged_receiver_method_owner(standalone, AdamasV2::SyntaxNodeKind::MethodBody).should contain("direct NominalBody member")
    reject_forged_receiver_method_owner(standalone, AdamasV2::SyntaxNodeKind::FunctionBody).should contain("direct NominalBody member")
    reject_forged_receiver_method_owner("private #{standalone}", AdamasV2::SyntaxNodeKind::VisibilityModifier).should contain("direct NominalBody member")
  end

  it "accepts a receiver method in the body of an enum" do
    source = "enum A\n  def self.issue : Int32\n  end\nend"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("forged-enum-receiver", "mem://parser-slice/forged-enum-receiver", "root"),
      source.to_slice
    )
    arena = AdamasV2::ArenaId.create(revision, "forged-enum-receiver-tree")
    nodes = [] of AdamasV2::SyntaxNode
    path_start = source.index("A").not_nil!.to_i64
    path_ref = append_forged_receiver_path(revision, arena, nodes, "A", path_start)
    method_ref = append_forged_receiver_method(revision, arena, nodes, source)
    method = nodes[method_ref.index.to_i32]
    body_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    nodes << AdamasV2::SyntaxNode.new(
      body_ref,
      AdamasV2::SyntaxNodeKind::EnumBody,
      method.span,
      nil,
      nil,
      [method_ref]
    )
    enum_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    enum_end_start = revision.byte_size - 3
    nodes << AdamasV2::SyntaxNode.new(
      enum_ref,
      AdamasV2::SyntaxNodeKind::EnumDef,
      AdamasV2::SourceSpan.new(revision, 0_i64, revision.byte_size),
      nil,
      nil,
      [path_ref, body_ref],
      end_span: AdamasV2::SourceSpan.new(revision, enum_end_start, revision.byte_size)
    )

    tree = AdamasV2::SyntaxTree.new(revision, arena, enum_ref, nodes)
    tree.resolve(body_ref).children.should eq([method_ref])
  end

  it "admits typed first-order definitions and explicit direct calls" do
    result = parser_slice_result("def add(x : Int32) : Int32; x + 1; end; add(41)")
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    result.tree.should_not be_nil
  end

  it "constructs UInt64 leaves through the direct ParserRun integer path" do
    {
      {"0_u64", "0", 0_u64},
      {"1_u64", "1", 1_u64},
      {"9_223_372_036_854_775_808_u64", "9223372036854775808", 9_223_372_036_854_775_808_u64},
      {"18_446_744_073_709_551_615_u64", "18446744073709551615", 18_446_744_073_709_551_615_u64},
    }.each do |source, normalized, expected_value|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete)
      tree = result.tree.not_nil!
      literal = tree.resolve(tree.root)
      literal.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      literal.value.should eq(normalized)
      literal.span.start_byte.should eq(0_i64)
      literal.span.end_byte.should eq(source.bytesize.to_i64)
      payload = literal.integer_literal.not_nil!
      payload.kind.should eq(AdamasV2::IntegerLiteralKind::DecimalUInt64)
      payload.raw_spelling.should eq(source)
      payload.value.should be_a(UInt64)
      payload.value.should eq(expected_value)
    end

    [{"+ 1_u64", "+"}, {"- 1_u64", "-"}].each do |source, operator|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete)
      tree = result.tree.not_nil!
      call = tree.resolve(tree.root)
      call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      call.name.should eq(operator)
      leaf = tree.resolve(call.children.first)
      leaf.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      leaf.integer_literal.not_nil!.kind.should eq(AdamasV2::IntegerLiteralKind::DecimalUInt64)
      leaf.integer_literal.not_nil!.value.should eq(1_u64)
    end
  end

  it "parses grouped bare decimal digits with their exact source payload" do
    source = "1_0"
    result = parser_slice_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    literal = tree.resolve(tree.root)
    literal.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    literal.value.should eq("10")
    literal.span.start_byte.should eq(0_i64)
    literal.span.end_byte.should eq(source.bytesize.to_i64)
    payload = literal.integer_literal.not_nil!
    payload.kind.should eq(AdamasV2::IntegerLiteralKind::Decimal)
    payload.raw_spelling.should eq(source)
    payload.value.should eq(10_i64)
  end

  it "matches Crystal's compact percent result-colon spacing at the colon" do
    source = "def h :%(x)\n  1\nend\n"
    result = parser_slice_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
    result.tree.should be_nil
    result.root.should be_nil
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
    issue.message.should eq("a space is mandatory between ':' and return type")
    span = issue.range.as(AdamasV2::SourceSpan)
    span.validate_for!(result.revision)
    parser_span_text(span, result.revision).should eq(":")
    span.start_byte.should eq(source.index(":").not_nil!.to_i64)
  end

  it "points a spaced percent literal result annotation at its opener" do
    {
      "%("  => "x)",
      "%["  => "x]",
      "%{"  => "x}",
      "%<"  => "x>",
      "%|"  => "x|",
      "%q(" => "x)",
      "%w[" => "x]",
      "%r(" => "x)",
      "%x(" => "echo)",
    }.each do |opener, tail|
      source = "# café\ndef h : #{opener}#{tail}\n  1\nend\n42\n"
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected), "#{opener}: #{result.issue.try(&.message)}"
      result.tree.should be_nil
      result.root.should be_nil
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
      issue.message.should eq("expected a type at this literal opener")
      span = issue.range.as(AdamasV2::SourceSpan)
      span.validate_for!(result.revision)
      parser_span_text(span, result.revision).should eq(opener)
      span.start_byte.should eq(source.byte_index(opener).not_nil!.to_i64)
    end
  end

  it "retains typed definition, parameter, call-form, and exact name-span ownership" do
    source = "def use(f : Int32) : Int32\n  f(2,)\nend\nuse(0)"
    result = parser_slice_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)

    definition = tree.resolve(root.children[0])
    definition.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionDef)
    definition.name.should eq("use")
    parser_span_text(definition.name_span.not_nil!, result.revision).should eq("use")
    parser_span_text(definition.span, result.revision).should eq("def use(f : Int32) : Int32\n  f(2,)\nend")

    signature = tree.resolve(definition.children[0])
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionSignature)
    signature.children.size.should eq(2)
    parameter = tree.resolve(signature.children[0])
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::Parameter)
    parameter.name.should eq("f")
    parser_span_text(parameter.name_span.not_nil!, result.revision).should eq("f")
    type_path = tree.resolve(parameter.children.first)
    type_path.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    type_path.children.size.should eq(1)
    tree.resolve(type_path.children.first).name.should eq("Int32")
    parser_span_text(type_path.span, result.revision).should eq("Int32")
    tree.resolve(signature.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Path)

    body = tree.resolve(definition.children[1])
    body.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionBody)
    body.children.size.should eq(1)
    body_call = tree.resolve(body.children.first)
    body_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    body_call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    body_call.name.should eq("f")
    parser_span_text(body_call.name_span.not_nil!, result.revision).should eq("f")
    body_call.children.size.should eq(1)
    parser_span_text(tree.resolve(body_call.children.first).span, result.revision).should eq("2")

    main_call = tree.resolve(root.children[1])
    main_call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    parser_span_text(main_call.name_span.not_nil!, result.revision).should eq("use")
    main_call.children.size.should eq(1)
    tree.nodes.each { |node| node.span.validate_for!(result.revision) }
  end

  it "parses nilable path types in function parameter and result slots" do
    source = "def f(x : String?) : String?\n  x\nend\n"
    result = parser_slice_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)

    tree = result.tree.not_nil!
    function = tree.resolve(tree.root)
    function.kind.to_s.should eq("FunctionDef")
    signature = tree.resolve(function.children.first)
    signature.kind.to_s.should eq("FunctionSignature")
    signature.children.size.should eq(2)

    parameter = tree.resolve(signature.children.first)
    parameter.kind.to_s.should eq("Parameter")
    parameter_type = tree.resolve(parameter.children.first)
    parameter_type.kind.to_s.should eq("NilableType")
    parameter_path = tree.resolve(parameter_type.children.first)
    parameter_path.kind.to_s.should eq("Path")

    parameter_start = source.index("String?").not_nil!.to_i64
    parameter_type.span.start_byte.should eq(parameter_start)
    parameter_type.span.end_byte.should eq(parameter_start + "String?".bytesize.to_i64)
    parser_span_text(parameter_type.span, result.revision).should eq("String?")
    parser_span_text(parameter_path.span, result.revision).should eq("String")

    result_type = tree.resolve(signature.children.last)
    result_type.kind.to_s.should eq("NilableType")
    result_path = tree.resolve(result_type.children.first)
    result_path.kind.to_s.should eq("Path")
    result_start = source.index("String?", parameter_start.to_i + 1).not_nil!.to_i64
    result_type.span.start_byte.should eq(result_start)
    result_type.span.end_byte.should eq(result_start + "String?".bytesize.to_i64)
    parser_span_text(result_type.span, result.revision).should eq("String?")
    parser_span_text(result_path.span, result.revision).should eq("String")

    tree.nodes.each { |node| node.span.validate_for!(result.revision) }
  end

  it "publishes recursive union, generic, and grouped types in free-function slots" do
    cases = [
      {
        "union",
        "def union_case(x : A | B) : A | B\n  x\nend\n",
        "UnionType",
        "A | B",
        ["Path", "Path"],
        ["A", "B"],
      },
      {
        "generic",
        "def generic_case(x : Array(A?)) : Array(A?)\n  x\nend\n",
        "GenericType",
        "Array(A?)",
        ["Path", "NilableType"],
        ["Array", "A?"],
      },
      {
        "grouped",
        "def grouped_case(x : (A)) : (A)\n  x\nend\n",
        "GroupedType",
        "(A)",
        ["Path"],
        ["A"],
      },
    ]

    cases.each do |label, source, expected_kind, expected_spelling, child_kinds, child_spellings|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      function = tree.resolve(tree.root)
      function.kind.to_s.should eq("FunctionDef")
      signature = tree.resolve(function.children.first)
      signature.kind.to_s.should eq("FunctionSignature")
      parameter = tree.resolve(signature.children.first)
      parameter.kind.to_s.should eq("Parameter")
      parameter_type = tree.resolve(parameter.children.first)
      parameter_type.kind.to_s.should eq(expected_kind)
      parser_span_text(parameter_type.span, result.revision).should eq(expected_spelling)
      parameter_type.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(child_kinds)
      parameter_type.children.map { |ref| parser_span_text(tree.resolve(ref).span, result.revision) }
        .should eq(child_spellings)

      result_type = tree.resolve(signature.children.last)
      result_type.kind.to_s.should eq(expected_kind)
      parser_span_text(result_type.span, result.revision).should eq(expected_spelling)
      result_type.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(child_kinds)
      result_type.children.map { |ref| parser_span_text(tree.resolve(ref).span, result.revision) }
        .should eq(child_spellings)
      tree.nodes.each { |node| node.span.validate_for!(result.revision) }
    end
  end

  it "represents typeof, nullable self, and wildcard types in supported annotations" do
    typeof_result = parser_slice_result("def deferred(value : typeof(1)) : Int32\n  value\nend\n")
    typeof_result.status.should eq(AdamasV2::ParseStatus::Complete), typeof_result.issue.try(&.message)
    typeof_result.issue.should be_nil
    typeof_tree = typeof_result.tree.not_nil!
    function = typeof_tree.resolve(typeof_tree.root)
    function.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionDef)
    signature = typeof_tree.resolve(function.children.first)
    parameter = typeof_tree.resolve(signature.children.first)
    parameter_type = typeof_tree.resolve(parameter.children.first)
    parameter_type.kind.should eq(AdamasV2::SyntaxNodeKind::TypeOf)
    parameter_type.children.size.should eq(1)
    typeof_tree.resolve(parameter_type.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)

    self_source = "def deferred(value : self?) : Int32\n  value\nend\n"
    self_result = parser_slice_result(self_source)
    self_result.status.should eq(AdamasV2::ParseStatus::Complete), self_result.issue.try(&.message)
    self_tree = self_result.tree.not_nil!
    self_function = self_tree.resolve(self_tree.root)
    self_function.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionDef)
    self_signature = self_tree.resolve(self_function.children.first)
    self_parameter = self_tree.resolve(self_signature.children.first)
    self_type = self_tree.resolve(self_parameter.children.first)
    self_type.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    parser_span_text(self_type.span, self_result.revision).should eq("self?")
    self_type.children.size.should eq(1)
    self_leaf = self_tree.resolve(self_type.children.first)
    self_leaf.kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    self_leaf.value.should eq("self")
    parser_span_text(self_leaf.span, self_result.revision).should eq("self")

    underscore_source = "def deferred(value : _) : Int32\n  value\nend\n"
    underscore_result = parser_slice_result(underscore_source)
    underscore_result.status.should eq(AdamasV2::ParseStatus::Complete), underscore_result.issue.try(&.message)
    underscore_tree = underscore_result.tree.not_nil!
    underscore_function = underscore_tree.resolve(underscore_tree.root)
    underscore_signature = underscore_tree.resolve(underscore_function.children.first)
    underscore_parameter = underscore_tree.resolve(underscore_signature.children.first)
    underscore_type = underscore_tree.resolve(underscore_parameter.children.first)
    underscore_type.kind.should eq(AdamasV2::SyntaxNodeKind::WildcardType)
    parser_span_text(underscore_type.span, underscore_result.revision).should eq("_")
  end

  it "admits zero-arity and same-line definitions, and represents empty bodies without placeholders" do
    source = "def empty() : Int32 end; def same() : Int32 7 end; empty()"
    result = parser_slice_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.children.size.should eq(3)

    empty_def = tree.resolve(root.children[0])
    empty_body = tree.resolve(empty_def.children[1])
    empty_body.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionBody)
    empty_body.children.should be_empty

    same_def = tree.resolve(root.children[1])
    same_body = tree.resolve(same_def.children[1])
    same_body.children.size.should eq(1)
    tree.resolve(same_body.children.first).value.should eq("7")

    direct_call = tree.resolve(root.children[2])
    direct_call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    direct_call.children.should be_empty
  end

  it "isolates parameter bindings while preserving direct-call syntax for bound names" do
    source = "x = 1; def use(f : Int32) : Int32; f(2); end; x"
    result = parser_slice_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.children.size.should eq(3)

    definition = tree.resolve(root.children[1])
    body = tree.resolve(definition.children[1])
    call = tree.resolve(body.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("f")
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)

    after_definition = tree.resolve(root.children[2])
    after_definition.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    after_definition.name.should eq("x")
  end

  it "classifies nested function definitions as unsupported at the nested def token without publishing a tree" do
    source = "def outer(value : Int32) : Int32\n  def inner() : Int32\n    1\n  end\n  value\nend"
    result = parser_slice_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    result.tree.should be_nil
    result.root.should be_nil

    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    issue.message.should eq("nested function definition is outside the parser slice")
    nested_def_start = source.index("def inner").not_nil!.to_i64
    case range = issue.range
    when AdamasV2::SourceSpan
      range.start_byte.should eq(nested_def_start)
      range.end_byte.should eq(nested_def_start + "def".bytesize.to_i64)
      parser_span_text(range, result.revision).should eq("def")
    else
      fail "valid UTF-8 nested-definition diagnostics must use SourceSpan"
    end
  end

  it "keeps function names and direct-call spans byte-based after a multibyte comment prefix" do
    source = "# π\ndef f(x : Int32) : Int32\n  x\nend\nf(1)"
    result = parser_slice_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    definition = tree.resolve(root.children[0])
    signature = tree.resolve(definition.children[0])
    parameter = tree.resolve(signature.children[0])
    call = tree.resolve(root.children[1])

    definition.name_span.not_nil!.start_byte.should eq(9_i64)
    definition.name_span.not_nil!.end_byte.should eq(10_i64)
    parameter.name_span.not_nil!.start_byte.should eq(11_i64)
    parameter.name_span.not_nil!.end_byte.should eq(12_i64)
    call.name_span.not_nil!.start_byte.should eq(38_i64)
    call.name_span.not_nil!.end_byte.should eq(39_i64)
    call.span.start_byte.should eq(38_i64)
    call.span.end_byte.should eq(42_i64)
    parser_span_text(definition.name_span.not_nil!, result.revision).should eq("f")
    parser_span_text(parameter.name_span.not_nil!, result.revision).should eq("x")
    parser_span_text(call.span, result.revision).should eq("f(1)")
    tree.nodes.each { |node| node.span.validate_for!(result.revision) }
  end

  it "rejects duplicate parameters at the second name and missing function terminators" do
    source = "def duplicate(value : Int32, value : Int32) : Int32\n value\nend"
    result = parser_slice_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.tree.should be_nil
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
    second = source.index("value", source.index("value").not_nil! + 1).not_nil!.to_i64
    case range = issue.range
    when AdamasV2::SourceSpan
      range.start_byte.should eq(second)
      range.end_byte.should eq(second + 5)
    else
      fail "valid UTF-8 duplicate parameter diagnostics must use SourceSpan"
    end

    missing_end_source = "def missing() : Int32\n 1\n"
    missing_end = parser_slice_result(missing_end_source)
    missing_end.status.should eq(AdamasV2::ParseStatus::Rejected)
    missing_end.tree.should be_nil
    missing_end.root.should be_nil
    missing_end_issue = missing_end.issue.not_nil!
    missing_end_issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
    missing_end_issue.message.should eq("expected 'end' to close def")
    missing_end_eof = missing_end_source.bytesize.to_i64
    case range = missing_end_issue.range
    when AdamasV2::SourceSpan
      range.start_byte.should eq(missing_end_eof)
      range.end_byte.should eq(missing_end_eof)
      parser_span_text(range, missing_end.revision).should eq("")
    else
      fail "valid UTF-8 missing function terminators must use SourceSpan"
    end

    malformed_body_at_eof = parser_slice_result("def broken() : Int32\n 1 +")
    malformed_body_at_eof.status.should eq(AdamasV2::ParseStatus::Rejected)
    malformed_body_at_eof.tree.should be_nil

    incomplete_line_continuation = parser_slice_result("def broken() : Int32\n 1 +\n")
    incomplete_line_continuation.status.should eq(AdamasV2::ParseStatus::Rejected)
    incomplete_line_continuation.tree.should be_nil
    incomplete_line_continuation.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression)
  end

  it "admits a bounded explicit if expression as a complete syntax tree" do
    result = parser_slice_result("if true\n1\nelse\n2\nend")
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    result.tree.should_not be_nil
  end

  it "projects booleans and comparisons with Crystal precedence and source spans" do
    source = "1 + 2 * 3 < 8 == true"
    result = parser_slice_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    root.name.should eq("<")
    root.span.start_byte.should eq(0_i64)
    root.span.end_byte.should eq(source.bytesize.to_i64)

    relational_left = tree.resolve(root.children[0])
    relational_left.name.should eq("+")
    product = tree.resolve(relational_left.children[1])
    product.name.should eq("*")
    equality_right = tree.resolve(root.children[1])
    equality_right.name.should eq("==")
    number = tree.resolve(equality_right.children[0])
    number.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    number.value.should eq("8")
    boolean = tree.resolve(equality_right.children[1])
    boolean.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    boolean.value.should eq("true")
    boolean.span.start_byte.should eq(17_i64)
    boolean.span.end_byte.should eq(21_i64)

    false_result = parser_slice_result("false")
    false_result.status.should eq(AdamasV2::ParseStatus::Complete)
    false_node = false_result.tree.not_nil!.resolve(false_result.tree.not_nil!.root)
    false_node.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    false_node.value.should eq("false")
    false_node.span.start_byte.should eq(0_i64)
    false_node.span.end_byte.should eq(5_i64)
    tree.nodes.each { |node| node.span.validate_for!(result.revision) }

    relational_outer = parser_slice_result("1 < 2 == true").tree.not_nil!
    relational_root = relational_outer.resolve(relational_outer.root)
    relational_root.name.should eq("<")
    relational_root_rhs = relational_outer.resolve(relational_root.children[1])
    relational_root_rhs.name.should eq("==")
    equality_inner = parser_slice_result("1 == 2 < 3").tree.not_nil!
    equality_inner_root = equality_inner.resolve(equality_inner.root)
    equality_inner_root.name.should eq("<")
    equality_inner_left = equality_inner.resolve(equality_inner_root.children[0])
    equality_inner_left.name.should eq("==")
  end

  it "parses bounded if/while controls with direct single-body nodes" do
    source = "if true\n 1\nelse\n 2\nend"
    result = parser_slice_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    root.span.start_byte.should eq(0_i64)
    root.span.end_byte.should eq(source.bytesize.to_i64)
    root.children.size.should eq(3)
    tree.resolve(root.children[0]).kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    tree.resolve(root.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    tree.resolve(root.children[2]).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)

    semicolon_source = "if true; 1; else; 2; end"
    semicolon_result = parser_slice_result(semicolon_source)
    semicolon_result.status.should eq(AdamasV2::ParseStatus::Complete)
    semicolon_tree = semicolon_result.tree.not_nil!
    semicolon_root = semicolon_tree.resolve(semicolon_tree.root)
    semicolon_root.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    semicolon_root.children.map { |child| semicolon_tree.resolve(child).kind }.should eq([
      AdamasV2::SyntaxNodeKind::BoolLiteral,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
    ])

    loop_source = "i = 0; while i < 2; i = i + 1; end"
    loop_result = parser_slice_result(loop_source)
    loop_result.status.should eq(AdamasV2::ParseStatus::Complete)
    loop_tree = loop_result.tree.not_nil!
    loop_root = loop_tree.resolve(loop_tree.root)
    loop_root.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    loop_node = loop_tree.resolve(loop_root.children[1])
    loop_node.kind.should eq(AdamasV2::SyntaxNodeKind::While)
    loop_node.children.size.should eq(2)
    loop_tree.nodes.each { |node| node.span.validate_for!(loop_result.revision) }

    factorial = "n = 5; acc = 1; i = 1; while i <= n\n acc = acc * i\n i = i + 1\nend; acc"
    factorial_result = parser_slice_result(factorial)
    factorial_result.status.should eq(AdamasV2::ParseStatus::Complete)
    factorial_tree = factorial_result.tree.not_nil!
    factorial_root = factorial_tree.resolve(factorial_tree.root)
    factorial_while = factorial_root.children.map { |child| factorial_tree.resolve(child) }.find(&.kind.while?).not_nil!
    factorial_body = factorial_tree.resolve(factorial_while.children[1])
    factorial_body.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    factorial_body.children.size.should eq(2)
    factorial_tree.nodes.each { |node| node.span.validate_for!(factorial_result.revision) }
  end

  it "publishes a prefix If without else in semicolon and newline forms" do
    parser_slice_assert_prefix_if_without_else("if true; 1; end")
    parser_slice_assert_prefix_if_without_else("if true\n1\nend")
  end

  it "publishes an explicit empty then arm before an else arm" do
    parser_slice_assert_prefix_if_empty_then_with_else("if true; else; 2; end")
  end

  it "publishes an If with both arms empty when no else arm is written" do
    parser_slice_assert_prefix_if_with_both_arms_empty("if true; end")
  end

  it "rejects missing terminators and publishes an empty While body at its end anchor" do
    {
      "if true; 1"                     => AdamasV2::ParseStatus::Rejected,
      "if true; else; 2"               => AdamasV2::ParseStatus::Rejected,
      "while false; 1"                 => AdamasV2::ParseStatus::Rejected,
      "if true; then; 1; else; 2; end" => AdamasV2::ParseStatus::Rejected,
      "while false; end"               => AdamasV2::ParseStatus::Complete,
      "if true 1 else 2 end"           => AdamasV2::ParseStatus::Unsupported,
    }.each do |source, expected_status|
      result = parser_slice_result(source)
      result.status.should eq(expected_status)
      result.tree.should be_nil unless expected_status.complete?
    end

    empty_while_source = "while false; end"
    empty_while_result = parser_slice_result(empty_while_source)
    empty_while_result.status.should eq(AdamasV2::ParseStatus::Complete)
    empty_while_tree = empty_while_result.tree.not_nil!
    empty_while = empty_while_tree.resolve(empty_while_tree.root)
    empty_while.kind.should eq(AdamasV2::SyntaxNodeKind::While)
    empty_while.children.size.should eq(2)
    empty_while_tree.resolve(empty_while.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    empty_while_body = empty_while_tree.resolve(empty_while.children.last)
    empty_while_body.kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
    empty_while_body.children.should be_empty
    empty_while_end_start = empty_while.span.end_byte - "end".bytesize.to_i64
    empty_while_end = AdamasV2::SourceSpan.new(empty_while_result.revision, empty_while_end_start, empty_while.span.end_byte)
    parser_span_text(empty_while_end, empty_while_result.revision).should eq("end")
    empty_while_body.span.start_byte.should eq(empty_while_end_start)
    empty_while_body.span.end_byte.should eq(empty_while_end_start)

    {"if true; 1", "if true; else; 2", "while false; 1"}.each do |source|
      result = parser_slice_result(source)
      result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
      range = result.issue.not_nil!.range.as(AdamasV2::SourceSpan)
      range.start_byte.should eq(source.bytesize.to_i64)
      range.end_byte.should eq(source.bytesize.to_i64)
    end

    then_source = "if true; then; 1; else; 2; end"
    then_issue = parser_slice_result(then_source).issue.not_nil!
    then_issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
    then_issue.range.as(AdamasV2::SourceSpan).start_byte.should eq(9_i64)

    {"else", "elsif true; 1; end", "end", "1; else", "if true; 1; else; 2; else; 3; end"}.each do |source|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected)
      result.tree.should be_nil
    end
  end

  it "parses precedence and all four plus-spacing forms into the same call shape" do
    results = ["1+2", "1 +2", "1+ 2", "1 + 2"].map { |source| parser_slice_result(source) }
    results.each { |result| result.status.should eq(AdamasV2::ParseStatus::Complete) }

    results.each do |result|
      tree = result.tree.not_nil!
      root = tree.resolve(tree.root)
      root.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      root.name.should eq("+")
      root.children.size.should eq(2)
    end

    result = parser_slice_result("1 + 2 * 3")
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    root.name.should eq("+")
    right = tree.resolve(root.children[1])
    right.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    right.name.should eq("*")
  end

  it "checks signed command and unary shapes when those valid forms are admitted" do
    {"-1" => "-1", "+1" => "+1", "-2147483648" => "-2147483648", "+2147483648" => "+2147483648", "2147483648" => "2147483648"}.each do |source, value|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete)
      tree = result.tree.not_nil!
      number = tree.resolve(tree.root)
      number.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      number.value.should eq(value)
      number.span.start_byte.should eq(0_i64)
      number.span.end_byte.should eq(source.bytesize.to_i64)
    end

    {"- 1" => "-", "+ 1" => "+", "- -2" => "-", "+ -2" => "+", "-+2" => "-", "+-2" => "+"}.each do |source, operator|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete)
      tree = result.tree.not_nil!
      node = tree.resolve(tree.root)
      node.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      node.name.should eq(operator)
      node.children.size.should eq(1)
      node.span.start_byte.should eq(0_i64)
      node.span.end_byte.should eq(source.bytesize.to_i64)
    end

    {"1-2", "1 -2", "1- 2", "1 - 2"}.each do |source|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete)
      tree = result.tree.not_nil!
      root = tree.resolve(tree.root)
      root.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      root.name.should eq("-")
      root.children.size.should eq(2)
      right = tree.resolve(root.children[1])
      right.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      right.value.should eq("2")
      source.index('2').not_nil!.should eq(right.span.start_byte.to_i)
      right.span.end_byte.should eq(right.span.start_byte + 1)
      root.span.start_byte.should eq(0_i64)
      root.span.end_byte.should eq(source.bytesize.to_i64)
    end

    {"1 + -2" => "+", "1+-2" => "+", "1-+2" => "-", "1 + - 2" => "+", "1 * - 2" => "*", "- 2 * 3" => "*", "-2 * 3" => "*", "1 * 2 - 3" => "-", "1 - 2 * 3" => "-"}.each do |source, root_name|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete)
      tree = result.tree.not_nil!
      root = tree.resolve(tree.root)
      root.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      root.name.should eq(root_name)
      root.children.size.should eq(2)
    end

    nested_unary = parser_slice_result("- - 2")
    nested_unary.status.should eq(AdamasV2::ParseStatus::Complete)
    nested_tree = nested_unary.tree.not_nil!
    unary_root = nested_tree.resolve(nested_tree.root)
    unary_root.name.should eq("-")
    unary_root.children.size.should eq(1)
    inner_unary = nested_tree.resolve(unary_root.children.first)
    inner_unary.name.should eq("-")
    inner_unary.children.size.should eq(1)

    {"-+-2" => ["-", "+"], "- + - 2" => ["-", "+", "-"]}.each do |source, operators|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete)
      tree = result.tree.not_nil!
      current = tree.resolve(tree.root)
      operators.each do |operator|
        current.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
        current.name.should eq(operator)
        current.children.size.should eq(1)
        current = tree.resolve(current.children.first)
      end
      current.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      current.value.should eq(source == "-+-2" ? "-2" : "2")
    end

    {"1*-2" => "*", "1*+2" => "*", "1<-2" => "<", "1<=-2" => "<=", "1==-2" => "==", "1!=+2" => "!=", "1>=+2" => ">="}.each do |source, operator|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete)
      tree = result.tree.not_nil!
      root = tree.resolve(tree.root)
      root.name.should eq(operator)
      root.children.size.should eq(2)
      right = tree.resolve(root.children[1])
      right.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      right.value.should eq(source.ends_with?("+2") ? "+2" : "-2")
    end

    compact_assignment = parser_slice_result("x=-2147483648")
    compact_assignment.status.should eq(AdamasV2::ParseStatus::Complete)
    assignment_tree = compact_assignment.tree.not_nil!
    assignment_root = assignment_tree.resolve(assignment_tree.root)
    assignment_root.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    assigned_value = assignment_tree.resolve(assignment_root.children[1])
    assigned_value.value.should eq("-2147483648")
    assigned_value.span.start_byte.should eq(2_i64)
    assigned_value.span.end_byte.should eq(13_i64)

    {"foo -2" => ["-2", "number"], "foo +2" => ["+2", "number"], "foo -bar" => ["-", "unary"]}.each do |source, expected|
      result = parser_slice_result(source)
      if expected[1] == "unary" && result.status == AdamasV2::ParseStatus::Unsupported
        result.tree.should be_nil
        result.root.should be_nil
        result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
        next
      end
      result.status.should eq(AdamasV2::ParseStatus::Complete), source
      tree = result.tree.not_nil!
      command = tree.resolve(tree.root)
      command.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      command.name.should eq("foo")
      command.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
      command.children.size.should eq(1)
      argument = tree.resolve(command.children.first)
      parser_span_text(argument.span, result.revision).should eq(source.byte_slice(4, source.bytesize - 4))
      if expected[1] == "number"
        argument.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
        argument.value.should eq(expected[0])
      else
        argument.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
        argument.name.should eq(expected[0])
        argument.call_form.should eq(AdamasV2::CallForm::Operator)
        argument.children.size.should eq(1)
        operand = tree.resolve(argument.children.first)
        operand.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
        operand.name.should eq("bar")
        operand.call_form.should eq(AdamasV2::CallForm::Implicit)
      end
    end
    {"foo-2", "foo + 2", "a = 1; a -2", "a = 1; a +2"}.each do |source|
      parser_slice_result(source).status.should eq(AdamasV2::ParseStatus::Complete)
    end

    {"x=1; x- -bar", "x=1; x - -bar"}.each do |source|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete)
      tree = result.tree.not_nil!
      expressions = tree.resolve(tree.root)
      expressions.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
      subtraction = tree.resolve(expressions.children[1])
      subtraction.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      subtraction.name.should eq("-")
      subtraction.children.size.should eq(2)
      unary = tree.resolve(subtraction.children[1])
      unary.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      unary.name.should eq("-")
      unary.children.size.should eq(1)
      unary_argument = tree.resolve(unary.children.first)
      unary_argument.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      unary_argument.name.should eq("bar")
    end
  end

  it "rejects compound assignment on numeric literals at the operator" do
    {"1-=2", "1+=2"}.each do |source|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected)
      result.tree.should be_nil
      result.root.should be_nil

      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::InvalidAssignmentTarget)
      operator = source.index(source.includes?("+=") ? "+=" : "-=").not_nil!.to_i64
      range = issue.range.as(AdamasV2::SourceSpan)
      range.start_byte.should eq(operator)
      range.end_byte.should eq(operator + 2)
    end

    {"1!==2", "1**2"}.each do |source|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported)
      result.tree.should be_nil
      result.root.should be_nil
    end

    triple_equal = parser_slice_result("1===2")
    triple_equal.status.should eq(AdamasV2::ParseStatus::Complete), triple_equal.issue.try(&.message)
    triple_tree = triple_equal.tree.not_nil!
    triple_call = triple_tree.resolve(triple_tree.root)
    triple_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    triple_call.call_form.should eq(AdamasV2::CallForm::Operator)
    triple_call.name.should eq("===")
    triple_call.children.size.should eq(2)
    triple_tree.resolve(triple_call.children.first).value.should eq("1")
    triple_tree.resolve(triple_call.children.last).value.should eq("2")
    triple_span = triple_call.name_span.not_nil!
    parser_span_text(triple_span, triple_equal.revision).should eq("===")
    triple_span.end_byte.should eq(triple_span.start_byte + 3)

    parser_slice_result("-9223372036854775808").status.should eq(AdamasV2::ParseStatus::Complete)
    parser_slice_result("-9223372036854775809").status.should eq(AdamasV2::ParseStatus::Unsupported)
  end

  it "locates unsupported exponentiation at its operator" do
    {
      "a ** 2",
      "a**2",
      "a ** 2\nkeep",
      "a ** options",
      "a = 2\na ** options",
      "a**# comment after operator\n  2",
      "def f(a : Int32)\n  a **\n    2\nend",
    }.each do |source|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
      result.tree.should be_nil
      result.root.should be_nil

      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
      issue.message.should contain("exponentiation")
      operator_start = source.index("**").not_nil!.to_i64
      range = issue.range.as(AdamasV2::SourceSpan)
      range.start_byte.should eq(operator_start)
      range.end_byte.should eq(operator_start + 2)
      parser_span_text(range, result.revision).should eq("**")
    end

    {
      "invoke **options",
      "invoke **2",
      "a **2",
      "a = 2\na **2",
      "def f(a : Int32)\n  a **2\nend",
    }.each do |source|
      double_splat = parser_slice_result(source)
      double_splat.status.should eq(AdamasV2::ParseStatus::Unsupported)
      double_splat.issue.not_nil!.message.should_not contain("exponentiation")
    end

    {"a * * 2"}.each do |source|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported)
      result.issue.not_nil!.message.should_not contain("exponentiation")
    end

    spaced_left_attached_right = parser_slice_result("a = 2; b = a **2\nputs b")
    spaced_left_attached_right.status.should eq(AdamasV2::ParseStatus::Unsupported)
    spaced_left_attached_right.tree.should be_nil
    spaced_left_attached_right.root.should be_nil
    spaced_left_issue = spaced_left_attached_right.issue.not_nil!
    spaced_left_issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    spaced_left_issue.message.should_not contain("exponentiation")
    spaced_left_range = spaced_left_issue.range.as(AdamasV2::SourceSpan)
    spaced_left_range.start_byte.should eq("a = 2; b = a ".bytesize.to_i64)
    spaced_left_range.end_byte.should eq(spaced_left_range.start_byte + 2_i64)
    parser_span_text(spaced_left_range, spaced_left_attached_right.revision).should eq("**")

    compound_assignment = parser_slice_result("a **= 2")
    compound_assignment.status.should eq(AdamasV2::ParseStatus::Rejected)
    compound_assignment.issue.not_nil!.message.should contain("compound assignment")

    {"a * 2", "a * (2)", "a * -2"}.each do |source|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    end
  end

  it "locates exponentiation continued after a newline at the double-star operator" do
    {
      "a = 2\na **\n  2",
      "a = 2\r\na **\r\n  2",
      "a = 2\na ** # comment after operator\n  2",
    }.each do |source|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
      result.tree.should be_nil
      result.root.should be_nil

      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
      issue.message.should contain("exponentiation")
      operator_start = source.index("**").not_nil!.to_i64
      range = issue.range.as(AdamasV2::SourceSpan)
      range.start_byte.should eq(operator_start)
      range.end_byte.should eq(operator_start + 2)
      parser_span_text(range, result.revision).should eq("**")
    end

    no_gap_before_comment = parser_slice_result("a = 2\na **# comment after operator\n  2")
    no_gap_before_comment.status.should eq(AdamasV2::ParseStatus::Unsupported)
    no_gap_before_comment.issue.not_nil!.message.should_not contain("exponentiation")
  end

  it "keeps double-splat calls on the generic refusal path in both profiles" do
    AdamasV2::SourceLanguageProfile.values.each do |profile|
      {"invoke **options", "invoke **2"}.each do |source|
        result = parser_slice_result(source, language_profile: profile)
        result.status.should eq(AdamasV2::ParseStatus::Unsupported), profile.to_s
        result.issue.not_nil!.message.should_not contain("exponentiation"), profile.to_s
      end
    end
  end

  it "preserves not-equal and call-suffix spellings beside prefix not" do
    comparison = parser_slice_result("1 != 2")
    comparison.status.should eq(AdamasV2::ParseStatus::Complete)
    comparison_root = comparison.tree.not_nil!.resolve(comparison.tree.not_nil!.root)
    comparison_root.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    comparison_root.name.should eq("!=")

    suffix = parser_slice_result("foo!")
    suffix.status.should eq(AdamasV2::ParseStatus::Complete)
    suffix_root = suffix.tree.not_nil!.resolve(suffix.tree.not_nil!.root)
    suffix_root.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    suffix_root.name.should eq("foo!")

    {"1 !== 2", "value !~ pattern"}.each do |source|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), source
      result.tree.should be_nil, source
      result.root.should be_nil, source
    end
  end

  it "rejects Crystal's forbidden prefix and postfix increment/decrement spellings" do
    {
      "1--2" => {2_i64, "postfix decrement is not supported, use `exp -= 1`"},
      "--1"  => {1_i64, "postfix decrement is not supported, use `exp -= 1`"},
      "1++2" => {2_i64, "postfix increment is not supported, use `exp += 1`"},
      "++1"  => {1_i64, "postfix increment is not supported, use `exp += 1`"},
    }.each do |source, expected|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected)
      result.tree.should be_nil
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
      range = issue.range.as(AdamasV2::SourceSpan)
      range.start_byte.should eq(expected[0])
      range.end_byte.should eq(expected[0])
      issue.message.should eq(expected[1])
    end
  end

  it "preserves the unsupported top-level class-variable compound-assignment mapping" do
    source = "@@x += 1"
    result = parser_slice_result(source)

    result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    result.tree.should be_nil
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    issue.message.should eq("ClassVariable OpAssign is only admitted at a method statement or local-assignment RHS entry")
    operator = source.index("+=").not_nil!.to_i64
    range = issue.range.as(AdamasV2::SourceSpan)
    range.start_byte.should eq(operator)
    range.end_byte.should eq(operator + 2)
  end

  it "does not reinterpret a bound command-splat receiver as multiplication" do
    source = "a = 1; a *2"
    result = parser_slice_result(source)

    if result.status == AdamasV2::ParseStatus::Unsupported
      result.tree.should be_nil
      result.root.should be_nil
    else
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      expressions = tree.resolve(tree.root)
      expressions.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
      expressions.children.size.should eq(2)

      assignment = tree.resolve(expressions.children.first)
      assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
      assignment.children.size.should eq(2)
      target = tree.resolve(assignment.children.first)
      target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      target.name.should eq("a")
      assigned_value = tree.resolve(assignment.children.last)
      assigned_value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      assigned_value.value.should eq("1")

      command = tree.resolve(expressions.children.last)
      command.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      command.name.should eq("a")
      command.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
      command.children.size.should eq(1)
      splat = tree.resolve(command.children.first)
      splat.kind.should eq(AdamasV2::SyntaxNodeKind::CallArgumentSplat)
      splat.children.size.should eq(1)
      argument = tree.resolve(splat.children.first)
      argument.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      argument.value.should eq("2")
      parser_span_text(command.span, result.revision).should eq("a *2")
      parser_span_text(argument.span, result.revision).should eq("2")
    end
  end

  it "matches Crystal's name-sensitive signed and splat argument spacing" do
    {"foo +1" => ["foo", "+1", "number"], "foo +bar" => ["foo", "+", "unary"], "foo? +1" => ["foo?", "+1", "number"]}.each do |source, expected|
      result = parser_slice_result(source)
      if expected[2] == "unary" && result.status == AdamasV2::ParseStatus::Unsupported
        result.tree.should be_nil
        result.root.should be_nil
        result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
        next
      end
      result.status.should eq(AdamasV2::ParseStatus::Complete), source
      tree = result.tree.not_nil!
      command = tree.resolve(tree.root)
      command.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      command.name.should eq(expected[0])
      command.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
      command.children.size.should eq(1)
      argument = tree.resolve(command.children.first)
      parser_span_text(argument.span, result.revision).should eq(source.byte_slice(source.index(' ').not_nil! + 1, source.bytesize - source.index(' ').not_nil! - 1))
      if expected[2] == "number"
        argument.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
        argument.value.should eq(expected[1])
      else
        argument.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
        argument.name.should eq(expected[1])
        argument.call_form.should eq(AdamasV2::CallForm::Operator)
        argument.children.size.should eq(1)
        operand = tree.resolve(argument.children.first)
        operand.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
        operand.name.should eq("bar")
        operand.call_form.should eq(AdamasV2::CallForm::Implicit)
      end
    end

    {"foo *2", "foo *bar", "foo? *2"}.each do |source|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), source
      tree = result.tree.not_nil!
      command = tree.resolve(tree.root)
      command.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      command.name.should eq(source.starts_with?("foo?") ? "foo?" : "foo")
      command.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
      command.children.size.should eq(1)

      splat = tree.resolve(command.children.first)
      splat.kind.should eq(AdamasV2::SyntaxNodeKind::CallArgumentSplat)
      splat.children.size.should eq(1)
      expected_splat = source.byte_slice(source.index(' ').not_nil! + 1, source.bytesize - source.index(' ').not_nil! - 1)
      parser_span_text(splat.span, result.revision).should eq(expected_splat)
      operand = tree.resolve(splat.children.first)
      if expected_splat == "*bar"
        operand.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
        operand.name.should eq("bar")
        operand.call_form.should eq(AdamasV2::CallForm::Implicit)
      else
        operand.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
        operand.value.should eq("2")
      end
      parser_span_text(operand.span, result.revision).should eq(expected_splat.byte_slice(1, expected_splat.bytesize - 1))
    end

    {"foo bar" => "bar", "foo 1" => "1"}.each do |source, argument_source|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete)
      tree = result.tree.not_nil!
      command = tree.resolve(tree.root)
      command.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      command.name.should eq("foo")
      command.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
      command.children.size.should eq(1)
      argument = tree.resolve(command.children.first)
      parser_span_text(argument.span, result.revision).should eq(argument_source)
      if argument_source == "bar"
        argument.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
        argument.name.should eq("bar")
        argument.call_form.should eq(AdamasV2::CallForm::Implicit)
      else
        argument.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
        argument.value.should eq("1")
      end
    end

    ["foo+1", "foo+ 1", "foo + 1", "foo*2", "foo* 2", "foo * 2", "1 *2", "(foo) +1", "(foo) *2",
     "a = 1; a+1", "a = 1; a +1", "a = 1; a+ 1", "a = 1; a + 1", "a = 1; a*2", "a = 1; a* 2", "a = 1; a * 2"].each do |source|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete)
    end
  end

  it "retains pin-shaped parenthesis wrappers and source spans" do
    result = parser_slice_result("2 * (3 + 4)")
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    argument = tree.resolve(root.children[1])
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    grouped = tree.resolve(argument.children.first)
    grouped.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    grouped.name.should eq("+")
    argument.span.start_byte.should eq(4_i64)
    argument.span.end_byte.should eq(11_i64)

    wrapped = parser_slice_result("(2 * (3 + 4))")
    wrapped.status.should eq(AdamasV2::ParseStatus::Complete)
    wrapped_root = wrapped.tree.not_nil!.resolve(wrapped.tree.not_nil!.root)
    wrapped_root.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
  end

  it "keeps fresh scope and distinguishes initializing from an existing binding" do
    first = parser_slice_result("a")
    first.status.should eq(AdamasV2::ParseStatus::Complete)
    first_tree = first.tree.not_nil!
    first_root = first_tree.resolve(first_tree.root)
    first_root.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    first_root.name.should eq("a")

    reassigned = parser_slice_result("a = 1; a = a + 1")
    reassigned.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = reassigned.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    root.children.size.should eq(2)
    second_assignment = tree.resolve(root.children[1])
    rhs = tree.resolve(second_assignment.children[1])
    receiver = tree.resolve(rhs.children[0])
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    receiver.name.should eq("a")

    self_init = parser_slice_result("a = a")
    self_init.status.should eq(AdamasV2::ParseStatus::Rejected)
    self_init.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::SelfInitialization)
    self_init.tree.should be_nil
    self_init.root.should be_nil
  end

  it "treats suffix names as calls but rejects them as assignment targets" do
    {"foo?", "foo!"}.each do |source|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete)
      node = result.tree.not_nil!.resolve(result.tree.not_nil!.root)
      node.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      node.name.should eq(source)
    end

    {"foo? = 1", "foo! = 1"}.each do |source|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected)
      result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::InvalidAssignmentTarget)
      result.tree.should be_nil
    end
  end

  it "accepts only the bounded integer and statement-separator forms" do
    {"", "0", "1", "2147483647", "a = 1; a + 2", "a = 1\na + 2", "1\r\n2\r\n", "# comment\n1"}.each do |source|
      parser_slice_result(source).status.should eq(AdamasV2::ParseStatus::Complete)
    end

    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("parser-spec", "mem://utf8-span", "root"),
      "café = 1; café + 2".to_slice
    )
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = parsed.tree.not_nil!
    tree.nodes.each { |node| node.span.validate_for!(revision) }
    café = tree.nodes.find { |node| node.kind.var? && node.name == "café" }.not_nil!
    café.span.end_byte.should eq(5_i64)
  end

  it "represents empty and separator-only files as zero-width Nop" do
    {"", " ", "\n", "# comment", ";", ";;", " # comment\n;"}.each do |source|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete)
      tree = result.tree.not_nil!
      root = tree.resolve(tree.root)
      root.kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
      root.span.start_byte.should eq(0_i64)
      root.span.end_byte.should eq(0_i64)
      root.span.validate_for!(result.revision)
    end
  end

  it "rejects malformed admitted forms with no tree" do
    {
      "1 + )"    => AdamasV2::ParseIssueCode::ExpectedExpression,
      "a ="      => AdamasV2::ParseIssueCode::ExpectedExpression,
      ")"        => AdamasV2::ParseIssueCode::UnexpectedToken,
      "end"      => AdamasV2::ParseIssueCode::UnexpectedToken,
      "then"     => AdamasV2::ParseIssueCode::UnexpectedToken,
      "01"       => AdamasV2::ParseIssueCode::LeadingZeroInteger,
      "01e2"     => AdamasV2::ParseIssueCode::LeadingZeroInteger,
      "foo? = 1" => AdamasV2::ParseIssueCode::InvalidAssignmentTarget,
      "a = a"    => AdamasV2::ParseIssueCode::SelfInitialization,
    }.each do |source, expected_issue|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected)
      result.issue.not_nil!.code.should eq(expected_issue)
      result.tree.should be_nil
      result.root.should be_nil
    end

    leading_zero = parser_slice_result("01").issue.not_nil!
    leading_zero.range.should be_a(AdamasV2::RawByteRange)
    offending = leading_zero.range.as(AdamasV2::RawByteRange)
    offending.start_byte.should eq(0_i64)
    offending.end_byte.should eq(1_i64)
  end

  it "reports a byte-zero grammar error before an unread lexical terminal" do
    result = parser_slice_result(")\n\"unterminated")
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.tree.should be_nil
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
    range = issue.range.as(AdamasV2::SourceSpan)
    range.start_byte.should eq(0_i64)
    range.end_byte.should eq(1_i64)
  end

  it "reports a later grammar error before an unread lexical terminal" do
    result = parser_slice_result("1; )\n\"unterminated")
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.tree.should be_nil
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
    range = issue.range.as(AdamasV2::SourceSpan)
    range.start_byte.should eq(3_i64)
    range.end_byte.should eq(4_i64)
  end

  it "preserves A::? precedence over a later lexical terminal and invalid UTF-8 remains whole-source" do
    source = "A::?\n\"unterminated"
    result = parser_slice_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.tree.should be_nil
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
    range = issue.range.as(AdamasV2::SourceSpan)
    range.start_byte.should eq(3_i64)
    range.end_byte.should eq(4_i64)

    invalid_bytes = Bytes['A'.ord.to_u8, ':'.ord.to_u8, ':'.ord.to_u8, '?'.ord.to_u8, '\n'.ord.to_u8, 0xff_u8]
    unit = AdamasV2::SourceUnitKey.new("parser-spec", "mem://parser-slice/a-double-colon-question", "root")
    invalid_revision = AdamasV2::SourceRevision.capture(unit, invalid_bytes)
    invalid = AdamasV2::Parser.new(invalid_revision).parse
    invalid.status.should eq(AdamasV2::ParseStatus::Rejected)
    invalid.tree.should be_nil
    invalid_issue = invalid.issue.not_nil!
    invalid_issue.code.should eq(AdamasV2::ParseIssueCode::InvalidEncoding)
    invalid_range = invalid_issue.range.as(AdamasV2::RawByteRange)
    invalid_range.start_byte.should eq(5_i64)
    invalid_range.end_byte.should eq(6_i64)
  end

  it "keeps a demanded leading-zero error ahead of a later grammar error" do
    result = parser_slice_result("01\n)")
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::LeadingZeroInteger)
    range = issue.range.as(AdamasV2::RawByteRange)
    range.start_byte.should eq(0_i64)
    range.end_byte.should eq(1_i64)
  end

  it "reports an unterminated string demanded after a compound-operator newline" do
    source = "class A\n  def f\n    @@x +=\n      \"unterminated"
    result = parser_slice_result(source)

    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.tree.should be_nil
    result.root.should be_nil
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::LexicalError)
    issue.message.should eq("Unterminated string literal")
    quote = source.index("\"unterminated").not_nil!.to_i64
    range = issue.range.as(AdamasV2::RawByteRange)
    range.start_byte.should eq(quote)
    range.end_byte.should eq(quote + 1)
  end

  it "maps a lexical terminal demanded through current-token access" do
    result = parser_slice_result("class A(\"unterminated")

    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.tree.should be_nil
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::LexicalError)
    issue.message.should eq("Unterminated string literal")
    range = issue.range.as(AdamasV2::RawByteRange)
    range.start_byte.should eq(8_i64)
    range.end_byte.should eq(9_i64)
  end

  it "includes an adjacent signed-literal sign in a leading-zero parse diagnostic" do
    {
      "+01"    => {0_i64, 2_i64},
      "1+-01"  => {2_i64, 4_i64},
      "1==-01" => {3_i64, 5_i64},
      "x=-01"  => {2_i64, 4_i64},
    }.each do |source, expected_range|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected)
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::LeadingZeroInteger)
      issue.range.should be_a(AdamasV2::RawByteRange)
      range = issue.range.as(AdamasV2::RawByteRange)
      range.start_byte.should eq(expected_range[0])
      range.end_byte.should eq(expected_range[1])
    end
  end

  it "anchors rejected diagnostics at the pinned source token or EOF" do
    {
      {"foo? = 1", 5_i64, 6_i64},
      {"foo! = 1", 5_i64, 6_i64},
      {"café = )", 8_i64, 9_i64},
      {"x\ncafé = )", 10_i64, 11_i64},
      {"a = a", 4_i64, 5_i64},
      {"1 + )", 4_i64, 5_i64},
      {"a =", 3_i64, 3_i64},
      {"(", 1_i64, 1_i64},
    }.each do |source, expected_start, expected_end|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected)
      range = result.issue.not_nil!.range
      range.should be_a(AdamasV2::SourceSpan)
      span = range.as(AdamasV2::SourceSpan)
      span.start_byte.should eq(expected_start)
      span.end_byte.should eq(expected_end)
    end

    zero = parser_slice_result("01").issue.not_nil!.range
    zero.should be_a(AdamasV2::RawByteRange)
    zero_range = zero.as(AdamasV2::RawByteRange)
    zero_range.start_byte.should eq(0_i64)
    zero_range.end_byte.should eq(1_i64)
  end

  it "publishes a nonempty hash expression instead of a tuple" do
    source = "{1 => 2}"
    result = parser_slice_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    hash = tree.resolve(tree.root)
    hash.kind.should eq(AdamasV2::SyntaxNodeKind::NonemptyHashLiteral)
    parser_span_text(hash.span, result.revision).should eq(source)
    hash.children.size.should eq(2)

    key = tree.resolve(hash.children[0])
    key.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    parser_span_text(key.span, result.revision).should eq("1")
    value = tree.resolve(hash.children[1])
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    parser_span_text(value.span, result.revision).should eq("2")
    key.span.end_byte.should be <= value.span.start_byte
  end

  it "parses assignment continuations across newline and comment trivia" do
    {"a =\n1", "a = #comment\n1"}.each do |source|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

      tree = result.tree.not_nil!
      assignment = tree.resolve(tree.root)
      assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
      assignment.children.size.should eq(2)
      target, value = assignment.children.map { |ref| tree.resolve(ref) }
      target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      target.name.should eq("a")
      value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      parser_span_text(target.span, result.revision).should eq("a")
      parser_span_text(value.span, result.revision).should eq("1")
      parser_span_text(assignment.span, result.revision).should eq(source)
    end
  end

  it "parses one expression in a multiline group with exact source spans" do
    source = "(\n1\n)"
    result = parser_slice_result(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    group = tree.resolve(tree.root)
    group.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    group.children.size.should eq(1)
    parser_span_text(group.span, result.revision).should eq(source)

    child = tree.resolve(group.children.first)
    child.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    child.value.should eq("1")
    parser_span_text(child.span, result.revision).should eq("1")
  end

  it "parses a bare root Return without granting execution support" do
    result = parser_slice_result("return")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    result.root.should eq(tree.root)
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::Return)
    root.children.should be_empty
  end

  it "returns Unsupported with no AST for valid syntax outside the slice" do
    {"1.0", "1e2"}.each do |source|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      floats = tree.nodes.select { |node| node.kind.number_literal? && node.float_literal }
      floats.size.should eq(1)
      literal = floats.first
      literal.float_literal.not_nil!.kind.should eq(AdamasV2::FloatLiteralKind::Float64)
      literal.float_literal.not_nil!.raw_spelling.should eq(source)
      parser_span_text(literal.span, result.revision).should eq(source)
    end

    continued_addition = parser_slice_result("1 +\n2")
    continued_addition.status.should eq(AdamasV2::ParseStatus::Complete), continued_addition.issue.try(&.message)
    addition_tree = continued_addition.tree.not_nil!
    addition = addition_tree.resolve(addition_tree.root)
    addition.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    addition.call_form.should eq(AdamasV2::CallForm::Operator)
    addition.name.should eq("+")
    addition.children.size.should eq(2)
    addition_tree.resolve(addition.children.first).value.should eq("1")
    addition_tree.resolve(addition.children.last).value.should eq("2")
    parser_span_text(addition.name_span.not_nil!, continued_addition.revision).should eq("+")

    continued_multiplication = parser_slice_result("1 *\n2")
    continued_multiplication.status.should eq(AdamasV2::ParseStatus::Complete), continued_multiplication.issue.try(&.message)
    multiplication_tree = continued_multiplication.tree.not_nil!
    multiplication = multiplication_tree.resolve(multiplication_tree.root)
    multiplication.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    multiplication.call_form.should eq(AdamasV2::CallForm::Operator)
    multiplication.name.should eq("*")
    multiplication.children.size.should eq(2)
    multiplication_tree.resolve(multiplication.children.first).value.should eq("1")
    multiplication_tree.resolve(multiplication.children.last).value.should eq("2")
    parser_span_text(multiplication.name_span.not_nil!, continued_multiplication.revision).should eq("*")
    parser_span_text(multiplication.span, continued_multiplication.revision).should eq("1 *\n2")

    {
      "(1; 2)", "(1\n2)",
      "2 ** 3",
    }.each do |source|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported)
      result.tree.should be_nil
      result.root.should be_nil
    end

    triple_equal = parser_slice_result("1 === 1")
    triple_equal.status.should eq(AdamasV2::ParseStatus::Complete), triple_equal.issue.try(&.message)
    triple_tree = triple_equal.tree.not_nil!
    triple_call = triple_tree.resolve(triple_tree.root)
    triple_call.call_form.should eq(AdamasV2::CallForm::Operator)
    triple_call.name.should eq("===")
    triple_call.children.size.should eq(2)
    triple_tree.resolve(triple_call.children.first).value.should eq("1")
    triple_tree.resolve(triple_call.children.last).value.should eq("1")
    triple_span = triple_call.name_span.not_nil!
    parser_span_text(triple_span, triple_equal.revision).should eq("===")
    triple_span.end_byte.should eq(triple_span.start_byte + 3)
  end

  it "bounds nesting, node allocation, and published AST depth" do
    defaults = AdamasV2::ParseBudget.new
    defaults.max_nesting.should eq(128)
    defaults.max_nodes.should eq(100_000)
    defaults.max_ast_depth.should eq(256)

    control_budget = AdamasV2::ParseBudget.new(max_nesting: 1)
    nested_control = parser_slice_result("while true; while true; 1; end; end", control_budget)
    nested_control.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    nested_control.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::NestingLimit)
    nested_control.tree.should be_nil

    deep_group = "(" * 4096 + "1" + ")" * 4096
    grouped = parser_slice_result(deep_group, AdamasV2::ParseBudget.new(max_nesting: 8))
    grouped.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    grouped.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::NestingLimit)
    grouped.tree.should be_nil

    unary_chain = parser_slice_result("- - - -1", AdamasV2::ParseBudget.new(max_nesting: 2))
    unary_chain.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    unary_chain.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::NestingLimit)
    unary_chain.tree.should be_nil

    parser_slice_result(("- " * 127) + "1").status.should eq(AdamasV2::ParseStatus::Complete)
    parser_slice_result(("- " * 128) + "1").status.should eq(AdamasV2::ParseStatus::Complete)
    unary_limit = parser_slice_result(("- " * 129) + "1")
    unary_limit.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    unary_limit.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::NestingLimit)

    {127, 128}.each do |depth|
      nested_calls = parser_slice_result(("f(" * depth) + "1" + (")" * depth))
      nested_calls.status.should eq(AdamasV2::ParseStatus::Complete)
      nested_calls.tree.should_not be_nil
    end
    nested_call_limit = parser_slice_result(("f(" * 129) + "1" + (")" * 129))
    nested_call_limit.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    nested_call_limit.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::NestingLimit)
    nested_call_limit.tree.should be_nil

    combined_limit = parser_slice_result("(- - 1)", AdamasV2::ParseBudget.new(max_nesting: 2))
    combined_limit.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    combined_limit.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::NestingLimit)

    many_nodes = parser_slice_result("1 + 2 + 3", AdamasV2::ParseBudget.new(max_nodes: 2))
    many_nodes.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    many_nodes.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::NodeLimit)
    many_nodes.tree.should be_nil

    long_chain = (1..300).map(&.to_s).join(" + ")
    deep_ast = parser_slice_result(long_chain, AdamasV2::ParseBudget.new(max_ast_depth: 8))
    deep_ast.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    deep_ast.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::AstDepthLimit)
    deep_ast.tree.should be_nil
  end

  it "shares the typed function and root expression node budget and withholds the tree on exhaustion" do
    function_source = "def echo(value : Int32) : Int32\n  value\nend"
    combined_source = function_source + "\n0"

    function_only = parser_slice_result(function_source)
    function_only.status.should eq(AdamasV2::ParseStatus::Complete)
    function_nodes = function_only.tree.not_nil!.nodes.size

    combined = parser_slice_result(combined_source)
    combined.status.should eq(AdamasV2::ParseStatus::Complete)
    combined_tree = combined.tree.not_nil!
    combined_root = combined_tree.resolve(combined_tree.root)
    combined_root.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    combined_root.children.size.should eq(2)
    combined_tree.resolve(combined_root.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::FunctionDef)
    combined_tree.resolve(combined_root.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)

    shared_node_count = combined_tree.nodes.size
    shared_node_count.should eq(function_nodes + 2)

    exact_budget = parser_slice_result(combined_source, AdamasV2::ParseBudget.new(max_nodes: shared_node_count))
    exact_budget.status.should eq(AdamasV2::ParseStatus::Complete)
    exact_budget.tree.not_nil!.nodes.size.should eq(shared_node_count)

    root_publication_limit = parser_slice_result(
      combined_source,
      AdamasV2::ParseBudget.new(max_nodes: shared_node_count - 1)
    )
    root_publication_limit.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    root_publication_limit.tree.should be_nil
    root_publication_limit.root.should be_nil
    issue = root_publication_limit.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::NodeLimit)
    issue.message.should eq("syntax node budget exceeded")
    case range = issue.range
    when AdamasV2::SourceSpan
      range.start_byte.should eq(0_i64)
      range.end_byte.should eq(combined_source.bytesize.to_i64)
      parser_span_text(range, root_publication_limit.revision).should eq(combined_source)
    else
      fail "valid UTF-8 root-publication diagnostics must use SourceSpan"
    end
  end

  it "rejects foreign and out-of-range node handles" do
    left = parser_slice_result("1")
    right = parser_slice_result("2")
    left.status.should eq(AdamasV2::ParseStatus::Complete)
    right.status.should eq(AdamasV2::ParseStatus::Complete)
    left_tree = left.tree.not_nil!
    right_tree = right.tree.not_nil!
    foreign = right_tree.root
    expect_raises(AdamasV2::NodeRef::OwnerMismatchError) { left_tree.resolve(foreign) }
    invalid = AdamasV2::NodeRef.new(left_tree.arena_id, 100)
    expect_raises(AdamasV2::NodeRef::InvalidIndexError) { left_tree.resolve(invalid) }
  end

  it "rejects malformed public complete-tree node shapes before publication" do
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("parser-spec", "mem://malformed-tree", "root"),
      "foo + 1".to_slice
    )
    arena = AdamasV2::ArenaId.create(revision, "syntax")
    number_ref = AdamasV2::NodeRef.new(arena, 0_i64)
    call_ref = AdamasV2::NodeRef.new(arena, 1_i64)
    number = AdamasV2::SyntaxNode.new(
      number_ref,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      AdamasV2::SourceSpan.new(revision, 6_i64, 7_i64),
      nil,
      "1",
      [] of AdamasV2::NodeRef,
      integer_literal: AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal)
    )
    one_argument_call = AdamasV2::SyntaxNode.new(
      call_ref,
      AdamasV2::SyntaxNodeKind::Call,
      AdamasV2::SourceSpan.new(revision, 0_i64, 7_i64),
      "foo",
      nil,
      [number_ref]
    )
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, arena, call_ref, [number, one_argument_call])
    end

    named_number_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("named-number", "mem://named-number", "root"),
      "1".to_slice
    )
    named_number_arena = AdamasV2::ArenaId.create(named_number_revision, "syntax")
    named_number_ref = AdamasV2::NodeRef.new(named_number_arena, 0_i64)
    named_number = AdamasV2::SyntaxNode.new(
      named_number_ref,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      AdamasV2::SourceSpan.new(named_number_revision, 0_i64, 1_i64),
      "foo",
      "1",
      [] of AdamasV2::NodeRef,
      integer_literal: AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal)
    )
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(named_number_revision, named_number_arena, named_number_ref, [named_number])
    end

    hex_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("forged-hex-payload", "mem://forged-hex-payload", "root"),
      "0xff_u8".to_slice
    )
    hex_arena = AdamasV2::ArenaId.create(hex_revision, "syntax")
    hex_ref = AdamasV2::NodeRef.new(hex_arena, 0_i64)
    matching_hex_payload = AdamasV2::IntegerLiteralPayload.new(
      "0xff_u8",
      255_i64,
      AdamasV2::IntegerLiteralKind::HexUInt8
    )
    matching_hex = AdamasV2::SyntaxNode.new(
      hex_ref,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      AdamasV2::SourceSpan.new(hex_revision, 0_i64, 7_i64),
      nil,
      "255",
      [] of AdamasV2::NodeRef,
      integer_literal: matching_hex_payload
    )
    matching_hex_tree = AdamasV2::SyntaxTree.new(hex_revision, hex_arena, hex_ref, [matching_hex])
    matching_hex_tree.resolve(hex_ref).integer_literal.not_nil!.value.should eq(255_i64)

    forged_hex_arena = AdamasV2::ArenaId.create(hex_revision, "forged-syntax")
    forged_hex_ref = AdamasV2::NodeRef.new(forged_hex_arena, 0_i64)
    forged_hex_payload = AdamasV2::IntegerLiteralPayload.new(
      "0xff_u8",
      0_i64,
      AdamasV2::IntegerLiteralKind::HexUInt8
    )
    forged_hex = AdamasV2::SyntaxNode.new(
      forged_hex_ref,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      AdamasV2::SourceSpan.new(hex_revision, 0_i64, 7_i64),
      nil,
      "0",
      [] of AdamasV2::NodeRef,
      integer_literal: forged_hex_payload
    )
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(hex_revision, forged_hex_arena, forged_hex_ref, [forged_hex])
    end

    outside_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("outside-child", "mem://outside-child", "root"),
      "1 + 1".to_slice
    )
    outside_arena = AdamasV2::ArenaId.create(outside_revision, "syntax")
    left_ref = AdamasV2::NodeRef.new(outside_arena, 0_i64)
    right_ref = AdamasV2::NodeRef.new(outside_arena, 1_i64)
    left = AdamasV2::SyntaxNode.new(
      left_ref,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      AdamasV2::SourceSpan.new(outside_revision, 0_i64, 1_i64),
      nil,
      "1",
      [] of AdamasV2::NodeRef,
      integer_literal: AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal)
    )
    right = AdamasV2::SyntaxNode.new(
      right_ref,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      AdamasV2::SourceSpan.new(outside_revision, 4_i64, 5_i64),
      nil,
      "1",
      [] of AdamasV2::NodeRef,
      integer_literal: AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal)
    )
    outside_parent = AdamasV2::SyntaxNode.new(
      AdamasV2::NodeRef.new(outside_arena, 2_i64),
      AdamasV2::SyntaxNodeKind::Call,
      AdamasV2::SourceSpan.new(outside_revision, 0_i64, 3_i64),
      "+",
      nil,
      [left_ref, right_ref]
    )
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(outside_revision, outside_arena, outside_parent.ref, [left, right, outside_parent])
    end

    malformed_nop = AdamasV2::SyntaxNode.new(
      AdamasV2::NodeRef.new(arena, 0_i64),
      AdamasV2::SyntaxNodeKind::Nop,
      AdamasV2::SourceSpan.new(revision, 0_i64, 1_i64),
      nil,
      nil,
      [] of AdamasV2::NodeRef
    )
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, arena, malformed_nop.ref, [malformed_nop])
    end

    paren_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("wrong-wrapper", "mem://wrong-wrapper", "root"),
      "(1".to_slice
    )
    paren_arena = AdamasV2::ArenaId.create(paren_revision, "syntax")
    paren_number_ref = AdamasV2::NodeRef.new(paren_arena, 0_i64)
    wrong_wrapper = AdamasV2::SyntaxNode.new(
      AdamasV2::NodeRef.new(paren_arena, 1_i64),
      AdamasV2::SyntaxNodeKind::ExpressionsParen,
      AdamasV2::SourceSpan.new(paren_revision, 0_i64, 2_i64),
      nil,
      nil,
      [paren_number_ref]
    )
    middle_number = AdamasV2::SyntaxNode.new(
      paren_number_ref,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      AdamasV2::SourceSpan.new(paren_revision, 1_i64, 2_i64),
      nil,
      "1",
      [] of AdamasV2::NodeRef,
      integer_literal: AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal)
    )
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(paren_revision, paren_arena, wrong_wrapper.ref, [middle_number, wrong_wrapper])
    end

    wrong_expressions = AdamasV2::SyntaxNode.new(
      AdamasV2::NodeRef.new(arena, 1_i64),
      AdamasV2::SyntaxNodeKind::Expressions,
      AdamasV2::SourceSpan.new(revision, 0_i64, 7_i64),
      nil,
      nil,
      [number_ref]
    )
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, arena, wrong_expressions.ref, [number, wrong_expressions])
    end
  end

  it "rejects forged integer payload arms, kinds, values, spellings, and spans" do
    reject_forged_number_literal(
      "0_u64", "0", "0_u64", 0_i64,
      AdamasV2::IntegerLiteralKind::DecimalUInt64
    )
    reject_forged_number_literal(
      "1_u64", "1", "1_u64", 1_i64,
      AdamasV2::IntegerLiteralKind::DecimalUInt64
    )
    reject_forged_number_literal(
      "0", "0", "0", 0_u64,
      AdamasV2::IntegerLiteralKind::Decimal
    )
    reject_forged_number_literal(
      "0xff_u8", "255", "0xff_u8", 255_u64,
      AdamasV2::IntegerLiteralKind::HexUInt8
    )
    reject_forged_number_literal(
      "0_u64", "0", "0_u64", 0_u64,
      AdamasV2::IntegerLiteralKind::Decimal
    )
    reject_forged_number_literal(
      "0_u64", "1", "0_u64", 1_u64,
      AdamasV2::IntegerLiteralKind::DecimalUInt64
    )
    reject_forged_number_literal(
      "0_u64", "0", "00_u64", 0_u64,
      AdamasV2::IntegerLiteralKind::DecimalUInt64
    )
    reject_forged_number_literal(
      "0_u64", "0", "0_u64", 0_u64,
      AdamasV2::IntegerLiteralKind::DecimalUInt64,
      span_end: 4_i64
    )
  end

  it "rejects parse diagnostics owned by another source revision" do
    unit = AdamasV2::SourceUnitKey.new("parser-spec", "mem://diagnostic-range", "root")
    revision = AdamasV2::SourceRevision.capture(unit, "1".to_slice)
    foreign_revision = AdamasV2::SourceRevision.capture(unit, "2".to_slice)
    foreign_range = AdamasV2::RawByteRange.new(foreign_revision, 0_i64, 1_i64)
    issue = AdamasV2::ParseIssue.new(
      AdamasV2::ParseIssueCode::UnexpectedToken,
      "foreign range",
      foreign_range
    )

    expect_raises(ArgumentError) do
      AdamasV2::ParseResult.new(revision, AdamasV2::ParseStatus::Rejected, issue, nil)
    end
  end

  it "keeps identical bytes in separate revisions and rejects invalid UTF-8 without a tree" do
    unit = AdamasV2::SourceUnitKey.new("parser-spec", "mem://same-source", "root")
    first_revision = AdamasV2::SourceRevision.capture(unit, "1".to_slice)
    second_revision = AdamasV2::SourceRevision.capture(unit, "1".to_slice)
    first = AdamasV2::Parser.new(first_revision).parse
    second = AdamasV2::Parser.new(second_revision).parse
    first.status.should eq(AdamasV2::ParseStatus::Complete)
    second.status.should eq(AdamasV2::ParseStatus::Complete)
    first_tree = first.tree.not_nil!
    second_tree = second.tree.not_nil!
    first_revision.id.should_not eq(second_revision.id)
    expect_raises(AdamasV2::NodeRef::OwnerMismatchError) { second_tree.resolve(first_tree.root) }

    invalid_revision = AdamasV2::SourceRevision.capture(unit, Bytes[0x29_u8, 0x0a_u8, 0xff_u8])
    invalid = AdamasV2::Parser.new(invalid_revision).parse
    invalid.status.should eq(AdamasV2::ParseStatus::Rejected)
    invalid_issue = invalid.issue.not_nil!
    invalid_issue.code.should eq(AdamasV2::ParseIssueCode::InvalidEncoding)
    invalid_range = invalid_issue.range.as(AdamasV2::RawByteRange)
    invalid_range.start_byte.should eq(2_i64)
    invalid_range.end_byte.should eq(3_i64)
    invalid.tree.should be_nil
    invalid.root.should be_nil
  end

  it "admits a plain UTF-8 string literal as one source-owned expression" do
    source = "\"hello π#<loc:1:1>\""
    result = parser_slice_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    if result.status.complete?
      tree = result.tree.not_nil!
      node = tree.resolve(tree.root)
      node.kind.to_s.should eq("StringLiteral")
      node.value.should eq("hello π#<loc:1:1>")
      node.span.start_byte.should eq(0_i64)
      node.span.end_byte.should eq(source.bytesize.to_i64)
      parser_span_text(node.span, result.revision).should eq(source)
    end
  end

  it "parses top-level require paths as source-ordered syntax without loading them" do
    source = "require \"adamas_v2_missing_fixture\"\nrequire\t\"lib/thing\""
    result = parser_slice_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    root.children.size.should eq(2)

    first = tree.resolve(root.children[0])
    first.kind.should eq(AdamasV2::SyntaxNodeKind::Require)
    first.value.should eq("adamas_v2_missing_fixture")
    first.span.start_byte.should eq(0_i64)
    first.span.end_byte.should eq("require \"adamas_v2_missing_fixture\"".bytesize.to_i64)
    parser_span_text(first.span, result.revision).should eq("require \"adamas_v2_missing_fixture\"")

    second = tree.resolve(root.children[1])
    second.kind.should eq(AdamasV2::SyntaxNodeKind::Require)
    second.value.should eq("lib/thing")
    parser_span_text(second.span, result.revision).should eq("require\t\"lib/thing\"")
  end

  it "keeps require confined to the admitted top-level source-unit context" do
    nested = parser_slice_result("def use() : Int32; require \"no_such_adamas_file\"; 1; end; 1")
    nested.status.should eq(AdamasV2::ParseStatus::Unsupported)
    nested.tree.should be_nil
    nested.root.should be_nil

    missing_path = parser_slice_result("require")
    missing_path.status.should eq(AdamasV2::ParseStatus::Rejected)
    missing_path.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression)
    missing_path.tree.should be_nil
  end

  it "rejects NUL-terminated quoted strings with an exact raw offending byte" do
    source = Bytes[0x22_u8, 0x61_u8, 0x00_u8, 0x62_u8, 0x22_u8]
    unit = AdamasV2::SourceUnitKey.new("parser-spec", "mem://nul-string", "root")
    revision = AdamasV2::SourceRevision.capture(unit, source)
    result = AdamasV2::Parser.new(revision).parse

    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::LexicalError)
    result.tree.should be_nil
    result.root.should be_nil
    range = result.issue.not_nil!.range.as(AdamasV2::RawByteRange)
    range.start_byte.should eq(2_i64)
    range.end_byte.should eq(3_i64)
    range.validate_for!(revision)
  end

  it "reports a malformed literal when it is demanded after a valid prefix" do
    source = Bytes[0x31_u8, 0x3b_u8, 0x20_u8, 0x22_u8, 0x61_u8, 0x00_u8, 0x62_u8, 0x22_u8]
    unit = AdamasV2::SourceUnitKey.new("parser-spec", "mem://demanded-nul-string", "root")
    revision = AdamasV2::SourceRevision.capture(unit, source)
    result = AdamasV2::Parser.new(revision).parse

    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::LexicalError)
    result.tree.should be_nil
    result.root.should be_nil
    range = result.issue.not_nil!.range.as(AdamasV2::RawByteRange)
    range.start_byte.should eq(5_i64)
    range.end_byte.should eq(6_i64)
    range.validate_for!(revision)
  end

  it "creates a fresh arena when one Parser parses the same revision twice" do
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("parser-reuse", "mem://parser-reuse", "root"),
      "module A\nend".to_slice
    )
    parser = AdamasV2::Parser.new(revision)
    first = parser.parse
    second = parser.parse

    first.status.should eq(AdamasV2::ParseStatus::Complete)
    second.status.should eq(AdamasV2::ParseStatus::Complete)
    first.tree.not_nil!.arena_id.should_not eq(second.tree.not_nil!.arena_id)
  end

  it "rejects foreign child refs and malformed whole-tree root/reachability invariants" do
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("tree-integrity", "mem://tree-integrity", "root"),
      "1 2".to_slice
    )
    foreign_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("tree-integrity-foreign", "mem://tree-integrity-foreign", "root"),
      "1".to_slice
    )
    arena = AdamasV2::ArenaId.create(revision, "syntax")
    foreign_arena = AdamasV2::ArenaId.create(foreign_revision, "syntax")
    local_ref = AdamasV2::NodeRef.new(arena, 0_i64)
    # The wrong owner must win over the simultaneously invalid local slot index.
    foreign_ref = AdamasV2::NodeRef.new(foreign_arena, 99_i64)
    local_number = AdamasV2::SyntaxNode.new(
      local_ref,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      AdamasV2::SourceSpan.new(revision, 0_i64, 1_i64),
      nil,
      "1",
      [] of AdamasV2::NodeRef,
      integer_literal: AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal)
    )
    foreign_child_parent = AdamasV2::SyntaxNode.new(
      AdamasV2::NodeRef.new(arena, 1_i64),
      AdamasV2::SyntaxNodeKind::Expressions,
      AdamasV2::SourceSpan.new(revision, 0_i64, 3_i64),
      nil,
      nil,
      [foreign_ref]
    )
    expect_raises(AdamasV2::NodeRef::OwnerMismatchError) do
      AdamasV2::SyntaxTree.new(revision, arena, foreign_child_parent.ref, [local_number, foreign_child_parent])
    end

    invalid_local_child = AdamasV2::NodeRef.new(arena, 99_i64)
    invalid_child_parent = AdamasV2::SyntaxNode.new(
      AdamasV2::NodeRef.new(arena, 1_i64),
      AdamasV2::SyntaxNodeKind::Expressions,
      AdamasV2::SourceSpan.new(revision, 0_i64, 3_i64),
      nil,
      nil,
      [invalid_local_child]
    )
    expect_raises(AdamasV2::NodeRef::InvalidIndexError) do
      AdamasV2::SyntaxTree.new(revision, arena, invalid_child_parent.ref, [local_number, invalid_child_parent])
    end

    first_ref = AdamasV2::NodeRef.new(arena, 0_i64)
    last_ref = AdamasV2::NodeRef.new(arena, 1_i64)
    first_number = AdamasV2::SyntaxNode.new(
      first_ref,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      AdamasV2::SourceSpan.new(revision, 0_i64, 1_i64),
      nil,
      "1",
      [] of AdamasV2::NodeRef,
      integer_literal: AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal)
    )
    last_number = AdamasV2::SyntaxNode.new(
      last_ref,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      AdamasV2::SourceSpan.new(revision, 2_i64, 3_i64),
      nil,
      "2",
      [] of AdamasV2::NodeRef,
      integer_literal: AdamasV2::IntegerLiteralPayload.new("2", 2_i64, AdamasV2::IntegerLiteralKind::Decimal)
    )
    root_error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, arena, first_ref, [first_number, last_number])
    end
    root_error.message.should eq("syntax tree root must be the final arena node")
    unreachable_error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, arena, last_ref, [first_number, last_number])
    end
    unreachable_error.message.should eq("every non-root syntax node must have one parent")
  end

  it "keeps constructor inputs and returned node arrays defensive copies" do
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("tree-copy", "mem://tree-copy", "root"),
      "1;2".to_slice
    )
    arena = AdamasV2::ArenaId.create(revision, "syntax")
    first_ref = AdamasV2::NodeRef.new(arena, 0_i64)
    second_ref = AdamasV2::NodeRef.new(arena, 1_i64)
    root_ref = AdamasV2::NodeRef.new(arena, 2_i64)
    first = AdamasV2::SyntaxNode.new(
      first_ref,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      AdamasV2::SourceSpan.new(revision, 0_i64, 1_i64),
      nil,
      "1",
      [] of AdamasV2::NodeRef,
      integer_literal: AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal)
    )
    second = AdamasV2::SyntaxNode.new(
      second_ref,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      AdamasV2::SourceSpan.new(revision, 2_i64, 3_i64),
      nil,
      "2",
      [] of AdamasV2::NodeRef,
      integer_literal: AdamasV2::IntegerLiteralPayload.new("2", 2_i64, AdamasV2::IntegerLiteralKind::Decimal)
    )
    constructor_children = [first_ref, second_ref]
    root_node = AdamasV2::SyntaxNode.new(
      root_ref,
      AdamasV2::SyntaxNodeKind::Expressions,
      AdamasV2::SourceSpan.new(revision, 0_i64, 3_i64),
      nil,
      nil,
      constructor_children
    )
    constructor_nodes = [first, second, root_node]
    tree = AdamasV2::SyntaxTree.new(revision, arena, root_ref, constructor_nodes)

    constructor_children.clear
    constructor_nodes.clear
    returned_children = root_node.children
    returned_children.clear
    returned_nodes = tree.nodes
    returned_nodes.clear

    root_node.children.should eq([first_ref, second_ref])
    tree.nodes.size.should eq(3)
    tree.resolve(root_ref).children.should eq([first_ref, second_ref])
  end

  it "rejects a source-valid non-expression leaf in an And operand slot" do
    source = "true && true"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("forged-and-operand", "mem://forged-and-operand", "root"),
      source.to_slice
    )
    arena = AdamasV2::ArenaId.create(revision, "forged-and-operand-tree")
    left_ref = AdamasV2::NodeRef.new(arena, 0_i64)
    right_ref = AdamasV2::NodeRef.new(arena, 1_i64)
    and_ref = AdamasV2::NodeRef.new(arena, 2_i64)
    left = AdamasV2::SyntaxNode.new(
      left_ref,
      AdamasV2::SyntaxNodeKind::BoolLiteral,
      AdamasV2::SourceSpan.new(revision, 0_i64, 4_i64),
      nil,
      "true",
      [] of AdamasV2::NodeRef
    )
    right = AdamasV2::SyntaxNode.new(
      right_ref,
      AdamasV2::SyntaxNodeKind::TypeName,
      AdamasV2::SourceSpan.new(revision, 8_i64, 12_i64),
      nil,
      "true",
      [] of AdamasV2::NodeRef
    )
    root = AdamasV2::SyntaxNode.new(
      and_ref,
      AdamasV2::SyntaxNodeKind::And,
      AdamasV2::SourceSpan.new(revision, 0_i64, 12_i64),
      nil,
      nil,
      [left_ref, right_ref]
    )

    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, arena, and_ref, [left, right, root])
    end
    error.message.should eq("And requires two nonempty expression operands in source order and an exact && operator with valid trivia")
  end

  it "attaches a do block to a receiver call in a method assignment RHS" do
    source = "class A\n  def f\n    result = @@mutex.synchronize do\n      1\n    end\n  end\nend\n"
    result = parser_slice_result(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    class_def = tree.resolve(tree.root)
    class_def.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    class_def.children.size.should eq(2)
    nominal_body = tree.resolve(class_def.children.last)
    nominal_body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    nominal_body.children.size.should eq(1)
    method = tree.resolve(nominal_body.children.first)
    method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    method.children.size.should eq(2)
    method_body = tree.resolve(method.children.last)
    method_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    method_body.children.size.should eq(1)
    assignment = tree.resolve(method_body.children.first)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    assignment.children.size.should eq(2)

    call_with_block = tree.resolve(assignment.children.last)
    call_with_block.kind.to_s.should eq("CallWithBlock")
    call_with_block.children.size.should eq(2)
    parser_span_text(call_with_block.span, result.revision).should eq("@@mutex.synchronize do\n      1\n    end")

    call = tree.resolve(call_with_block.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.call_form.should eq(AdamasV2::CallForm::Receiver)
    call.name.should eq("synchronize")
    call.children.size.should eq(1)
    parser_span_text(call.span, result.revision).should eq("@@mutex.synchronize")

    block = tree.resolve(call_with_block.children.last)
    block.kind.to_s.should eq("Block")
    block.children.size.should eq(1)
    parser_span_text(block.span, result.revision).should eq("do\n      1\n    end")
    parser_span_text(block.end_span.not_nil!, result.revision).should eq("end")
    body = tree.resolve(block.children.first)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    body.value.should eq("1")
  end

  it "attaches blocks to nested if statements and keeps compound class-variable writes unsupported" do
    source = "class A\n  def f\n    result = @@mutex.synchronize do\n      if true\n        @@mutex.synchronize do\n          1\n        end\n      end\n    end\n  end\nend\n"
    result = parser_slice_result(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    tree.nodes.count(&.kind.call_with_block?).should eq(2)

    [
      "class A\n  def f\n    if true\n      @@counter += 1\n    end\n  end\nend\n",
    ].each do |excluded_write|
      rejected = parser_slice_result(excluded_write)
      rejected.status.should eq(AdamasV2::ParseStatus::Unsupported)
      rejected.tree.should be_nil
    end
  end

  it "admits an instance-variable assignment in a method if body" do
    source = "class A\n  def f\n    if true\n      @counter = 1\n    end\n  end\nend\n"
    result = parser_slice_result(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    class_def = tree.resolve(tree.root)
    class_def.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    nominal_body = tree.resolve(class_def.children.last)
    method = tree.resolve(nominal_body.children.first)
    method_body = tree.resolve(method.children.last)
    method_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    method_body.children.size.should eq(1)

    control = tree.resolve(method_body.children.first)
    control.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    control.children.size.should eq(3)
    condition = tree.resolve(control.children[0])
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    condition.value.should eq("true")
    assignment = tree.resolve(control.children[1])
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    assignment.children.size.should eq(2)
    target, value = assignment.children.map { |ref| tree.resolve(ref) }
    target.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
    target.name.should eq("@counter")
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    value.value.should eq("1")
    tree.resolve(control.children[2]).kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
    parser_span_text(control.span, result.revision).should eq("if true\n      @counter = 1\n    end")
    parser_span_text(assignment.span, result.revision).should eq("@counter = 1")
    parser_span_text(target.span, result.revision).should eq("@counter")
    parser_span_text(value.span, result.revision).should eq("1")
  end

  it "admits an instance-variable assignment under a call block in a method if body" do
    direct_method_block = "class A\n  def f\n    result = @@mutex.synchronize do\n      @counter = 1\n    end\n  end\nend\n"
    direct = parser_slice_result(direct_method_block)
    direct.status.should eq(AdamasV2::ParseStatus::Complete)
    direct.tree.should_not be_nil

    nested_control_block = "class A\n  def f\n    if true\n      @@mutex.synchronize do\n        @counter = 1\n      end\n    end\n  end\nend\n"
    nested = parser_slice_result(nested_control_block)
    nested.status.should eq(AdamasV2::ParseStatus::Complete), nested.issue.try(&.message)
    nested_tree = nested.tree.not_nil!
    nested_class = nested_tree.resolve(nested_tree.root)
    nested_nominal_body = nested_tree.resolve(nested_class.children.last)
    nested_method = nested_tree.resolve(nested_nominal_body.children.first)
    nested_method_body = nested_tree.resolve(nested_method.children.last)
    nested_method_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    nested_method_body.children.size.should eq(1)
    nested_if = nested_tree.resolve(nested_method_body.children.first)
    nested_if.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    nested_if.children.size.should eq(3)
    nested_tree.resolve(nested_if.children.first).value.should eq("true")
    call_with_block = nested_tree.resolve(nested_if.children[1])
    call_with_block.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    call_with_block.children.size.should eq(2)
    call = nested_tree.resolve(call_with_block.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.call_form.should eq(AdamasV2::CallForm::Receiver)
    call.name.should eq("synchronize")
    receiver = nested_tree.resolve(call.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
    receiver.name.should eq("@@mutex")
    block = nested_tree.resolve(call_with_block.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.children.size.should eq(1)
    assignment = nested_tree.resolve(block.children.first)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    target, value = assignment.children.map { |ref| nested_tree.resolve(ref) }
    target.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
    target.name.should eq("@counter")
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    value.value.should eq("1")
    nested_tree.resolve(nested_if.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
    parser_span_text(nested_if.span, nested.revision).should eq("if true\n      @@mutex.synchronize do\n        @counter = 1\n      end\n    end")
    parser_span_text(call_with_block.span, nested.revision).should eq("@@mutex.synchronize do\n        @counter = 1\n      end")
    parser_span_text(block.span, nested.revision).should eq("do\n        @counter = 1\n      end")
    parser_span_text(assignment.span, nested.revision).should eq("@counter = 1")
    parser_span_text(target.span, nested.revision).should eq("@counter")
    parser_span_text(value.span, nested.revision).should eq("1")
  end

  it "places postfix control around an assignment with a call-block RHS" do
    ["if true", "unless false"].each do |postfix|
      source = "class A\n  def f\n    result = @@mutex.synchronize do 1 end #{postfix}\n  end\nend\n"
      result = parser_slice_result(source)

      result.status.should eq(AdamasV2::ParseStatus::Complete)
      tree = result.tree.not_nil!
      class_def = tree.resolve(tree.root)
      class_def.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
      nominal_body = tree.resolve(class_def.children.last)
      method = tree.resolve(nominal_body.children.first)
      method_body = tree.resolve(method.children.last)
      method_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
      method_body.children.size.should eq(1)

      control = tree.resolve(method_body.children.first)
      expected_kind = postfix.starts_with?("if") ? AdamasV2::SyntaxNodeKind::If : AdamasV2::SyntaxNodeKind::Unless
      control.kind.should eq(expected_kind)
      control.children.size.should eq(3)
      condition = tree.resolve(control.children[0])
      condition.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
      condition.value.should eq(postfix == "if true" ? "true" : "false")
      assignment = tree.resolve(control.children[1])
      assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
      assignment.children.size.should eq(2)
      target = tree.resolve(assignment.children.first)
      target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      target.name.should eq("result")
      rhs = tree.resolve(assignment.children.last)
      rhs.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
      rhs.children.size.should eq(2)
      call = tree.resolve(rhs.children.first)
      call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      call.call_form.should eq(AdamasV2::CallForm::Receiver)
      call.name.should eq("synchronize")
      tree.resolve(rhs.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Block)
      tree.resolve(control.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
      parser_span_text(control.span, result.revision).should eq("result = @@mutex.synchronize do 1 end #{postfix}")
    end
  end

  it "preserves self-initialization through a block's inherited binding state" do
    source = "class A\n  def f\n    value = @@mutex.synchronize do\n      value\n    end\n  end\nend\n"
    result = parser_slice_result(source)

    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::SelfInitialization)
    result.tree.should be_nil
    result.root.should be_nil
  end

  it "rejects a missing block terminator and enforces nested block budgets without a tree" do
    missing_end = parser_slice_result("class A\n  def f\n    result = @@mutex.synchronize do\n      1\n")
    missing_end.status.should eq(AdamasV2::ParseStatus::Rejected)
    missing_end.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
    missing_end.tree.should be_nil
    missing_end.root.should be_nil

    nested = "class A\n  def f\n    result = @@mutex.synchronize do\n      @@mutex.synchronize do\n        1\n      end\n    end\n  end\nend\n"
    limited = parser_slice_result(nested, AdamasV2::ParseBudget.new(max_nesting: 1))
    limited.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    limited.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::NestingLimit)
    limited.tree.should be_nil
    limited.root.should be_nil
  end

  it "rejects a forged call block whose do spelling is part of one identifier" do
    source = "x.foo doend"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("forged-block-keyword", "mem://parser-slice/forged-block-keyword", "root"),
      source.to_slice
    )
    arena = AdamasV2::ArenaId.create(revision, "forged-block")
    span = ->(start_byte : Int64, end_byte : Int64) { AdamasV2::SourceSpan.new(revision, start_byte, end_byte) }
    receiver_ref = AdamasV2::NodeRef.new(arena, 0_i64)
    call_ref = AdamasV2::NodeRef.new(arena, 1_i64)
    block_ref = AdamasV2::NodeRef.new(arena, 2_i64)
    wrapper_ref = AdamasV2::NodeRef.new(arena, 3_i64)
    receiver = AdamasV2::SyntaxNode.new(
      receiver_ref,
      AdamasV2::SyntaxNodeKind::Var,
      span.call(0_i64, 1_i64),
      "x",
      nil,
      [] of AdamasV2::NodeRef
    )
    call = AdamasV2::SyntaxNode.new(
      call_ref,
      AdamasV2::SyntaxNodeKind::Call,
      span.call(0_i64, 5_i64),
      "foo",
      nil,
      [receiver_ref],
      AdamasV2::CallForm::Receiver,
      span.call(2_i64, 5_i64)
    )
    block = AdamasV2::SyntaxNode.new(
      block_ref,
      AdamasV2::SyntaxNodeKind::Block,
      span.call(6_i64, 11_i64),
      nil,
      nil,
      [] of AdamasV2::NodeRef,
      end_span: span.call(8_i64, 11_i64)
    )
    wrapper = AdamasV2::SyntaxNode.new(
      wrapper_ref,
      AdamasV2::SyntaxNodeKind::CallWithBlock,
      span.call(0_i64, 11_i64),
      nil,
      nil,
      [call_ref, block_ref]
    )

    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, arena, wrapper_ref, [receiver, call, block, wrapper])
    end
  end

  it "rejects a forged call block when end is followed by the identifier suffix ?" do
    reject_forged_call_block_keyword("x.foo do end?", 6_i64, 9_i64, 12_i64)
  end

  it "rejects a forged call block when end is followed by the identifier suffix !" do
    reject_forged_call_block_keyword("x.foo do end!", 6_i64, 9_i64, 12_i64)
  end

  it "rejects a forged call block whose end spelling is inside a trailing comment" do
    reject_forged_call_block_keyword("x.foo do #end", 6_i64, 10_i64, 13_i64)
  end

  it "rejects a forged call block whose do spelling is inside a leading comment" do
    reject_forged_call_block_keyword("x.foo #do end", 7_i64, 10_i64, 13_i64)
  end

  it "accepts complete multibyte comments around block body statements with LF and CRLF" do
    sources = [
      "class A\n  def f\n    result = @@mutex.synchronize do # opening λ\n      1 # body λ\n    end\n  end\nend\n",
      "class A\r\n  def f\r\n    result = @@mutex.synchronize do # opening λ\r\n      1 # body λ\r\n    end\r\n  end\r\nend\r\n",
    ]
    sources.each do |source|
      result = parser_slice_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete)
      result.tree.should_not be_nil
    end
  end
end
