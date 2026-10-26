require "../spec_helper"

private def proc_owner_guard_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("proc-owner-guard", "mem://proc-owner-guard/donor", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def proc_owner_guard_span(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : AdamasV2::SourceSpan
  AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte)
end

private def proc_owner_guard_rebind_tree(
  tree : AdamasV2::SyntaxTree,
  source : String,
  label : String,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, label)
  nodes = tree.nodes.map do |node|
    ref = AdamasV2::NodeRef.new(arena, node.ref.index)
    children = node.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(parameter.name, proc_owner_guard_span(revision, parameter.name_span))
    end
    AdamasV2::SyntaxNode.new(
      ref,
      node.kind,
      proc_owner_guard_span(revision, node.span),
      node.name,
      node.value,
      children,
      node.call_form,
      node.name_span.try { |span| proc_owner_guard_span(revision, span) },
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span.try { |span| proc_owner_guard_span(revision, span) },
      node.integer_literal,
      parameters,
      node.header_span.try { |span| proc_owner_guard_span(revision, span) }
    )
  end
  root = AdamasV2::NodeRef.new(arena, tree.root.index)
  AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
end

private def proc_owner_guard_subtree(
  tree : AdamasV2::SyntaxTree,
  target : AdamasV2::SyntaxNode,
  label : String,
) : AdamasV2::SyntaxTree
  selected = [] of Int32
  pending = [target.ref.index.to_i32]
  until pending.empty?
    index = pending.pop
    next if selected.includes?(index)

    selected << index
    tree.nodes[index].children.each { |child| pending << child.index.to_i32 }
  end
  selected.sort!

  arena = AdamasV2::ArenaId.create(tree.revision, label)
  remap = {} of Int32 => Int32
  selected.each_with_index { |old_index, new_index| remap[old_index] = new_index.to_i32 }
  nodes = selected.map do |old_index|
    node = tree.nodes[old_index]
    ref = AdamasV2::NodeRef.new(arena, remap[old_index].to_i64)
    children = node.children.map do |child|
      AdamasV2::NodeRef.new(arena, remap[child.index.to_i32].to_i64)
    end
    AdamasV2::SyntaxNode.new(
      ref,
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
      node.header_span
    )
  end
  root = AdamasV2::NodeRef.new(arena, remap[target.ref.index.to_i32].to_i64)
  AdamasV2::SyntaxTree.new(tree.revision, arena, root, nodes)
end

private class ProcOwnerForgedTreeBuilder
  getter source : String
  getter revision : AdamasV2::SourceRevision
  getter arena : AdamasV2::ArenaId

  @nodes : Array(AdamasV2::SyntaxNode)

  def initialize(@source : String, label : String)
    @revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("proc-owner-forgery", "mem://proc-owner-forgery/#{label}", "root"),
      @source.to_slice
    )
    @arena = AdamasV2::ArenaId.create(@revision, label)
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

  def span_between(start_byte : Int32, end_byte : Int32) : AdamasV2::SourceSpan
    AdamasV2::SourceSpan.new(@revision, start_byte.to_i64, end_byte.to_i64)
  end

  def append(
    kind : AdamasV2::SyntaxNodeKind,
    node_span : AdamasV2::SourceSpan,
    children : Array(AdamasV2::NodeRef) = [] of AdamasV2::NodeRef,
    name : String? = nil,
    call_form : AdamasV2::CallForm? = nil,
    name_span : AdamasV2::SourceSpan? = nil,
    end_span : AdamasV2::SourceSpan? = nil,
  ) : AdamasV2::NodeRef
    ref = AdamasV2::NodeRef.new(@arena, @nodes.size.to_i64)
    @nodes << AdamasV2::SyntaxNode.new(
      ref, kind, node_span, name, nil, children, call_form, name_span,
      false, false, false, nil, end_span
    )
    ref
  end

  def finish(root : AdamasV2::NodeRef) : AdamasV2::SyntaxTree
    AdamasV2::SyntaxTree.new(@revision, @arena, root, @nodes)
  end
end

