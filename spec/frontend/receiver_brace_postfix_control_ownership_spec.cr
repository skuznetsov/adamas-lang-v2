require "../spec_helper"

private class ForgedParenthesizedPostfixBraceTree
  getter source : String
  getter revision : AdamasV2::SourceRevision
  getter arena : AdamasV2::ArenaId

  @nodes : Array(AdamasV2::SyntaxNode)

  def initialize(@source : String)
    @revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("forged-parenthesized-postfix-brace", "mem://forged-parenthesized-postfix-brace", "root"),
      @source.to_slice
    )
    @arena = AdamasV2::ArenaId.create(@revision, "forged-parenthesized-postfix-brace")
    @nodes = [] of AdamasV2::SyntaxNode
  end

  def span(text : String, occurrence : Int32 = 0) : AdamasV2::SourceSpan
    cursor = 0
    occurrence.times do
      cursor = @source.index(text, cursor).not_nil! + text.bytesize
    end
    start = @source.index(text, cursor).not_nil!.to_i64
    AdamasV2::SourceSpan.new(@revision, start, start + text.bytesize.to_i64)
  end

  def append(
    kind : AdamasV2::SyntaxNodeKind,
    node_span : AdamasV2::SourceSpan,
    children : Array(AdamasV2::NodeRef) = [] of AdamasV2::NodeRef,
    name : String? = nil,
    call_form : AdamasV2::CallForm? = nil,
    name_span : AdamasV2::SourceSpan? = nil,
    end_span : AdamasV2::SourceSpan? = nil,
    block_parameters : Array(AdamasV2::BlockParameterMetadata) = [] of AdamasV2::BlockParameterMetadata,
    header_span : AdamasV2::SourceSpan? = nil,
  ) : AdamasV2::NodeRef
    ref = AdamasV2::NodeRef.new(@arena, @nodes.size.to_i64)
    @nodes << AdamasV2::SyntaxNode.new(
      ref,
      kind,
      node_span,
      name,
      nil,
      children,
      call_form,
      name_span,
      false,
      false,
      false,
      nil,
      end_span,
      nil,
      block_parameters,
      header_span
    )
    ref
  end

  def tree_with_parenthesized_postfix_condition : AdamasV2::SyntaxTree
    fallback = append(
      AdamasV2::SyntaxNodeKind::Call,
      span("fallback()"),
      name: "fallback",
      call_form: AdamasV2::CallForm::ParenthesizedDirect,
      name_span: span("fallback")
    )
    nil_literal = append(AdamasV2::SyntaxNodeKind::NilLiteral, span("nil"))
    predicate = append(
      AdamasV2::SyntaxNodeKind::Call,
      span("predicate(nil)"),
      [nil_literal],
      name: "predicate",
      call_form: AdamasV2::CallForm::ParenthesizedDirect,
      name_span: span("predicate")
    )
    body = append(
      AdamasV2::SyntaxNodeKind::Call,
      span("body()"),
      name: "body",
      call_form: AdamasV2::CallForm::ParenthesizedDirect,
      name_span: span("body")
    )
    block_span = span("{ |token| body() }")
    block_end = AdamasV2::SourceSpan.new(@revision, block_span.end_byte - 1, block_span.end_byte)
    parameter = AdamasV2::BlockParameterMetadata.new("token", span("token"))
    block = append(
      AdamasV2::SyntaxNodeKind::Block,
      block_span,
      [body],
      end_span: block_end,
      block_parameters: [parameter],
      header_span: span("|token|")
    )
    condition_span = AdamasV2::SourceSpan.new(@revision, span("predicate(nil)").start_byte, block_span.end_byte)
    condition = append(
      AdamasV2::SyntaxNodeKind::CallWithBlock,
      condition_span,
      [predicate, block]
    )
    empty_else = AdamasV2::SourceSpan.new(@revision, condition_span.end_byte, condition_span.end_byte)
    nop = append(AdamasV2::SyntaxNodeKind::Nop, empty_else)
    control_span = AdamasV2::SourceSpan.new(@revision, span("fallback()").start_byte, condition_span.end_byte)
    control = append(
      AdamasV2::SyntaxNodeKind::If,
      control_span,
      [condition, fallback, nop]
    )
    AdamasV2::SyntaxTree.new(@revision, @arena, control, @nodes)
  end
