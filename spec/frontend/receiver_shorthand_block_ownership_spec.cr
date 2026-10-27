require "../spec_helper"

# These trees are assembled without Parser output. They attack the tree's
# parent, source-span, and method-ancestry certificate directly.
private class IndependentReceiverShorthandBuilder
  getter revision : AdamasV2::SourceRevision
  getter arena : AdamasV2::ArenaId
  getter source : String

  @nodes : Array(AdamasV2::SyntaxNode)

  def initialize(@source : String, label : String)
    @revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("receiver-shorthand-owner-#{label}", "mem://receiver-shorthand-owner", "root"),
      @source.to_slice
    )
    @arena = AdamasV2::ArenaId.create(@revision, "syntax")
    @nodes = [] of AdamasV2::SyntaxNode
  end

  def span(text : String, occurrence : Int32 = 0) : AdamasV2::SourceSpan
    cursor = 0
    occurrence.times do
      cursor = @source.index(text, cursor).not_nil! + text.bytesize
    end
    start_byte = @source.index(text, cursor).not_nil!.to_i64
    AdamasV2::SourceSpan.new(@revision, start_byte, start_byte + text.bytesize.to_i64)
  end

  def between(first : AdamasV2::SourceSpan, last : AdamasV2::SourceSpan) : AdamasV2::SourceSpan
    AdamasV2::SourceSpan.new(@revision, first.start_byte, last.end_byte)
  end

  def node(ref : AdamasV2::NodeRef) : AdamasV2::SyntaxNode
    @nodes[ref.index.to_i32]
  end

  def point(offset : Int64) : AdamasV2::SourceSpan
    AdamasV2::SourceSpan.new(@revision, offset, offset)
  end

  def append(
    kind : AdamasV2::SyntaxNodeKind,
    node_span : AdamasV2::SourceSpan,
    children : Array(AdamasV2::NodeRef) = [] of AdamasV2::NodeRef,
    name : String? = nil,
    value : String? = nil,
    call_form : AdamasV2::CallForm? = nil,
    name_span : AdamasV2::SourceSpan? = nil,
    visibility : AdamasV2::DeclarationVisibility? = nil,
    end_span : AdamasV2::SourceSpan? = nil,
    integer_literal : AdamasV2::IntegerLiteralPayload? = nil,
  ) : AdamasV2::NodeRef
    ref = AdamasV2::NodeRef.new(@arena, @nodes.size.to_i64)
    @nodes << AdamasV2::SyntaxNode.new(
      ref, kind, node_span, name, value, children, call_form, name_span,
      false, false, false, visibility, end_span, integer_literal
    )
    ref
  end

  def finish(root : AdamasV2::NodeRef) : AdamasV2::SyntaxTree
    AdamasV2::SyntaxTree.new(@revision, @arena, root, @nodes)
  end
end

private def receiver_shorthand_complete_tree(source : String, label : String) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("receiver-shorthand-gap-#{label}", "mem://receiver-shorthand-gap/#{label}", "root"),
    source.to_slice
  )
  result = AdamasV2::Parser.new(revision).parse
  issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
  result.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{result.status}, issue=#{issue}"
  result.tree.not_nil!
end

private def receiver_shorthand_line_break_gap(source : String, operator : String, gap_delta : Int32) : String
  operator_start = source.index(operator).not_nil!.to_i32
  gap_offset = operator_start + gap_delta
  bytes = source.to_slice.dup
  bytes[gap_offset].should eq(' '.ord.to_u8)
  bytes[gap_offset] = '\n'.ord.to_u8
  changed = String.new(bytes)
  changed.bytesize.should eq(source.bytesize)
  changed
end