private def proc_owner_guard_nested_proc_tree : AdamasV2::SyntaxTree
  source = "->(outer : Int32) { consume(->(inner : Int32) { inner }) }"
  builder = ProcOwnerForgedTreeBuilder.new(source, "nested-proc")

  inner_segment = builder.append(AdamasV2::SyntaxNodeKind::PathSegment, builder.span("Int32", 1), name: "Int32")
  inner_type = builder.append(AdamasV2::SyntaxNodeKind::Path, builder.span("Int32", 1), [inner_segment])
  inner_parameter_span = builder.span("inner : Int32")
  inner_parameter_name = builder.span("inner")
  inner_parameter = builder.append(
    AdamasV2::SyntaxNodeKind::ProcLiteralParameter,
    inner_parameter_span,
    [inner_type],
    name: "inner",
    name_span: inner_parameter_name
  )
  inner_arrow = builder.append(AdamasV2::SyntaxNodeKind::ProcLiteralArrow, builder.span("->", 1))
  inner_var = builder.append(AdamasV2::SyntaxNodeKind::Var, builder.span("inner", 1), name: "inner")
  inner_body_open = source.index("{ inner }").not_nil!
  inner_body_span = builder.span_between(inner_body_open, inner_body_open + "{ inner }".bytesize)
  inner_body = builder.append(AdamasV2::SyntaxNodeKind::ProcLiteralBody, inner_body_span, [inner_var])
  inner_proc_span = builder.span_between(builder.span("->", 1).start_byte.to_i, inner_body_span.end_byte.to_i)
  inner_proc = builder.append(
    AdamasV2::SyntaxNodeKind::ProcLiteral,
    inner_proc_span,
    [inner_arrow, inner_parameter, inner_body]
  )

  call_name = builder.span("consume")
  call_start = call_name.start_byte.to_i
  call_end = source.rindex(')').not_nil! + 1
  call = builder.append(
    AdamasV2::SyntaxNodeKind::Call,
    builder.span_between(call_start, call_end),
    [inner_proc],
    name: "consume",
    call_form: AdamasV2::CallForm::ParenthesizedDirect,
    name_span: call_name
  )
  outer_body_open = source.index("{ consume(").not_nil!
  outer_body_close = source.rindex('}').not_nil! + 1
  outer_body = builder.append(
    AdamasV2::SyntaxNodeKind::ProcLiteralBody,
    builder.span_between(outer_body_open, outer_body_close),
    [call]
  )
  outer_segment = builder.append(AdamasV2::SyntaxNodeKind::PathSegment, builder.span("Int32", 0), name: "Int32")
  outer_type = builder.append(AdamasV2::SyntaxNodeKind::Path, builder.span("Int32", 0), [outer_segment])
  outer_parameter_name = builder.span("outer")
  outer_parameter_span = builder.span("outer : Int32")
  outer_parameter = builder.append(
    AdamasV2::SyntaxNodeKind::ProcLiteralParameter,
    outer_parameter_span,
    [outer_type],
    name: "outer",
    name_span: outer_parameter_name
  )
  outer_arrow = builder.append(AdamasV2::SyntaxNodeKind::ProcLiteralArrow, builder.span("->", 0))
  outer = builder.append(
    AdamasV2::SyntaxNodeKind::ProcLiteral,
    builder.span_between(0, source.bytesize),
    [outer_arrow, outer_parameter, outer_body]
  )
  builder.finish(outer)
end

private def proc_owner_guard_call_block_tree : AdamasV2::SyntaxTree
  source = "receiver.process do\n  consume(->(value : Int32) { value })\nend"
  builder = ProcOwnerForgedTreeBuilder.new(source, "call-block-argument")

  type_span = builder.span("Int32")
  type_segment = builder.append(AdamasV2::SyntaxNodeKind::PathSegment, type_span, name: "Int32")
  type_path = builder.append(AdamasV2::SyntaxNodeKind::Path, type_span, [type_segment])
  parameter_name = builder.span("value")
  parameter_span = builder.span("value : Int32")
  parameter = builder.append(
    AdamasV2::SyntaxNodeKind::ProcLiteralParameter,
    parameter_span,
    [type_path],
    name: "value",
    name_span: parameter_name
  )
  arrow = builder.append(AdamasV2::SyntaxNodeKind::ProcLiteralArrow, builder.span("->"))
  value = builder.append(AdamasV2::SyntaxNodeKind::Var, builder.span("value", 1), name: "value")
  body_text = builder.span("{ value }")
  body = builder.append(
    AdamasV2::SyntaxNodeKind::ProcLiteralBody,
    body_text,
    [value]
  )
  proc_span = builder.span_between(builder.span("->").start_byte.to_i, body_text.end_byte.to_i)
  proc_literal = builder.append(
    AdamasV2::SyntaxNodeKind::ProcLiteral,
    proc_span,
    [arrow, parameter, body]
  )

  consume_name = builder.span("consume")
  consume_close = builder.source.index(")", body_text.end_byte.to_i32).not_nil!.to_i64
  consume_call = builder.append(
    AdamasV2::SyntaxNodeKind::Call,
    builder.span_between(consume_name.start_byte.to_i, (consume_close + 1).to_i),
    [proc_literal],
    name: "consume",
    call_form: AdamasV2::CallForm::ParenthesizedDirect,
    name_span: consume_name
  )

  outer_receiver_span = builder.span("receiver")
  outer_receiver = builder.append(AdamasV2::SyntaxNodeKind::Var, outer_receiver_span, name: "receiver")
  process_name = builder.span("process")
  receiver_call = builder.append(
    AdamasV2::SyntaxNodeKind::Call,
    builder.span_between(outer_receiver_span.start_byte.to_i, process_name.end_byte.to_i),
    [outer_receiver],
    name: "process",
    call_form: AdamasV2::CallForm::Receiver,
    name_span: process_name
  )
  ending = builder.span("end")
  block = builder.append(
    AdamasV2::SyntaxNodeKind::Block,
    builder.span_between(builder.span("do").start_byte.to_i, ending.end_byte.to_i),
    [consume_call],
    end_span: ending
  )
  call_with_block = builder.append(
    AdamasV2::SyntaxNodeKind::CallWithBlock,
    builder.span_between(outer_receiver_span.start_byte.to_i, ending.end_byte.to_i),
    [receiver_call, block]
  )
  builder.finish(call_with_block)