end

private def receiver_brace_ownership_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("receiver-brace-ownership-#{label}", "mem://receiver-brace-ownership/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def receiver_brace_copy_node(
  node : AdamasV2::SyntaxNode,
  children : Array(AdamasV2::NodeRef),
  name : String? = nil,
  call_form : AdamasV2::CallForm? = nil,
  block_parameters : Array(AdamasV2::BlockParameterMetadata)? = nil,
  span : AdamasV2::SourceSpan? = nil,
  end_span : AdamasV2::SourceSpan? = nil,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    span || node.span,
    name || node.name,
    node.value,
    children,
    call_form || node.call_form,
    node.name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    end_span || node.end_span,
    node.integer_literal,
    block_parameters || node.block_parameters,
    node.header_span
  )
end

private def receiver_brace_append_node(
  tree : AdamasV2::SyntaxTree,
  nodes : Array(AdamasV2::SyntaxNode),
  kind : AdamasV2::SyntaxNodeKind,
  node_span : AdamasV2::SourceSpan,
  children : Array(AdamasV2::NodeRef) = [] of AdamasV2::NodeRef,
  name : String? = nil,
  call_form : AdamasV2::CallForm? = nil,
  name_span : AdamasV2::SourceSpan? = nil,
  end_span : AdamasV2::SourceSpan? = nil,
  block_parameters : Array(AdamasV2::BlockParameterMetadata) = [] of AdamasV2::BlockParameterMetadata,
  header_span : AdamasV2::SourceSpan? = nil,
) : AdamasV2::NodeRef
  ref = AdamasV2::NodeRef.new(tree.arena_id, nodes.size.to_i64)
  nodes << AdamasV2::SyntaxNode.new(
    ref,
    kind,
    node_span,
    name,
    nil,
    children,
    call_form,
    name_span,
    false,
    false,
    false,
    nil,
    end_span,
    nil,
    block_parameters,
    header_span
  )
  ref
end

private def receiver_brace_rehome_tree(
  tree : AdamasV2::SyntaxTree,
  source_nodes : Array(AdamasV2::SyntaxNode),
  old_root : AdamasV2::NodeRef,
  label : String,
  target_revision : AdamasV2::SourceRevision? = nil,
) : AdamasV2::SyntaxTree
  revision = target_revision || tree.revision
  reachable = [] of Int32
  seen = Array(Bool).new(source_nodes.size, false)
  pending = [{old_root.index.to_i32, false}]
  until pending.empty?
    index, expanded = pending.pop
    if expanded
      reachable << index
    elsif !seen[index]
      seen[index] = true
      pending << {index, true}
      source_nodes[index].children.reverse_each { |child| pending << {child.index.to_i32, false} }
    end
  end

  new_indices = {} of Int32 => Int32
  reachable.each_with_index { |old_index, new_index| new_indices[old_index] = new_index.to_i32 }
  arena = AdamasV2::ArenaId.create(revision, "receiver-brace-mutant-#{label}-#{Process.pid}")
  nodes = [] of AdamasV2::SyntaxNode
  reachable.each do |old_index|
    node = source_nodes[old_index]
    new_ref = AdamasV2::NodeRef.new(arena, new_indices[old_index].to_i64)
    children = node.children.map do |child|
      AdamasV2::NodeRef.new(arena, new_indices[child.index.to_i32].to_i64)
    end
    remap_span = ->(span : AdamasV2::SourceSpan?) do
      span.try { |value| AdamasV2::SourceSpan.new(revision, value.start_byte, value.end_byte) }
    end
    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(parameter.name, remap_span.call(parameter.name_span).not_nil!)
    end
    nodes << AdamasV2::SyntaxNode.new(
      new_ref,
      node.kind,
      remap_span.call(node.span).not_nil!,
      node.name,
      node.value,
      children,
      node.call_form,
      remap_span.call(node.name_span),
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      remap_span.call(node.end_span),
      node.integer_literal,
      parameters,
      remap_span.call(node.header_span)
    )
  end
  new_root = AdamasV2::NodeRef.new(arena, new_indices[old_root.index.to_i32].to_i64)
  AdamasV2::SyntaxTree.new(revision, arena, new_root, nodes)