private def receiver_shorthand_rebound_tree(
  original : AdamasV2::SyntaxTree,
  source : String,
) : AdamasV2::SyntaxTree
  source.bytesize.should eq(original.revision.byte_size)
  revision = AdamasV2::SourceRevision.capture(original.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, "receiver-shorthand-gap-rebound")
  original_nodes = original.nodes
  refs = original_nodes.map { |node| AdamasV2::NodeRef.new(arena, node.ref.index) }
  rehome_span = ->(span : AdamasV2::SourceSpan) {
    AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte)
  }
  nodes = original_nodes.map do |node|
    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(parameter.name, rehome_span.call(parameter.name_span))
    end
    AdamasV2::SyntaxNode.new(
      refs[node.ref.index.to_i32], node.kind, rehome_span.call(node.span), node.name, node.value,
      node.children.map { |child| refs[child.index.to_i32] }, node.call_form,
      node.name_span.try { |span| rehome_span.call(span) }, node.path_is_absolute,
      node.is_struct, node.is_abstract, node.visibility,
      node.end_span.try { |span| rehome_span.call(span) }, node.integer_literal, parameters,
      node.header_span.try { |span| rehome_span.call(span) }
    )
  end
  AdamasV2::SyntaxTree.new(revision, arena, refs[original.root.index.to_i32], nodes)
end

private def receiver_shorthand_rejects_rebound_gap(
  source : String,
  operator : String,
  gap_delta : Int32,
  label : String,
  expected_message : String = "Call form or arity does not match the bounded grammar",
) : Nil
  tree = receiver_shorthand_complete_tree(source, label)
  changed = receiver_shorthand_line_break_gap(source, operator, gap_delta)
  error = expect_raises(ArgumentError) { receiver_shorthand_rebound_tree(tree, changed) }
  error.message.should eq(expected_message)
end

private def receiver_shorthand_owner_call(
  builder : IndependentReceiverShorthandBuilder,
  *,
  instance_receiver : Bool = true,
  wrong_call_form : Bool = false,
  extra_sibling : Bool = false,
) : AdamasV2::NodeRef
  source = builder.source
  receiver_text = instance_receiver ? "@values" : "values"
  receiver_occurrence = instance_receiver ? 0 : (source.includes?("class Owner") ? 1 : 0)
  receiver_span = builder.span(receiver_text, receiver_occurrence)
  receiver_kind = instance_receiver ? AdamasV2::SyntaxNodeKind::InstanceVariable : AdamasV2::SyntaxNodeKind::Var
  receiver = builder.append(receiver_kind, receiver_span, name: receiver_text)

  marker = builder.span("&.")
  implicit_receiver = builder.append(
    AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver,
    builder.point(marker.start_byte + 1)
  )
  body_name = builder.span("positive?")
  body_call = builder.append(
    AdamasV2::SyntaxNodeKind::Call,
    AdamasV2::SourceSpan.new(builder.revision, marker.start_byte + 1, body_name.end_byte),
    [implicit_receiver],
    name: "positive?",
    call_form: AdamasV2::CallForm::Receiver,
    name_span: body_name
  )
  block = builder.append(
    AdamasV2::SyntaxNodeKind::ShorthandBlock,
    AdamasV2::SourceSpan.new(builder.revision, marker.start_byte, body_name.end_byte),
    [body_call]
  )

  children = [receiver]
  if extra_sibling
    zero_span = builder.span("0")
    zero = builder.append(
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      zero_span,
      value: "0",
      integer_literal: AdamasV2::IntegerLiteralPayload.new("0", 0_i64, AdamasV2::IntegerLiteralKind::Decimal)
    )
    children << zero
  end
  children << block
  closing_start = source.index(")", body_name.end_byte.to_i32).not_nil!.to_i64
  closing = AdamasV2::SourceSpan.new(builder.revision, closing_start, closing_start + 1)
  form = wrong_call_form ? AdamasV2::CallForm::Receiver : AdamasV2::CallForm::ReceiverParenthesizedShorthand
  builder.append(
    AdamasV2::SyntaxNodeKind::Call,
    AdamasV2::SourceSpan.new(builder.revision, receiver_span.start_byte, closing.end_byte),
    children,
    name: "map",
    call_form: form,
    name_span: builder.span("map")
  )
end