end

describe "Proc-literal source shape and ownership validators" do
  it "admits a source-authentic typed parameter without whitespace after the colon" do
    parsed = proc_owner_guard_parse("->(value:Int32){value}")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    tree.nodes.any?(&.kind.proc_literal_parameter?).should be_true
  end

  it "rejects a source-correct parameter list whose separator is not a comma" do
    source = "->(left : Int32, right : Bool) { left }"
    parsed = proc_owner_guard_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    bytes = tree.revision.bytes
    bytes[source.index(',').not_nil!] = ';'.ord.to_u8
    error = expect_raises(ArgumentError) do
      proc_owner_guard_rebind_tree(tree, String.new(bytes), "proc-bad-parameter-delimiter")
    end
    error.message.not_nil!.should contain("ProcLiteral requires an exact arrow, optional typed parameters, and an ordered delimited body")
  end

  it "rejects a comma forged as a statement separator in an ordered body" do
    source = "->(value : Int32) { first = value\nfirst }"
    parsed = proc_owner_guard_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    bytes = tree.revision.bytes
    separator = source.index('\n').not_nil!
    bytes[separator] = ','.ord.to_u8
    error = expect_raises(ArgumentError) do
      proc_owner_guard_rebind_tree(tree, String.new(bytes), "proc-bad-body-gap")
    end
    error.message.not_nil!.should contain("ProcLiteralBody requires ordered source-owned statements inside exact delimiters")
  end

  it "rejects Arrow, Parameter, and Body helpers detached as independent roots" do
    parsed = proc_owner_guard_parse("->(value : Int32) { value }")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    helper_names = {
      "ProcLiteralArrow"     => "ProcLiteral helper nodes require their exact ProcLiteral parent and slot",
      "ProcLiteralParameter" => "ProcLiteral helper nodes require their exact ProcLiteral parent and slot",
      "ProcLiteralBody"      => "ProcLiteral helper nodes require their exact ProcLiteral parent and slot",
    }

    helper_names.each do |kind_name, expected_message|
      helper = tree.nodes.find { |node| node.kind.to_s == kind_name }.not_nil!
      error = expect_raises(ArgumentError) do
        proc_owner_guard_subtree(tree, helper, "orphan-#{kind_name}")
      end
      error.message.not_nil!.should contain(expected_message)
    end
  end

  it "rejects a valid helper node owned by an unrelated MethodBody" do
    builder = ProcOwnerForgedTreeBuilder.new("->", "helper-under-method-body")
    arrow = builder.append(AdamasV2::SyntaxNodeKind::ProcLiteralArrow, builder.span("->"))
    body = builder.append(AdamasV2::SyntaxNodeKind::MethodBody, builder.span("->"), [arrow])
    error = expect_raises(ArgumentError) { builder.finish(body) }
    error.message.not_nil!.should contain("ProcLiteral helper nodes require their exact ProcLiteral parent and slot")
  end

  it "rejects a nested Proc whose inner call and argument spans are source-authentic" do
    error = expect_raises(ArgumentError) { proc_owner_guard_nested_proc_tree }
    error.message.not_nil!.should contain("ProcLiteral is outside an admitted expression owner")
  end

  it "refuses a source-authentic Proc call argument inside a call-block body" do
    source = "class ProcOwnerCallBlockProbe\n  def run\n    @receiver.process() do\n      consume(->(value : Int32) { value })\n    end\n  end\nend\n"
    parsed = proc_owner_guard_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Unsupported), parsed.issue.try(&.message)
    parsed.tree.should be_nil
    parsed.root.should be_nil
    issue = parsed.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    issue.message.should eq("Proc literals inside call-block bodies are outside the owner slice")
    span = issue.range.as(AdamasV2::SourceSpan)
    span.validate_for!(parsed.revision)
    span.start_byte.should eq(source.index("->").not_nil!.to_i64)
  end

  it "rejects a forged otherwise-valid parenthesized argument below CallWithBlock and Block" do
    error = expect_raises(ArgumentError) { proc_owner_guard_call_block_tree }
    error.message.not_nil!.should eq("ProcLiteral is outside an admitted expression owner")
  end
end