end

private def receiver_brace_outer_callback_mutant(
  target_source : String,
  surrogate_source : String,
) : AdamasV2::SyntaxTree
  parsed = receiver_brace_ownership_parse(surrogate_source, "outer-callback-surrogate")
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  tree = parsed.tree.not_nil!
  source_nodes = tree.nodes
  control = source_nodes.find { |node| node.kind.if? && node.children.size == 3 }.not_nil!
  condition_call = source_nodes[control.children.first.index.to_i32]
  nop = source_nodes[control.children.last.index.to_i32]
  target_revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("receiver-brace-outer-callback", "mem://receiver-brace/outer-callback", "root"),
    target_source.to_slice
  )

  brace_text = "{ |token| consume(token) }"
  brace_start = target_source.index(brace_text).not_nil!.to_i64
  brace_end = brace_start + brace_text.bytesize.to_i64
  header_text = "|token|"
  header_start = target_source.index(header_text, brace_start.to_i).not_nil!.to_i64
  header_end = header_start + header_text.bytesize.to_i64
  parameter_start = header_start + 1
  parameter_end = parameter_start + "token".bytesize.to_i64
  body_text = "consume(token)"
  body_start = target_source.index(body_text, header_end.to_i).not_nil!.to_i64
  body_end = body_start + body_text.bytesize.to_i64
  body_span = AdamasV2::SourceSpan.new(target_revision, body_start, body_end)
  argument_span = AdamasV2::SourceSpan.new(target_revision, body_start + 8, body_end - 1)
  argument = receiver_brace_append_node(
    tree,
    source_nodes,
    AdamasV2::SyntaxNodeKind::Var,
    argument_span,
    name: "token"
  )
  body_call = receiver_brace_append_node(
    tree,
    source_nodes,
    AdamasV2::SyntaxNodeKind::Call,
    body_span,
    [argument],
    name: "consume",
    call_form: AdamasV2::CallForm::ParenthesizedDirect,
    name_span: AdamasV2::SourceSpan.new(target_revision, body_start, body_start + "consume".bytesize.to_i64)
  )
  brace_span = AdamasV2::SourceSpan.new(target_revision, brace_start, brace_end)
  block = receiver_brace_append_node(
    tree,
    source_nodes,
    AdamasV2::SyntaxNodeKind::Block,
    brace_span,
    [body_call],
    end_span: AdamasV2::SourceSpan.new(target_revision, brace_end - 1, brace_end),
    block_parameters: [AdamasV2::BlockParameterMetadata.new("token", AdamasV2::SourceSpan.new(target_revision, parameter_start, parameter_end))],
    header_span: AdamasV2::SourceSpan.new(target_revision, header_start, header_end)
  )
  wrapper = receiver_brace_append_node(
    tree,
    source_nodes,
    AdamasV2::SyntaxNodeKind::CallWithBlock,
    AdamasV2::SourceSpan.new(target_revision, condition_call.span.start_byte, brace_end),
    [condition_call.ref, block]
  )
  source_nodes[control.ref.index.to_i32] = receiver_brace_copy_node(
    control,
    [wrapper, control.children[1], nop.ref],
    span: AdamasV2::SourceSpan.new(target_revision, control.span.start_byte, brace_end)
  )
  source_nodes[nop.ref.index.to_i32] = receiver_brace_copy_node(
    nop,
    [] of AdamasV2::NodeRef,
    span: AdamasV2::SourceSpan.new(target_revision, brace_end, brace_end)
  )

  receiver_brace_rehome_tree(tree, source_nodes, tree.root, "outer-callback", target_revision)
end