private def receiver_shorthand_owner_tree(role : Symbol) : {IndependentReceiverShorthandBuilder, AdamasV2::NodeRef}
  source = case role
           when :method_body
             "class Owner\n  private def self.work : Int32\n    @values.map(&.positive?)\n  end\nend\n"
           when :protected_method_body
             "class Owner\n  protected def self.work : Int32\n    @values.map(&.positive?)\n  end\nend\n"
           when :parameter_default
             "class Owner\n  private def work(values : Int32, item : Int32 = values.map(&.positive?)) : Int32\n    values\n  end\nend\n"
           when :extra_outer_sibling
             "class Owner\n  private def self.work : Int32\n    @values.map(0, &.positive?)\n  end\nend\n"
           when :wrong_call_form
             "class Owner\n  private def self.work : Int32\n    @values.map(&.positive?)\n  end\nend\n"
           when :binary_right
             "class Owner\n  private def self.work : Int32\n    (0 + @values.map(&.positive?))\n  end\nend\n"
           when :binary_left, :hidden_operator_gap, :wrong_group_span,
                :mismatched_operator, :reversed_operator_refs
             "class Owner\n  private def self.work : Int32\n    (@values.map(&.positive?) + 0)\n  end\nend\n"
           when :no_method_body
             "values.map(&.positive?)"
           else
             raise "unknown receiver shorthand owner case #{role}"
           end

  builder = IndependentReceiverShorthandBuilder.new(source, role.to_s)
  call = receiver_shorthand_owner_call(
    builder,
    instance_receiver: role != :parameter_default && role != :no_method_body,
    wrong_call_form: role == :wrong_call_form,
    extra_sibling: role == :extra_outer_sibling
  )
  return {builder, call} if role == :no_method_body

  body_expression = call
  if role.in?(:binary_left, :binary_right, :hidden_operator_gap, :wrong_group_span,
       :mismatched_operator, :reversed_operator_refs)
    group_text = role == :binary_right ? "(0 + @values.map(&.positive?))" : "(@values.map(&.positive?) + 0)"
    group_span = builder.span(group_text)
    if role == :hidden_operator_gap || role == :wrong_group_span
      span = if role == :hidden_operator_gap
               group_span
             else
               AdamasV2::SourceSpan.new(builder.revision, group_span.start_byte, builder.node(call).span.end_byte)
             end
      body_expression = builder.append(AdamasV2::SyntaxNodeKind::ExpressionsParen, span, [call])
    else
      zero_span = builder.span("0")
      zero = builder.append(
        AdamasV2::SyntaxNodeKind::NumberLiteral,
        zero_span,
        value: "0",
        integer_literal: AdamasV2::IntegerLiteralPayload.new("0", 0_i64, AdamasV2::IntegerLiteralKind::Decimal)
      )
      operator_span = builder.span("+")
      children = if role == :binary_right || role == :reversed_operator_refs
                   [zero, call]
                 else
                   [call, zero]
                 end
      operator_name = role == :mismatched_operator ? "-" : "+"
      binary_start = role == :binary_right ? zero_span.start_byte : builder.node(call).span.start_byte
      binary_end = role == :binary_right ? builder.node(call).span.end_byte : zero_span.end_byte
      binary = builder.append(
        AdamasV2::SyntaxNodeKind::Call,
        AdamasV2::SourceSpan.new(builder.revision, binary_start, binary_end),
        children,
        name: operator_name,
        call_form: AdamasV2::CallForm::Operator,
        name_span: operator_span
      )
      body_expression = builder.append(AdamasV2::SyntaxNodeKind::ExpressionsParen, group_span, [binary])
    end
  end

  path = ->(type_occurrence : Int32) {
    type_span = builder.span("Int32", type_occurrence)
    segment = builder.append(AdamasV2::SyntaxNodeKind::PathSegment, type_span, name: "Int32")
    builder.append(AdamasV2::SyntaxNodeKind::Path, type_span, [segment])
  }

  if role == :parameter_default
    first_parameter_name = builder.span("values")
    first_parameter_type = path.call(0)
    first_parameter = builder.append(
      AdamasV2::SyntaxNodeKind::MethodParameter,
      AdamasV2::SourceSpan.new(builder.revision, first_parameter_name.start_byte, builder.node(first_parameter_type).span.end_byte),
      [first_parameter_type],
      name: "values",
      name_span: first_parameter_name
    )
    second_parameter_name = builder.span("item")
    second_parameter_type = path.call(1)
    default_start = builder.span("=").start_byte
    call_span = builder.node(call).span
    default = builder.append(
      AdamasV2::SyntaxNodeKind::ParameterDefault,
      AdamasV2::SourceSpan.new(builder.revision, default_start, call_span.end_byte),
      [call]
    )
    parameter = builder.append(
      AdamasV2::SyntaxNodeKind::MethodParameter,
      AdamasV2::SourceSpan.new(builder.revision, second_parameter_name.start_byte, call_span.end_byte),
      [second_parameter_type, default],
      name: "item",
      name_span: second_parameter_name
    )
    open = builder.span("(")
    result_type = path.call(2)
    signature = builder.append(
      AdamasV2::SyntaxNodeKind::MethodSignature,
      AdamasV2::SourceSpan.new(builder.revision, open.start_byte, builder.node(result_type).span.end_byte),
      [first_parameter, parameter, result_type]
    )
    body_value_span = builder.span("values", 2)
    body_value = builder.append(AdamasV2::SyntaxNodeKind::Var, body_value_span, name: "values")
    body = builder.append(AdamasV2::SyntaxNodeKind::MethodBody, body_value_span, [body_value])
  else
    result_type = path.call(0)
    colon = builder.span(":")
    signature = builder.append(
      AdamasV2::SyntaxNodeKind::MethodSignature,
      AdamasV2::SourceSpan.new(builder.revision, colon.start_byte, builder.node(result_type).span.end_byte),
      [result_type]
    )
    body = builder.append(
      AdamasV2::SyntaxNodeKind::MethodBody,
      builder.node(body_expression).span,
      [body_expression]
    )
  end

  method_name = builder.span("work")
  method_end = builder.span("end")
  method_children = [] of AdamasV2::NodeRef
  unless role == :parameter_default
    self_span = builder.span("self")
    method_children << builder.append(AdamasV2::SyntaxNodeKind::MethodSelfReceiver, self_span, value: "self")
  end
  method_children << signature
  method_children << body
  method = builder.append(
    AdamasV2::SyntaxNodeKind::MethodDef,
    AdamasV2::SourceSpan.new(builder.revision, builder.span("def").start_byte, method_end.end_byte),
    method_children,
    name: "work",
    name_span: method_name,
    end_span: method_end
  )
  visibility_word = role == :protected_method_body ? "protected" : "private"
  visibility_start = builder.span(visibility_word).start_byte
  wrapper = builder.append(
    AdamasV2::SyntaxNodeKind::VisibilityModifier,
    AdamasV2::SourceSpan.new(builder.revision, visibility_start, method_end.end_byte),
    [method],
    visibility: role == :protected_method_body ? AdamasV2::DeclarationVisibility::Protected : AdamasV2::DeclarationVisibility::Private
  )
  nominal_body = builder.append(AdamasV2::SyntaxNodeKind::NominalBody, builder.node(wrapper).span, [wrapper])
  owner_name = builder.span("Owner")
  owner_segment = builder.append(AdamasV2::SyntaxNodeKind::PathSegment, owner_name, name: "Owner")
  owner_path = builder.append(AdamasV2::SyntaxNodeKind::Path, owner_name, [owner_segment])
  class_start = builder.span("class").start_byte
  class_end = builder.span("end", 1)
  root = builder.append(
    AdamasV2::SyntaxNodeKind::ClassDef,
    AdamasV2::SourceSpan.new(builder.revision, class_start, class_end.end_byte),
    [owner_path, nominal_body],
    end_span: class_end
  )
  {builder, root}
end

private def receiver_shorthand_invalid_scope_tree(role : Symbol) : {IndependentReceiverShorthandBuilder, AdamasV2::NodeRef}
  source = case role
           when :ordinary_call_block
             "class Owner\n  def work : Int32\n    @values.each do\n      @values.map(&.positive?)\n    end\n  end\nend\n"
           when :ordinary_parent_argument
             "class Owner\n  def work : Int32\n    @values.tap(@values.map(&.positive?))\n  end\nend\n"
           when :ordinary_operator_lhs
             "class Owner\n  def work : Int32\n    @values.map(&.positive?) == 0\n  end\nend\n"
           when :forged_nil_question_call
             "class Owner\n  def work : Int32\n    @values.map(&.nil?)\n  end\nend\n"
           else
             raise "unknown receiver shorthand invalid-scope case #{role}"
           end

  builder = IndependentReceiverShorthandBuilder.new(source, role.to_s)
  receiver_occurrence = if role.in?(:ordinary_operator_lhs, :forged_nil_question_call)
                          0
                        else
                          1
                        end
  map_receiver_span = builder.span("@values", receiver_occurrence)
  map_receiver = builder.append(
    AdamasV2::SyntaxNodeKind::InstanceVariable,
    map_receiver_span,
    name: "@values"
  )
  marker = builder.span("&.")
  placeholder = builder.append(
    AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver,
    builder.point(marker.start_byte + 1)
  )
  suffix_spelling = role == :forged_nil_question_call ? "nil?" : "positive?"
  suffix_name = builder.span(suffix_spelling)
  suffix = builder.append(
    AdamasV2::SyntaxNodeKind::Call,
    AdamasV2::SourceSpan.new(builder.revision, marker.start_byte + 1, suffix_name.end_byte),
    [placeholder],
    name: suffix_spelling,
    call_form: AdamasV2::CallForm::Receiver,
    name_span: suffix_name
  )
  shorthand = builder.append(
    AdamasV2::SyntaxNodeKind::ShorthandBlock,
    AdamasV2::SourceSpan.new(builder.revision, marker.start_byte, suffix_name.end_byte),
    [suffix]
  )
  map_name = builder.span("map")
  map_close_start = source.index(")", suffix_name.end_byte.to_i32).not_nil!.to_i64
  map_close = AdamasV2::SourceSpan.new(builder.revision, map_close_start, map_close_start + 1)
  map_call = builder.append(
    AdamasV2::SyntaxNodeKind::Call,
    AdamasV2::SourceSpan.new(builder.revision, map_receiver_span.start_byte, map_close.end_byte),
    [map_receiver, shorthand],
    name: "map",
    call_form: AdamasV2::CallForm::ReceiverParenthesizedShorthand,
    name_span: map_name
  )

  expression = if role == :forged_nil_question_call
                 map_call
               elsif role == :ordinary_call_block
                 outer_receiver_span = builder.span("@values")
                 outer_receiver = builder.append(
                   AdamasV2::SyntaxNodeKind::InstanceVariable,
                   outer_receiver_span,
                   name: "@values"
                 )
                 each_name = builder.span("each")
                 each_call = builder.append(
                   AdamasV2::SyntaxNodeKind::Call,
                   builder.between(outer_receiver_span, each_name),
                   [outer_receiver],
                   name: "each",
                   call_form: AdamasV2::CallForm::Receiver,
                   name_span: each_name
                 )
                 block_start = builder.span("do")
                 block_end = builder.span("end")
                 block = builder.append(
                   AdamasV2::SyntaxNodeKind::Block,
                   AdamasV2::SourceSpan.new(builder.revision, block_start.start_byte, block_end.end_byte),
                   [map_call],
                   end_span: block_end
                 )
                 builder.append(
                   AdamasV2::SyntaxNodeKind::CallWithBlock,
                   AdamasV2::SourceSpan.new(builder.revision, outer_receiver_span.start_byte, block_end.end_byte),
                   [each_call, block]
                 )
               elsif role == :ordinary_parent_argument
                 outer_receiver_span = builder.span("@values")
                 outer_receiver = builder.append(
                   AdamasV2::SyntaxNodeKind::InstanceVariable,
                   outer_receiver_span,
                   name: "@values"
                 )
                 tap_name = builder.span("tap")
                 outer_close_start = source.index(")", map_close.end_byte.to_i32).not_nil!.to_i64
                 outer_close = AdamasV2::SourceSpan.new(builder.revision, outer_close_start, outer_close_start + 1)
                 builder.append(
                   AdamasV2::SyntaxNodeKind::Call,
                   AdamasV2::SourceSpan.new(builder.revision, outer_receiver_span.start_byte, outer_close.end_byte),
                   [outer_receiver, map_call],
                   name: "tap",
                   call_form: AdamasV2::CallForm::ReceiverParenthesized,
                   name_span: tap_name
                 )
               else
                 operator_span = builder.span("==")
                 literal_span = builder.span("0")
                 literal = builder.append(
                   AdamasV2::SyntaxNodeKind::NumberLiteral,
                   literal_span,
                   value: "0",
                   integer_literal: AdamasV2::IntegerLiteralPayload.new("0", 0_i64, AdamasV2::IntegerLiteralKind::Decimal)
                 )
                 builder.append(
                   AdamasV2::SyntaxNodeKind::Call,
                   AdamasV2::SourceSpan.new(builder.revision, builder.node(map_call).span.start_byte, literal_span.end_byte),
                   [map_call, literal],
                   name: "==",
                   call_form: AdamasV2::CallForm::Operator,
                   name_span: operator_span
                 )
               end

  result_span = builder.span("Int32")
  result_segment = builder.append(AdamasV2::SyntaxNodeKind::PathSegment, result_span, name: "Int32")
  result_path = builder.append(AdamasV2::SyntaxNodeKind::Path, result_span, [result_segment])
  signature = builder.append(
    AdamasV2::SyntaxNodeKind::MethodSignature,
    AdamasV2::SourceSpan.new(builder.revision, builder.span(":").start_byte, result_span.end_byte),
    [result_path]
  )
  body = builder.append(AdamasV2::SyntaxNodeKind::MethodBody, builder.node(expression).span, [expression])
  method_name = builder.span("work")
  method_end = builder.span("end", role == :ordinary_call_block ? 1 : 0)
  method = builder.append(
    AdamasV2::SyntaxNodeKind::MethodDef,
    AdamasV2::SourceSpan.new(builder.revision, builder.span("def").start_byte, method_end.end_byte),
    [signature, body],
    name: "work",
    name_span: method_name,
    end_span: method_end
  )
  nominal_body = builder.append(AdamasV2::SyntaxNodeKind::NominalBody, builder.node(method).span, [method])
  owner_name = builder.span("Owner")
  owner_segment = builder.append(AdamasV2::SyntaxNodeKind::PathSegment, owner_name, name: "Owner")
  owner_path = builder.append(AdamasV2::SyntaxNodeKind::Path, owner_name, [owner_segment])
  owner_end = builder.span("end", role == :ordinary_call_block ? 2 : 1)
  root = builder.append(
    AdamasV2::SyntaxNodeKind::ClassDef,
    AdamasV2::SourceSpan.new(builder.revision, builder.span("class").start_byte, owner_end.end_byte),
    [owner_path, nominal_body],
    end_span: owner_end
  )
  {builder, root}