private def receiver_brace_nested_do_callback_mutant(source : String) : AdamasV2::SyntaxTree
  brace_text = "{ |token| consume(items.each do |item| item end) }"
  brace_start = source.index(brace_text).not_nil!.to_i64
  brace_end = brace_start + brace_text.bytesize.to_i64
  surrogate_bytes = source.to_slice.dup
  surrogate_bytes[brace_start.to_i32] = '#'.ord.to_u8
  ((brace_start + 1).to_i32...brace_end.to_i32).each { |index| surrogate_bytes[index] = ' '.ord.to_u8 }
  surrogate = String.new(surrogate_bytes)

  parsed = receiver_brace_ownership_parse(surrogate, "nested-do-surrogate")
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  tree = parsed.tree.not_nil!
  source_nodes = tree.nodes
  control = source_nodes.find { |node| node.kind.if? && node.children.size == 3 }.not_nil!
  condition_call = source_nodes[control.children.first.index.to_i32]
  nop = source_nodes[control.children.last.index.to_i32]
  target_revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("receiver-brace-nested-do", "mem://receiver-brace/nested-do", "root"),
    source.to_slice
  )

  inner_start = source.index("items.each").not_nil!.to_i64
  inner_receiver = receiver_brace_append_node(
    tree,
    source_nodes,
    AdamasV2::SyntaxNodeKind::Var,
    AdamasV2::SourceSpan.new(target_revision, inner_start, inner_start + "items".bytesize),
    name: "items"
  )
  each_start = inner_start + "items.".bytesize
  each_end = each_start + "each".bytesize
  inner_call = receiver_brace_append_node(
    tree,
    source_nodes,
    AdamasV2::SyntaxNodeKind::Call,
    AdamasV2::SourceSpan.new(target_revision, inner_start, each_end),
    [inner_receiver],
    name: "each",
    call_form: AdamasV2::CallForm::Receiver,
    name_span: AdamasV2::SourceSpan.new(target_revision, each_start, each_end)
  )

  do_start = source.index("do |item|").not_nil!.to_i64
  header_start = source.index("|item|", do_start.to_i32).not_nil!.to_i64
  header_end = header_start + "|item|".bytesize
  parameter_start = header_start + 1
  parameter_end = parameter_start + "item".bytesize
  item_start = source.index("item", header_end.to_i32).not_nil!.to_i64
  item_end = item_start + "item".bytesize
  ending_start = source.index("end)", item_end.to_i32).not_nil!.to_i64
  ending_end = ending_start + "end".bytesize
  body_item = receiver_brace_append_node(
    tree,
    source_nodes,
    AdamasV2::SyntaxNodeKind::Var,
    AdamasV2::SourceSpan.new(target_revision, item_start, item_end),
    name: "item"
  )
  nested_block = receiver_brace_append_node(
    tree,
    source_nodes,
    AdamasV2::SyntaxNodeKind::Block,
    AdamasV2::SourceSpan.new(target_revision, do_start, ending_end),
    [body_item],
    end_span: AdamasV2::SourceSpan.new(target_revision, ending_start, ending_end),
    block_parameters: [AdamasV2::BlockParameterMetadata.new(
      "item",
      AdamasV2::SourceSpan.new(target_revision, parameter_start, parameter_end)
    )],
    header_span: AdamasV2::SourceSpan.new(target_revision, header_start, header_end)
  )
  nested_call = receiver_brace_append_node(
    tree,
    source_nodes,
    AdamasV2::SyntaxNodeKind::CallWithBlock,
    AdamasV2::SourceSpan.new(target_revision, inner_start, ending_end),
    [inner_call, nested_block]
  )

  body_text = "consume(items.each do |item| item end)"
  body_start = source.index(body_text).not_nil!.to_i64
  body_end = body_start + body_text.bytesize
  body_name_end = body_start + "consume".bytesize
  body_call = receiver_brace_append_node(
    tree,
    source_nodes,
    AdamasV2::SyntaxNodeKind::Call,
    AdamasV2::SourceSpan.new(target_revision, body_start, body_end),
    [nested_call],
    name: "consume",
    call_form: AdamasV2::CallForm::ParenthesizedDirect,
    name_span: AdamasV2::SourceSpan.new(target_revision, body_start, body_name_end)
  )

  header_start = brace_start + 2
  header_end = header_start + "|token|".bytesize
  parameter_start = header_start + 1
  parameter_end = parameter_start + "token".bytesize
  body_start = source.index(body_text, header_end.to_i32).not_nil!.to_i64
  body_end = body_start + body_text.bytesize
  brace_span = AdamasV2::SourceSpan.new(target_revision, brace_start, brace_end)
  outer_block = receiver_brace_append_node(
    tree,
    source_nodes,
    AdamasV2::SyntaxNodeKind::Block,
    brace_span,
    [body_call],
    end_span: AdamasV2::SourceSpan.new(target_revision, brace_end - 1, brace_end),
    block_parameters: [AdamasV2::BlockParameterMetadata.new(
      "token",
      AdamasV2::SourceSpan.new(target_revision, parameter_start, parameter_end)
    )],
    header_span: AdamasV2::SourceSpan.new(target_revision, header_start, header_end)
  )
  wrapper = receiver_brace_append_node(
    tree,
    source_nodes,
    AdamasV2::SyntaxNodeKind::CallWithBlock,
    AdamasV2::SourceSpan.new(target_revision, condition_call.span.start_byte, brace_end),
    [condition_call.ref, outer_block]
  )

  source_nodes[control.ref.index.to_i32] = receiver_brace_copy_node(
    control,
    [wrapper, control.children[1], nop.ref],
    span: AdamasV2::SourceSpan.new(target_revision, control.span.start_byte, brace_end)
  )
  source_nodes[nop.ref.index.to_i32] = receiver_brace_copy_node(
    nop,
    [] of AdamasV2::NodeRef,
    span: AdamasV2::SourceSpan.new(target_revision, brace_end, brace_end)
  )

  current_ref = control.ref
  while parent = source_nodes.find { |node| node.children.includes?(current_ref) }
    if parent.span.end_byte < brace_end
      widened = AdamasV2::SourceSpan.new(target_revision, parent.span.start_byte, brace_end)
      source_nodes[parent.ref.index.to_i32] = receiver_brace_copy_node(parent, parent.children, span: widened)
    end
    current_ref = parent.ref
  end

  receiver_brace_rehome_tree(tree, source_nodes, tree.root, "nested-do", target_revision)
end

private def receiver_brace_owner_mutant(tree : AdamasV2::SyntaxTree, mutation : String) : AdamasV2::SyntaxTree
  source_nodes = tree.nodes
  control = source_nodes.find do |node|
    (node.kind.if? || node.kind.unless?) && node.children.size == 3
  end.not_nil!
  condition = source_nodes[control.children.first.index.to_i32]
  call = source_nodes[condition.children.first.index.to_i32]
  block = source_nodes[condition.children.last.index.to_i32]
  body = source_nodes[block.children.first.index.to_i32]

  case mutation
  when "receiver-condition"
    source_nodes[call.ref.index.to_i32] = receiver_brace_copy_node(
      call,
      call.children,
      call_form: AdamasV2::CallForm::ParenthesizedDirect
    )
  when "body"
    source_nodes[body.ref.index.to_i32] = receiver_brace_copy_node(body, body.children, name: "forged_body")
  when "parameter"
    parameter = block.block_parameters.first
    changed = [AdamasV2::BlockParameterMetadata.new("forged_parameter", parameter.name_span)]
    source_nodes[block.ref.index.to_i32] = receiver_brace_copy_node(
      block,
      block.children,
      block_parameters: changed
    )
  when "slots"
    source_nodes[condition.ref.index.to_i32] = receiver_brace_copy_node(
      condition,
      [condition.children.last, condition.children.first]
    )
  when "detached"
    return receiver_brace_rehome_tree(tree, source_nodes, control.ref, mutation)
  else
    raise ArgumentError.new("unknown receiver brace mutation")
  end
  receiver_brace_rehome_tree(tree, source_nodes, tree.root, mutation)
end

private def receiver_brace_logical_operand_swap_mutant(source : String) : AdamasV2::SyntaxTree
  parsed = receiver_brace_ownership_parse(source, "logical-operand-swap")
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  tree = parsed.tree.not_nil!
  source_nodes = tree.nodes
  control = source_nodes.find { |node| node.kind.if? && node.children.size == 3 }.not_nil!
  condition = source_nodes[control.children.first.index.to_i32]
  condition.kind.and?.should be_true
  condition.children.size.should eq(2)
  condition.children.each do |child|
    source_nodes[child.index.to_i32].kind.call_with_block?.should be_true
  end
  source_nodes[condition.ref.index.to_i32] = receiver_brace_copy_node(condition, condition.children.reverse)
  receiver_brace_rehome_tree(tree, source_nodes, tree.root, "logical-operand-swap")