end

describe "independent receiver shorthand owner validation" do
  it "admits a source-authentic block directly owned by a body receiver call" do
    builder, root = receiver_shorthand_owner_tree(:method_body)
    tree = builder.finish(root)
    tree.nodes.count(&.kind.shorthand_block?).should eq(1)
    tree.nodes.count(&.kind.implicit_block_receiver?).should eq(1)
  end

  it "admits an independently assembled protected self-method owner" do
    builder, root = receiver_shorthand_owner_tree(:protected_method_body)
    tree = builder.finish(root)
    tree.nodes.count(&.kind.shorthand_block?).should eq(1)
    tree.nodes.count(&.kind.implicit_block_receiver?).should eq(1)
    tree.nodes.count(&.kind.visibility_modifier?).should eq(1)
    tree.nodes.find(&.kind.visibility_modifier?).not_nil!.visibility.should eq(AdamasV2::DeclarationVisibility::Protected)
  end

  it "admits a source-authentic block under a valid method-signature parameter default" do
    builder, root = receiver_shorthand_owner_tree(:parameter_default)
    tree = builder.finish(root)
    tree.root.should eq(root)
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "work" }.not_nil!
    signature = tree.resolve(method.children[0])
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    parameter = tree.resolve(signature.children[1])
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    parameter.name.should eq("item")
    default = tree.resolve(parameter.children.last)
    default.kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
    default.children.size.should eq(1)
    call = tree.resolve(default.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("map")
    call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesizedShorthand)
    block = tree.resolve(call.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::ShorthandBlock)
    tree.nodes.count(&.kind.implicit_block_receiver?).should eq(1)
  end

  it "admits a source-authentic root receiver call without a method wrapper" do
    builder, root = receiver_shorthand_owner_tree(:no_method_body)
    tree = builder.finish(root)
    tree.root.should eq(root)
    tree.resolve(root).kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    tree.nodes.count(&.kind.shorthand_block?).should eq(1)
    tree.nodes.count(&.kind.implicit_block_receiver?).should eq(1)
  end

  it "rejects an outer receiver call with an ordinary sibling argument" do
    builder, root = receiver_shorthand_owner_tree(:extra_outer_sibling)
    error = expect_raises(ArgumentError) { builder.finish(root) }
    error.message.should eq("Call form or arity does not match the bounded grammar")
  end

  it "rejects a shorthand block carried by an ordinary receiver Call form" do
    builder, root = receiver_shorthand_owner_tree(:wrong_call_form)
    error = expect_raises(ArgumentError) { builder.finish(root) }
    error.message.should eq("Call form or arity does not match the bounded grammar")
  end

  it "admits a shorthand below an ordinary explicit CallWithBlock body" do
    builder, root = receiver_shorthand_invalid_scope_tree(:ordinary_call_block)
    tree = builder.finish(root)
    tree.nodes.count(&.kind.call_with_block?).should eq(1)
    tree.nodes.count(&.kind.block?).should eq(1)
    tree.nodes.count(&.kind.shorthand_block?).should eq(1)
    tree.nodes.count(&.kind.implicit_block_receiver?).should eq(1)
  end

  it "admits a shorthand receiver Call placed in an ordinary parent Call argument" do
    builder, root = receiver_shorthand_invalid_scope_tree(:ordinary_parent_argument)
    tree = builder.finish(root)
    outer = tree.nodes.find { |node| node.kind.call? && node.name == "tap" }.not_nil!
    outer.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    outer.children.size.should eq(2)
    inner = tree.resolve(outer.children.last)
    inner.kind.call?.should be_true
    inner.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesizedShorthand)
    tree.nodes.count(&.kind.shorthand_block?).should eq(1)
    tree.nodes.count(&.kind.implicit_block_receiver?).should eq(1)
  end

  it "admits a shorthand receiver Call placed in a source-authentic operator left operand" do
    builder, root = receiver_shorthand_invalid_scope_tree(:ordinary_operator_lhs)
    tree = builder.finish(root)
    tree.nodes.count(&.kind.shorthand_block?).should eq(1)
  end

  it "admits independently assembled grouped operator owners through either operand slot" do
    [:binary_left, :binary_right].each do |role|
      builder, root = receiver_shorthand_owner_tree(role)
      tree = builder.finish(root)
      tree.nodes.count(&.kind.shorthand_block?).should eq(1)
      tree.nodes.count(&.kind.expressions_paren?).should eq(1)
      tree.nodes.count { |node| node.kind.call? && node.call_form == AdamasV2::CallForm::Operator }.should eq(1)
    end
  end

  it "authenticates + and * continuations after operators while rejecting leading *" do
    plus_source = "class Owner\n  def work : Int32\n    (@values.map(&.positive?) + 0)\n  end\nend\n"

    receiver_shorthand_rejects_rebound_gap(plus_source, "+", -1, "plus-before")

    plus_tree = receiver_shorthand_complete_tree(plus_source, "plus-after-original")
    plus_changed = receiver_shorthand_line_break_gap(plus_source, "+", 1)
    plus_changed_tree = receiver_shorthand_complete_tree(plus_changed, "plus-after-parsed")
    plus_changed_tree.nodes.count(&.kind.shorthand_block?).should eq(1)
    plus_rebound = receiver_shorthand_rebound_tree(plus_tree, plus_changed)
    String.new(plus_rebound.revision.bytes).should eq(plus_changed)
    plus_rebound.nodes.count(&.kind.shorthand_block?).should eq(1)

    multiply_source = "class Owner\n  def work : Int32\n    (@values.map(&.positive?) * 0)\n  end\nend\n"
    receiver_shorthand_rejects_rebound_gap(multiply_source, "*", -1, "multiply-before")
    multiply_tree = receiver_shorthand_complete_tree(multiply_source, "multiply-before-continuation")
    multiply_changed = receiver_shorthand_line_break_gap(multiply_source, "*", 1)
    multiply_changed_tree = receiver_shorthand_complete_tree(multiply_changed, "multiply-after-continuation")
    multiply_changed_tree.nodes.count(&.kind.shorthand_block?).should eq(1)
    multiply_rebound = receiver_shorthand_rebound_tree(multiply_tree, multiply_changed)
    String.new(multiply_rebound.revision.bytes).should eq(multiply_changed)
    multiply_rebound.nodes.count(&.kind.shorthand_block?).should eq(1)
  end

  it "keeps && horizontal before its token and permits the existing newline continuation after it" do
    source = "class Owner\n  def work : Int32\n    (@values.map(&.positive?) && true)\n  end\nend\n"
    receiver_shorthand_rejects_rebound_gap(
      source,
      "&&",
      -1,
      "and-before",
      "And requires two nonempty expression operands in source order and an exact && operator with valid trivia"
    )

    original = receiver_shorthand_complete_tree(source, "and-after")
    changed = receiver_shorthand_line_break_gap(source, "&&", 2)
    changed_revision = AdamasV2::SourceRevision.capture(original.revision.unit, changed.to_slice)
    parsed = AdamasV2::Parser.new(changed_revision).parse
    issue = parsed.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{parsed.status}, issue=#{issue}"
    parsed.tree.not_nil!.nodes.count(&.kind.shorthand_block?).should eq(1)

    rebound = receiver_shorthand_rebound_tree(original, changed)
    String.new(rebound.revision.bytes).should eq(changed)
    rebound.nodes.count(&.kind.shorthand_block?).should eq(1)
  end

  it "rejects a rebound newline before || with the Or source-layout diagnostic" do
    source = "class Owner\n  def work : Int32\n    (@values.map(&.positive?) || 0)\n  end\nend\n"
    receiver_shorthand_rejects_rebound_gap(
      source,
      "||",
      -1,
      "or-before",
      "Or requires two source-ordered operands and an exact || operator"
    )
  end

  it "parses an OR continuation after || while retaining the shorthand block" do
    source = "class Owner\n  def work : Int32\n    (@values.map(&.positive?) ||\n      0)\n  end\nend\n"
    parsed = receiver_shorthand_complete_tree(source, "or-after-parser")
    parsed.nodes.count(&.kind.shorthand_block?).should eq(1)
  end

  it "rebinds an OR continuation after || while retaining the shorthand block" do
    source = "class Owner\n  def work : Int32\n    (@values.map(&.positive?) || 0)\n  end\nend\n"
    original = receiver_shorthand_complete_tree(source, "or-after-rebound")
    changed = receiver_shorthand_line_break_gap(source, "||", 2)
    rebound = receiver_shorthand_rebound_tree(original, changed)
    String.new(rebound.revision.bytes).should eq(changed)
    rebound.nodes.count(&.kind.shorthand_block?).should eq(1)
  end

  it "rejects a group whose child skips authored operator syntax" do
    builder, root = receiver_shorthand_owner_tree(:hidden_operator_gap)
    error = expect_raises(ArgumentError) { builder.finish(root) }
    error.message.should eq("parenthesized Expressions nodes require one expression child and no payload")
  end

  it "rejects forged group spans, operator spellings, and operand references" do
    [:wrong_group_span, :mismatched_operator, :reversed_operator_refs].each do |role|
      builder, root = receiver_shorthand_owner_tree(role)
      expect_raises(ArgumentError) { builder.finish(root) }
    end
  end

  it "rejects a forged ordinary Call that impersonates the dedicated nil? suffix" do
    source = "class Owner\n  def work : Int32\n    @values.map(&.nil?)\n  end\nend\n"
    parsed = AdamasV2::Parser.new(AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("receiver-shorthand-owner", "mem://receiver-shorthand-owner/nil-question-control", "root"),
      source.to_slice
    )).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    parsed_tree = parsed.tree.not_nil!
    parsed_tree.nodes.count(&.kind.nil_predicate?).should eq(1)
    parsed_tree.nodes.any? { |node| node.kind.call? && node.name == "nil?" }.should be_false

    builder, root = receiver_shorthand_invalid_scope_tree(:forged_nil_question_call)
    error = expect_raises(ArgumentError) { builder.finish(root) }
    error.message.should eq("ShorthandBlock body cannot represent a dedicated suffix as an ordinary Call")
  end
end