end

describe "postfix receiver brace control ownership" do
  it "admits a source-authentic ParenthesizedDirect brace in a postfix condition" do
    source = "fallback() if predicate(nil) { |token| body() }"
    builder = ForgedParenthesizedPostfixBraceTree.new(source)

    synthetic = builder.tree_with_parenthesized_postfix_condition
    synthetic_if = synthetic.resolve(synthetic.root)
    synthetic_if.kind.if?.should be_true
    synthetic_condition = synthetic.resolve(synthetic_if.children.first)
    synthetic_condition.kind.call_with_block?.should be_true
    synthetic_call = synthetic.resolve(synthetic_condition.children.first)
    synthetic_call.kind.call?.should be_true
    synthetic_call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    synthetic_block = synthetic.resolve(synthetic_condition.children.last)
    synthetic_block.kind.block?.should be_true

    parsed = receiver_brace_ownership_parse(source, "parenthesized-postfix-source")
    parsed.status.should eq(AdamasV2::ParseStatus::Unsupported), parsed.issue.try(&.message)
    parsed.tree.should be_nil
    parsed.root.should be_nil
    parsed.issue.not_nil!.message.should eq("postfix receiver brace condition is outside the direct nominal method statement corridor")
  end

  it "rejects detached but locally authentic controls after source and shape validation" do
    source = "class Detached\n  def run(items : String)\n    fallback() if items.ready? { |token| consume(token) }\n  end\nend\n"
    parsed = receiver_brace_ownership_parse(source, "detached")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!

    error = expect_raises(ArgumentError) { receiver_brace_owner_mutant(tree, "detached") }
    error.message.should eq("postfix receiver brace condition must be owned by an admitted nominal method statement body")
  end

  it "rejects an otherwise authentic receiver brace control forged inside an outer callback" do
    source = "class Outer\n  def run(items : String)\n    items.each do |item|\n      fallback() if items.ready? { |token| consume(token) }\n    end\n  end\nend\n"
    brace_text = "{ |token| consume(token) }"
    brace_start = source.index(brace_text).not_nil!
    surrogate_bytes = source.to_slice.dup
    (brace_start...(brace_start + brace_text.bytesize)).each do |index|
      surrogate_bytes[index] = ' '.ord.to_u8
    end
    surrogate = String.new(surrogate_bytes)

    error = expect_raises(ArgumentError) { receiver_brace_outer_callback_mutant(source, surrogate) }
    error.message.should eq("postfix receiver brace condition must be owned by an admitted nominal method statement body")
  end

  it "rejects a forged Call body containing a receiver do/end callback descendant" do
    source = "class NestedCallback\n  def run(items : String)\n    fallback() if items.ready? { |token| consume(items.each do |item| item end) }\n  end\nend\n"
    parsed = receiver_brace_ownership_parse(source, "nested-do-source")
    parsed.status.should eq(AdamasV2::ParseStatus::Unsupported), parsed.issue.try(&.message)
    parsed.tree.should be_nil
    parsed.root.should be_nil

    error = expect_raises(ArgumentError) { receiver_brace_nested_do_callback_mutant(source) }
    error.message.should eq("postfix receiver brace body cannot contain a nested callback")
  end

  it "rejects swapped source-owned brace-call operands in a postfix condition" do
    source = "class SwappedOperands\n  def run(items : String, other : String)\n    fallback() if items.ready? { |token| consume(token) } && other.valid? { |token| consume(token) }\n  end\nend\n"
    expect_raises(ArgumentError) { receiver_brace_logical_operand_swap_mutant(source) }
  end

  it "rejects immutable receiver, body, parameter, and child-slot mutations" do
    source = "class Mutated\n  def run(items : String)\n    fallback() if items.ready? { |token| consume(token) }\n  end\nend\n"
    parsed = receiver_brace_ownership_parse(source, "immutable-mutants")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!

    {"receiver-condition", "body", "parameter", "slots"}.each do |mutation|
      expect_raises(ArgumentError) { receiver_brace_owner_mutant(tree, mutation) }
    end
  end

  it "source-binds the postfix condition receiver Var name before sealing" do
    source = File.read("spec/frontend/fixtures/parser_source_span_full_file/receiver_brace_postfix_if.cr")
    parsed = receiver_brace_ownership_parse(source, "condition-receiver-var-source")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    control = tree.nodes.find { |node| node.kind.if? && node.children.size == 3 }.not_nil!
    condition = tree.resolve(control.children[0])
    condition_call = tree.resolve(condition.children[0])
    receiver_var = tree.resolve(condition_call.children[0])
    receiver_var.kind.var?.should be_true
    receiver_var.name.should eq("items")

    baseline = AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, tree.nodes)
    baseline.receiver_brace_postfix_control_member?(control.ref).should be_true

    changed_nodes = tree.nodes
    changed_nodes[receiver_var.ref.index.to_i32] = receiver_brace_copy_node(
      receiver_var,
      receiver_var.children,
      name: "other"
    )
    changed = changed_nodes[receiver_var.ref.index.to_i32]
    changed.span.start_byte.should eq(receiver_var.span.start_byte)
    changed.span.end_byte.should eq(receiver_var.span.end_byte)

    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, changed_nodes)
    end
    error.message.should eq("Var nodes require a nonempty source-matching name and no children/value")
  end

  it "source-binds ordinary callback-body Var names before sealing" do
    source = File.read("spec/frontend/fixtures/parser_source_span_full_file/receiver_brace_postfix_if.cr")
    parsed = receiver_brace_ownership_parse(source, "ordinary-body-var-source")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    control = tree.nodes.find { |node| node.kind.if? && node.children.size == 3 }.not_nil!
    condition = tree.resolve(control.children[0])
    block = tree.resolve(condition.children[1])
    body_call = tree.resolve(block.children[0])
    body_var = tree.resolve(body_call.children[0])
    body_call.kind.call?.should be_true
    body_var.kind.var?.should be_true
    body_var.name.should eq("byte")

    baseline = AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, tree.nodes)
    baseline.receiver_brace_postfix_control_member?(control.ref).should be_true

    changed_nodes = tree.nodes
    changed_nodes[body_var.ref.index.to_i32] = receiver_brace_copy_node(
      body_var,
      body_var.children,
      name: "nope"
    )
    changed = changed_nodes[body_var.ref.index.to_i32]
    changed.span.start_byte.should eq(body_var.span.start_byte)
    changed.span.end_byte.should eq(body_var.span.end_byte)

    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, changed_nodes)
    end
    error.message.should eq("Var nodes require a nonempty source-matching name and no children/value")
  end

  it "admits a source-authentic block-parameter Var in a postfix condition" do
    ordinary_source = "class OrdinaryBraceBody\n  def run(items : Items) : Items\n    items.each { |item| item }\n  end\nend\n"
    ordinary = receiver_brace_ownership_parse(ordinary_source, "ordinary-var-body-control")
    ordinary.status.should eq(AdamasV2::ParseStatus::Complete), ordinary.issue.try(&.message)
    ordinary_tree = ordinary.tree.not_nil!
    ordinary_wrapper = ordinary_tree.nodes.find(&.kind.call_with_block?).not_nil!
    ordinary_block = ordinary_tree.resolve(ordinary_wrapper.children.last)
    ordinary_body = ordinary_tree.resolve(ordinary_block.children.first)
    ordinary_body.kind.var?.should be_true
    ordinary_body.name.should eq("item")

    source = "class ReceiverBracePostfixSeal\n  def run(items : Items) : Items\n    fallback() if items.ready? { |token| token  }\n  end\nend\n"
    parsed = receiver_brace_ownership_parse(source, "nominal-postfix-call-body")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    control = tree.nodes.find { |node| node.kind.if? && node.children.size == 3 }.not_nil!
    tree.nodes.any?(&.kind.class_def?).should be_true
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "run" }.not_nil!
    tree.resolve(method.children.last).children.should contain(control.ref)
    condition = tree.resolve(control.children.first)
    condition.kind.call_with_block?.should be_true
    block = tree.resolve(condition.children.last)
    body_var = tree.resolve(block.children.first)
    body_var.kind.var?.should be_true
    body_var.name.should eq("token")
    published_control = AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, tree.nodes)
    published_control.receiver_brace_postfix_control_member?(control.ref).should be_true
  end

  it "rejects an implicit Call forged from a bound Var in protected and handler arms" do
    rescue_arm_source = <<-CRYSTAL
      class ReceiverBracePostfixBindingRescueArm
        def run(items : Items) : Items
          work
        rescue problem : Fault
          fallback() if items.ready? { |token| consume(problem) }
        end
      end
      CRYSTAL
    else_arm_source = <<-CRYSTAL
      class ReceiverBracePostfixBindingElseArm
        def run(items : Items) : Items
          work
        rescue Fault
          recover
        else
          fallback() if items.ready? { |token| consume(token) }
        end
      end
      CRYSTAL
    ensure_arm_source = <<-CRYSTAL
      class ReceiverBracePostfixBindingEnsureArm
        def run(items : Items) : Items
          work
        ensure
          fallback() if items.ready? { |token| consume(token) }
        end
      end
      CRYSTAL
    cases = {
      "plain"            => {"class ReceiverBracePostfixBinding\n  def run(items : Items) : Items\n    fallback() if items.ready? { |token| consume(token) }\n  end\nend\n", "token"},
      "protected-rescue" => {"class ReceiverBracePostfixBindingRescue\n  def run(items : Items) : Items\n    fallback() if items.ready? { |token| consume(token) }\n  rescue ArgumentError\n    items\n  end\nend\n", "token"},
      "rescue-arm"       => {rescue_arm_source, "problem"},
      "else-arm"         => {else_arm_source, "token"},
      "ensure-arm"       => {ensure_arm_source, "token"},
    }

    cases.each do |label, details|
      source = details[0]
      bound_name = details[1]
      parsed = receiver_brace_ownership_parse(source, "postfix-body-var-call-forgery-#{label}")
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      tree = parsed.tree.not_nil!
      control = tree.nodes.find { |node| node.kind.if? && node.children.size == 3 }.not_nil!
      condition = tree.resolve(control.children.first)
      block = tree.resolve(condition.children.last)
      body_call = tree.resolve(block.children.first)
      body_call.kind.call?.should be_true
      body_call.name.should eq("consume")
      body_var = tree.resolve(body_call.children.first)
      body_var.kind.var?.should be_true
      body_var.name.should eq(bound_name)

      changed_nodes = tree.nodes
      changed_nodes[body_var.ref.index.to_i32] = AdamasV2::SyntaxNode.new(
        body_var.ref,
        AdamasV2::SyntaxNodeKind::Call,
        body_var.span,
        bound_name,
        nil,
        ([] of AdamasV2::NodeRef),
        AdamasV2::CallForm::Implicit,
        body_var.span,
        false,
        false,
        false,
        nil,
        nil,
        nil,
        ([] of AdamasV2::BlockParameterMetadata),
        nil
      )
      error = expect_raises(ArgumentError) do
        receiver_brace_rehome_tree(tree, changed_nodes, tree.root, "condition-body-var-call-#{label}")
      end
      error.message.should eq("MethodBody brace CallWithBlock binding: implicit Call for bound local #{bound_name} must be a Var")
    end
  end

  it "keeps the ordinary Not prefix source-authenticated in a callback body" do
    source = "class ReceiverBraceNotShape\n  def run(items : Items) : Items\n    fallback() if items.ready? { |byte| !predicate(byte.to_i32) }\n  end\nend\n"
    parsed = receiver_brace_ownership_parse(source, "postfix-not-prefix-shape")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    control = tree.nodes.find { |node| node.kind.if? && node.children.size == 3 }.not_nil!
    tree.receiver_brace_postfix_control_member?(control.ref).should be_true
    block = tree.resolve(tree.resolve(control.children.first).children.last)
    tree.resolve(block.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Not)
    not_node = tree.nodes.find(&.kind.not?).not_nil!
    operand = tree.resolve(not_node.children.first)
    source_nodes = tree.nodes
    source_nodes[not_node.ref.index.to_i32] = receiver_brace_copy_node(
      not_node,
      not_node.children,
      span: operand.span
    )

    error = expect_raises(ArgumentError) do
      receiver_brace_rehome_tree(tree, source_nodes, tree.root, "postfix-not-prefix-omitted")
    end
    error.message.should eq("Not requires one source-owned prefix token and one admitted operand without metadata")
  end
end
