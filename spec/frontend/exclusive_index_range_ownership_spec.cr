require "../spec_helper"

private def exclusive_index_range_probe_source(expression : String = "bytes[scalar_start...scalar_end]") : String
  "private module SyntaxFrontierProbe\n  def self.read(bytes : Bytes, scalar_start : Int32, scalar_end : Int32) : Bytes\n    #{expression}\n  end\nend\n"
end

private def exclusive_index_range_composed_source : String
  "private module SyntaxFrontierProbe\n  def self.read(bytes : Bytes, scalar_start : Int32, scalar_end : Int32) : CharacterLiteralLexeme\n    marker = scalar_start\n    CharacterLiteralLexeme.new(String.new(bytes[scalar_start...scalar_end]), scalar_end + 1)\n  end\nend\n"
end

private def exclusive_index_range_assigned_endpoint_source(bind_endpoints : Bool = true) : String
  assignments = if bind_endpoints
                  "    scalar_start = start_byte + 1\n    scalar_end = scalar_start + 1\n"
                else
                  ""
                end
  "private module CharacterLiteralSourceShape\n  def self.read(bytes : Bytes, start_byte : Int32) : CharacterLiteralLexeme\n    marker = start_byte\n#{assignments}    CharacterLiteralLexeme.new(String.new(bytes[scalar_start...scalar_end]), scalar_end + 1)\n  end\nend\n"
end

private def exclusive_index_range_conditional_binding_source(index_expression : String) : String
  "private module SyntaxFrontierProbe\n  def self.read(bytes : Bytes, scalar_start : Int32, flag : Bool) : Bytes\n    if flag\n      scalar_end = scalar_start + 1\n    else\n      marker = scalar_start\n    end\n    #{index_expression}\n  end\nend\n"
end

private def exclusive_index_range_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("exclusive-index-range-owner", "mem://exclusive-index-range/owner", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def exclusive_index_range_tuple_source(index_expression : String) : String
  "private module SyntaxFrontierProbe\n  def self.read(bytes : Bytes, start_byte : Int32, cursor : Int32) : Tuple(String, Int32)\n    {String.new(bytes[#{index_expression}]), cursor}\n  end\nend\n"
end

private def exclusive_index_range_direct_tuple_source(index_expression : String) : String
  "private module SyntaxFrontierProbe\n  def self.read(bytes : Bytes, start_byte : Int32, cursor : Int32) : Tuple(Bytes, Int32)\n    {bytes[#{index_expression}], cursor}\n  end\nend\n"
end

private def exclusive_index_range_span_text(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : String
  bytes = tree.revision.bytes
  String.new(bytes[node.span.start_byte.to_i32...node.span.end_byte.to_i32])
end

private def exclusive_index_range_call(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxNode
  tree.nodes.find { |node| node.kind.call? && node.call_form.try(&.index_read?) == true }.not_nil!
end

private def exclusive_index_range_literal(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxNode
  tree.nodes.find { |node| node.kind == AdamasV2::SyntaxNodeKind::RangeLiteral }.not_nil!
end

private def exclusive_index_range_copy_node(
  node : AdamasV2::SyntaxNode,
  *,
  kind : AdamasV2::SyntaxNodeKind? = nil,
  span : AdamasV2::SourceSpan? = nil,
  name : String? = nil,
  value : String? = nil,
  children : Array(AdamasV2::NodeRef)? = nil,
  call_form : AdamasV2::CallForm? = nil,
  name_span : AdamasV2::SourceSpan? = nil,
  path_is_absolute : Bool? = nil,
  is_struct : Bool? = nil,
  is_abstract : Bool? = nil,
  visibility : AdamasV2::DeclarationVisibility? = nil,
  end_span : AdamasV2::SourceSpan? = nil,
  integer_literal : AdamasV2::IntegerLiteralPayload? = nil,
  block_parameters : Array(AdamasV2::BlockParameterMetadata)? = nil,
  header_span : AdamasV2::SourceSpan? = nil,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    kind || node.kind,
    span || node.span,
    name || node.name,
    value || node.value,
    children || node.children,
    call_form || node.call_form,
    name_span || node.name_span,
    path_is_absolute || node.path_is_absolute,
    is_struct || node.is_struct,
    is_abstract || node.is_abstract,
    visibility || node.visibility,
    end_span || node.end_span,
    integer_literal || node.integer_literal,
    block_parameters || node.block_parameters,
    header_span || node.header_span
  )
end

private def exclusive_index_range_expect_rejected_tree(
  tree : AdamasV2::SyntaxTree,
  replacements : Array(AdamasV2::SyntaxNode),
) : Nil
  nodes = tree.nodes
  replacements.each { |node| nodes[node.ref.index.to_i32] = node }
  expect_raises(ArgumentError) do
    AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
  end
end

private def exclusive_index_range_rebase_span(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan?,
) : AdamasV2::SourceSpan?
  return nil unless span

  AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte)
end

private def exclusive_index_range_rebase_tree(
  tree : AdamasV2::SyntaxTree,
  source : String,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, "syntax-range-forgery")
  nodes = tree.nodes.map do |node|
    ref = AdamasV2::NodeRef.new(arena, node.ref.index)
    children = node.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
    block_parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(
        parameter.name,
        exclusive_index_range_rebase_span(revision, parameter.name_span).not_nil!
      )
    end
    AdamasV2::SyntaxNode.new(
      ref,
      node.kind,
      exclusive_index_range_rebase_span(revision, node.span).not_nil!,
      node.name,
      node.value,
      children,
      node.call_form,
      exclusive_index_range_rebase_span(revision, node.name_span),
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      exclusive_index_range_rebase_span(revision, node.end_span),
      node.integer_literal,
      block_parameters,
      exclusive_index_range_rebase_span(revision, node.header_span)
    )
  end
  root = AdamasV2::NodeRef.new(arena, tree.root.index)
  AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
end

private def exclusive_index_range_shift_offset(offset : Int64, insertion : Int64, delta : Int64) : Int64
  offset > insertion ? offset + delta : offset
end

private def exclusive_index_range_shift_span(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan?,
  insertion : Int64,
  delta : Int64,
) : AdamasV2::SourceSpan?
  return nil unless span

  AdamasV2::SourceSpan.new(
    revision,
    exclusive_index_range_shift_offset(span.start_byte, insertion, delta),
    exclusive_index_range_shift_offset(span.end_byte, insertion, delta)
  )
end

private def exclusive_index_range_clone_receiver_free_forgery_node(
  old_tree : AdamasV2::SyntaxTree,
  old_ref : AdamasV2::NodeRef,
  target_read_ref : AdamasV2::NodeRef,
  revision : AdamasV2::SourceRevision,
  arena : AdamasV2::ArenaId,
  insertion : Int64,
  delta : Int64,
  nodes : Array(AdamasV2::SyntaxNode),
  mapped_refs : Hash(Int32, AdamasV2::NodeRef),
) : AdamasV2::NodeRef
  if mapped = mapped_refs[old_ref.index.to_i32]?
    return mapped
  end

  old_node = old_tree.resolve(old_ref)
  children = old_node.children.map do |child_ref|
    exclusive_index_range_clone_receiver_free_forgery_node(
      old_tree, child_ref, target_read_ref, revision, arena, insertion, delta, nodes, mapped_refs
    )
  end

  if old_node.ref == target_read_ref
    lower_ref = mapped_refs[old_node.children[1].index.to_i32]
    lower = nodes[lower_ref.index.to_i32]
    upper_span = AdamasV2::SourceSpan.new(revision, insertion + 3, insertion + delta)
    upper_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    nodes << AdamasV2::SyntaxNode.new(
      upper_ref,
      AdamasV2::SyntaxNodeKind::Var,
      upper_span,
      "scalar_end",
      nil,
      [] of AdamasV2::NodeRef
    )
    range_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    range_span = AdamasV2::SourceSpan.new(revision, lower.span.start_byte, upper_span.end_byte)
    nodes << AdamasV2::SyntaxNode.new(
      range_ref,
      AdamasV2::SyntaxNodeKind::RangeLiteral,
      range_span,
      nil,
      "...",
      [lower_ref, upper_ref]
    )
    children = [children[0], range_ref]
  end

  ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  block_parameters = old_node.block_parameters.map do |parameter|
    AdamasV2::BlockParameterMetadata.new(
      parameter.name,
      exclusive_index_range_shift_span(revision, parameter.name_span, insertion, delta).not_nil!
    )
  end
  nodes << AdamasV2::SyntaxNode.new(
    ref,
    old_node.kind,
    exclusive_index_range_shift_span(revision, old_node.span, insertion, delta).not_nil!,
    old_node.name,
    old_node.value,
    children,
    old_node.call_form,
    exclusive_index_range_shift_span(revision, old_node.name_span, insertion, delta),
    old_node.path_is_absolute,
    old_node.is_struct,
    old_node.is_abstract,
    old_node.visibility,
    exclusive_index_range_shift_span(revision, old_node.end_span, insertion, delta),
    old_node.integer_literal,
    block_parameters,
    exclusive_index_range_shift_span(revision, old_node.header_span, insertion, delta)
  )
  mapped_refs[old_ref.index.to_i32] = ref
  ref
end

private def exclusive_index_range_receiver_free_forgery(
  parsed_tree : AdamasV2::SyntaxTree,
  source : String,
) : AdamasV2::SyntaxTree
  read = exclusive_index_range_call(parsed_tree)
  lower = parsed_tree.resolve(read.children[1])
  insertion = lower.span.end_byte
  inserted = "...scalar_end"
  new_source = source.byte_slice(0, insertion.to_i32) + inserted + source.byte_slice(insertion.to_i32, source.bytesize - insertion.to_i32)
  revision = AdamasV2::SourceRevision.capture(parsed_tree.revision.unit, new_source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, "receiver-free-range-forgery")
  nodes = [] of AdamasV2::SyntaxNode
  mapped_refs = Hash(Int32, AdamasV2::NodeRef).new
  root = exclusive_index_range_clone_receiver_free_forgery_node(
    parsed_tree,
    parsed_tree.root,
    read.ref,
    revision,
    arena,
    insertion,
    inserted.bytesize.to_i64,
    nodes,
    mapped_refs
  )
  AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
end

private def exclusive_index_range_append_comment_assignment(
  revision : AdamasV2::SourceRevision,
  arena : AdamasV2::ArenaId,
  nodes : Array(AdamasV2::SyntaxNode),
  source : String,
) : AdamasV2::NodeRef
  comment_start = source.index("# lower = 0").not_nil!.to_i64
  assignment_start = comment_start + 2
  target_end = assignment_start + "lower".bytesize
  value_start = assignment_start + "lower = ".bytesize
  assignment_end = assignment_start + "lower = 0".bytesize

  target_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  nodes << AdamasV2::SyntaxNode.new(
    target_ref,
    AdamasV2::SyntaxNodeKind::Var,
    AdamasV2::SourceSpan.new(revision, assignment_start, target_end),
    "lower",
    nil,
    [] of AdamasV2::NodeRef
  )

  value_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  nodes << AdamasV2::SyntaxNode.new(
    value_ref,
    AdamasV2::SyntaxNodeKind::NumberLiteral,
    AdamasV2::SourceSpan.new(revision, value_start, assignment_end),
    nil,
    "0",
    [] of AdamasV2::NodeRef,
    integer_literal: AdamasV2::IntegerLiteralPayload.new("0", 0_i64, AdamasV2::IntegerLiteralKind::Decimal)
  )

  assignment_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  nodes << AdamasV2::SyntaxNode.new(
    assignment_ref,
    AdamasV2::SyntaxNodeKind::Assign,
    AdamasV2::SourceSpan.new(revision, assignment_start, assignment_end),
    nil,
    nil,
    [target_ref, value_ref]
  )
  assignment_ref
end

private def exclusive_index_range_clone_with_comment_assignment(
  old_tree : AdamasV2::SyntaxTree,
  old_ref : AdamasV2::NodeRef,
  expressions_ref : AdamasV2::NodeRef,
  arena : AdamasV2::ArenaId,
  nodes : Array(AdamasV2::SyntaxNode),
  mapped_refs : Hash(Int32, AdamasV2::NodeRef),
  source : String,
) : AdamasV2::NodeRef
  if mapped = mapped_refs[old_ref.index.to_i32]?
    return mapped
  end

  old_node = old_tree.resolve(old_ref)
  children = old_node.children.map do |child_ref|
    exclusive_index_range_clone_with_comment_assignment(
      old_tree, child_ref, expressions_ref, arena, nodes, mapped_refs, source
    )
  end
  if old_ref == expressions_ref
    forged_assignment = exclusive_index_range_append_comment_assignment(old_tree.revision, arena, nodes, source)
    children.insert(children.size - 1, forged_assignment)
  end

  ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  nodes << AdamasV2::SyntaxNode.new(
    ref,
    old_node.kind,
    old_node.span,
    old_node.name,
    old_node.value,
    children,
    old_node.call_form,
    old_node.name_span,
    old_node.path_is_absolute,
    old_node.is_struct,
    old_node.is_abstract,
    old_node.visibility,
    old_node.end_span,
    old_node.integer_literal,
    old_node.block_parameters,
    old_node.header_span
  )
  mapped_refs[old_ref.index.to_i32] = ref
  ref
end

private def exclusive_index_range_comment_assignment_forgery(
  tree : AdamasV2::SyntaxTree,
  source : String,
) : AdamasV2::SyntaxTree
  body = tree.nodes.find(&.kind.method_body?).not_nil!
  expressions_ref = body.children.first
  raise ArgumentError.new("expected multiple receiver-method statements") unless tree.resolve(expressions_ref).kind.expressions?

  arena = AdamasV2::ArenaId.create(tree.revision, "comment-assignment-range-forgery")
  nodes = [] of AdamasV2::SyntaxNode
  mapped_refs = Hash(Int32, AdamasV2::NodeRef).new
  root = exclusive_index_range_clone_with_comment_assignment(
    tree, tree.root, expressions_ref, arena, nodes, mapped_refs, source
  )
  AdamasV2::SyntaxTree.new(tree.revision, arena, root, nodes)
end

describe "exclusive index range source ownership" do
  it "parses the self-source tuple index witness with an ordered source-owned lower endpoint" do
    source = exclusive_index_range_tuple_source("start_byte + 1...cursor")
    parsed = exclusive_index_range_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!

    tuple = tree.nodes.find(&.kind.tuple_literal?).not_nil!
    tuple.children.size.should eq(2)
    string_call = tree.resolve(tuple.children.first)
    string_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    string_call.name.should eq("new")
    string_call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    string_call.children.size.should eq(2)

    read = tree.resolve(string_call.children.last)
    read.call_form.should eq(AdamasV2::CallForm::IndexRead)
    read.children.size.should eq(2)
    tree.resolve(read.children.first).name.should eq("bytes")
    range = tree.resolve(read.children.last)
    range.kind.should eq(AdamasV2::SyntaxNodeKind::RangeLiteral)
    range.value.should eq("...")
    range.children.size.should eq(2)

    lower = tree.resolve(range.children.first)
    lower.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    lower.name.should eq("+")
    lower.call_form.should eq(AdamasV2::CallForm::Operator)
    lower.children.size.should eq(2)
    tree.resolve(lower.children.first).name.should eq("start_byte")
    tree.resolve(lower.children.last).value.should eq("1")
    upper = tree.resolve(range.children.last)
    upper.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    upper.name.should eq("cursor")

    exclusive_index_range_span_text(tree, tuple).should eq("{String.new(bytes[start_byte + 1...cursor]), cursor}")
    exclusive_index_range_span_text(tree, read).should eq("bytes[start_byte + 1...cursor]")
    exclusive_index_range_span_text(tree, range).should eq("start_byte + 1...cursor")
    exclusive_index_range_span_text(tree, lower).should eq("start_byte + 1")
    exclusive_index_range_span_text(tree, tree.resolve(lower.children.first)).should eq("start_byte")
    exclusive_index_range_span_text(tree, tree.resolve(lower.children.last)).should eq("1")
    exclusive_index_range_span_text(tree, upper).should eq("cursor")
    range.span.start_byte.should eq(lower.span.start_byte)
    range.span.end_byte.should eq(upper.span.end_byte)
    lower.span.end_byte.should eq(upper.span.start_byte - 3)
  end

  it "admits only the measured lower-plus and upper-minus endpoint arithmetic" do
    {
      {"start_byte...cursor", "start_byte", "cursor", nil, nil},
      {"start_byte + 1...cursor", "start_byte + 1", "cursor", "+", nil},
      {"start_byte...cursor - 1", "start_byte", "cursor - 1", nil, "-"},
      {"start_byte + 1...cursor - 1", "start_byte + 1", "cursor - 1", "+", "-"},
    }.each do |expression, expected_lower, expected_upper, lower_operator, upper_operator|
      source = exclusive_index_range_tuple_source(expression)
      parsed = exclusive_index_range_parse(source)
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), "#{expression}: #{parsed.issue.try(&.message)}"
      tree = parsed.tree.not_nil!
      read = exclusive_index_range_call(tree)
      range = tree.resolve(read.children.last)
      range.kind.should eq(AdamasV2::SyntaxNodeKind::RangeLiteral)
      lower = tree.resolve(range.children.first)
      upper = tree.resolve(range.children.last)
      exclusive_index_range_span_text(tree, lower).should eq(expected_lower)
      exclusive_index_range_span_text(tree, upper).should eq(expected_upper)

      if operator = lower_operator
        lower.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
        lower.name.should eq(operator)
        lower.call_form.should eq(AdamasV2::CallForm::Operator)
        tree.resolve(lower.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Var)
        tree.resolve(lower.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      else
        lower.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      end

      if operator = upper_operator
        upper.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
        upper.name.should eq(operator)
        upper.call_form.should eq(AdamasV2::CallForm::Operator)
        tree.resolve(upper.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Var)
        tree.resolve(upper.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      else
        upper.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      end
      exclusive_index_range_span_text(tree, range).should eq(expression)
    end
  end

  it "preserves ordinary arithmetic index reads and restores range-scanner context" do
    source = "private module SyntaxFrontierProbe\n  def self.read(bytes : Bytes, start_byte : Int32, cursor : Int32) : Tuple(UInt8, String)\n    first = bytes[start_byte + 1]\n    {String.new(bytes[start_byte + 1...cursor]), first.to_s}\n  end\nend\n"
    parsed = exclusive_index_range_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    tree.nodes.count { |node| node.kind.call? && node.call_form.try(&.index_read?) == true }.should eq(2)
    tree.nodes.count(&.kind.range_literal?).should eq(1)
    reads = tree.nodes.select { |node| node.kind.call? && node.call_form.try(&.index_read?) == true }
    first_index = tree.resolve(reads.first.children.last)
    first_index.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    first_index.name.should eq("+")
    first_index.call_form.should eq(AdamasV2::CallForm::Operator)
    tree.resolve(reads.last.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::RangeLiteral)
  end

  it "rejects unmeasured endpoint operators, parenthesized endpoints, and non-call tuple routes" do
    {
      "start_byte - 1...cursor",
      "start_byte + 1...cursor + 1",
      "start_byte + 1 + 2...cursor",
      "(start_byte + 1)...cursor",
      "start_byte...cursor + 1 - 1",
      "start_byte + 1....cursor",
      "start_byte + 1.5...cursor",
    }.each do |expression|
      parsed = exclusive_index_range_parse(exclusive_index_range_tuple_source(expression))
      parsed.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{expression}: #{parsed.issue.try(&.message)}"
      parsed.tree.should be_nil
      parsed.root.should be_nil
    end

    direct_tuple_read = exclusive_index_range_parse(exclusive_index_range_direct_tuple_source("start_byte...cursor"))
    direct_tuple_read.status.should eq(AdamasV2::ParseStatus::Unsupported)
    direct_tuple_read.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    direct_tuple_read.tree.should be_nil
    direct_tuple_read.root.should be_nil
  end

  it "binds the RangeLiteral to a direct statement in the exact private-module receiver method" do
    source = exclusive_index_range_probe_source
    parsed = exclusive_index_range_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    read = exclusive_index_range_call(tree)
    range = tree.resolve(read.children[1])
    lower, upper = range.children.map { |ref| tree.resolve(ref) }
    method_body = tree.nodes.find(&.kind.method_body?).not_nil!
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    nominal_body = tree.nodes.find(&.kind.nominal_body?).not_nil!
    owner = tree.nodes.find(&.kind.module_def?).not_nil!

    method_body.children.should eq([read.ref])
    method.children[0].should eq(tree.nodes.find(&.kind.method_self_receiver?).not_nil!.ref)
    method.children[2].should eq(method_body.ref)
    nominal_body.children.should contain(method.ref)
    owner.children.last.should eq(nominal_body.ref)
    read.children[1].should eq(range.ref)
    tree.resolve(read.children[0]).kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    range.kind.should eq(AdamasV2::SyntaxNodeKind::RangeLiteral)
    range.value.should eq("...")
    lower.name.should eq("scalar_start")
    upper.name.should eq("scalar_end")
    source.byte_slice(lower.span.end_byte.to_i32, (upper.span.start_byte - lower.span.end_byte).to_i32).should eq("...")
  end

  it "admits the observed two-call argument corridor and multi-statement receiver method" do
    source = exclusive_index_range_composed_source
    parsed = exclusive_index_range_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    body = tree.nodes.find(&.kind.method_body?).not_nil!
    body.children.size.should eq(1)
    statements = tree.resolve(body.children.first)
    statements.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    statements.children.size.should eq(2)
    tree.resolve(statements.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Assign)

    outer = tree.resolve(statements.children.last)
    outer.name.should eq("new")
    outer.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    inner = tree.resolve(outer.children[1])
    inner.name.should eq("new")
    inner.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    read = exclusive_index_range_call(tree)
    inner.children.last.should eq(read.ref)
    range = tree.resolve(read.children[1])
    range.kind.should eq(AdamasV2::SyntaxNodeKind::RangeLiteral)
    range.children.map { |ref| tree.resolve(ref).name }.should eq(["scalar_start", "scalar_end"])
  end

  it "admits target-shaped endpoints bound by earlier direct assignments and rejects the same unbound use" do
    source = exclusive_index_range_assigned_endpoint_source
    parsed = exclusive_index_range_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    body = tree.nodes.find(&.kind.method_body?).not_nil!
    statements = tree.resolve(body.children.first)
    statements.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    statements.children.size.should eq(4)
    lower_assignment = tree.resolve(statements.children[1])
    upper_assignment = tree.resolve(statements.children[2])
    lower_assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    tree.resolve(lower_assignment.children.first).name.should eq("scalar_start")
    upper_assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    tree.resolve(upper_assignment.children.first).name.should eq("scalar_end")
    read = exclusive_index_range_call(tree)
    range = tree.resolve(read.children[1])
    range.children.map { |ref| tree.resolve(ref).name }.should eq(["scalar_start", "scalar_end"])

    unbound_source = exclusive_index_range_assigned_endpoint_source(false)
    unbound = exclusive_index_range_parse(unbound_source)
    unbound.status.should_not eq(AdamasV2::ParseStatus::Complete)
    unbound.tree.should be_nil
    unbound.root.should be_nil
  end

  it "accepts underscore-prefixed ordinary identifiers as bound endpoints" do
    source = "private module SyntaxFrontierProbe\n  def self.read(bytes : Bytes, _scalar_start : Int32, _scalar_end : Int32) : Bytes\n    bytes[_scalar_start..._scalar_end]\n  end\nend\n"
    parsed = exclusive_index_range_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    range = tree.resolve(exclusive_index_range_call(tree).children[1])
    range.kind.should eq(AdamasV2::SyntaxNodeKind::RangeLiteral)
    range.children.map { |ref| tree.resolve(ref).name }.should eq(["_scalar_start", "_scalar_end"])
  end

  it "admits the range inside an authenticated private receiver-method wrapper" do
    source = "module SyntaxFrontierProbe\n  private def self.read(bytes : Bytes, scalar_start : Int32, scalar_end : Int32) : Bytes\n    bytes[scalar_start...scalar_end]\n  end\nend\n"
    parsed = exclusive_index_range_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "read" }.not_nil!
    wrapper = tree.nodes.find { |node| node.kind.visibility_modifier? && node.children == [method.ref] }.not_nil!
    wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
    tree.resolve(exclusive_index_range_call(tree).children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::RangeLiteral)
  end

  it "does not treat a conditional-only assignment as an admitted range endpoint binding" do
    scalar_source = exclusive_index_range_conditional_binding_source("bytes[scalar_start]")
    scalar = exclusive_index_range_parse(scalar_source)
    scalar.status.should eq(AdamasV2::ParseStatus::Complete), scalar.issue.try(&.message)
    scalar_tree = scalar.tree.not_nil!
    scalar_read = exclusive_index_range_call(scalar_tree)
    scalar_tree.resolve(scalar_read.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    scalar_tree.nodes.none? { |node| node.kind == AdamasV2::SyntaxNodeKind::RangeLiteral }.should be_true

    range_source = exclusive_index_range_conditional_binding_source("bytes[scalar_start...scalar_end]")
    range = exclusive_index_range_parse(range_source)
    range.status.should eq(AdamasV2::ParseStatus::Unsupported), range.issue.try(&.message)
    range.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    range.issue.not_nil!.message.should eq("exclusive index range upper endpoint is outside the bound Var or Var - integer slice")
    range.tree.should be_nil
    range.root.should be_nil
  end

  it "rejects a forged intermediate assignment inside a genuine comment" do
    source = "private module SyntaxFrontierProbe\n  def self.read(bytes : Bytes, start_byte : Int32, upper : Int32) : Bytes\n    lower = start_byte + 1\n    # lower = 0\n    bytes[lower...upper]\n  end\nend\n"
    parsed = exclusive_index_range_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    body = tree.nodes.find(&.kind.method_body?).not_nil!
    statements = tree.resolve(body.children.first)
    statements.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    statements.children.size.should eq(2)
    tree.resolve(statements.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    range = tree.resolve(exclusive_index_range_call(tree).children[1])
    range.children.map { |ref| tree.resolve(ref).name }.should eq(["lower", "upper"])

    error = expect_raises(ArgumentError) do
      exclusive_index_range_comment_assignment_forgery(tree, source)
    end
    error.message.not_nil!.should eq("RangeLiteral must be an admitted exclusive index of an ordinary IndexRead in a receiver-method statement corridor")
  end

  it "admits ranges through ordinary parenthesized and implicit argument slots" do
    {
      {"parenthesized", "consume(bytes[scalar_start...scalar_end])", AdamasV2::CallForm::ParenthesizedDirect},
      {"implicit", "consume bytes[scalar_start...scalar_end]", AdamasV2::CallForm::ImplicitArguments},
    }.each do |label, expression, expected_form|
      parsed = exclusive_index_range_parse(exclusive_index_range_probe_source(expression))
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{parsed.issue.try(&.message)}"
      tree = parsed.tree.not_nil!
      read = exclusive_index_range_call(tree)
      parent = tree.nodes.find { |node| node.kind.call? && node.children.includes?(read.ref) }.not_nil!
      parent.call_form.should eq(expected_form)
      parent.children.index(read.ref).should eq(0)
      tree.resolve(read.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::RangeLiteral)
    end
  end

  it "rejects forged call form, wrong operand slot, and generic malformed ancestor shape" do
    parsed = exclusive_index_range_parse(exclusive_index_range_probe_source)
    tree = parsed.tree.not_nil!
    read = exclusive_index_range_call(tree)
    method_body = tree.nodes.find(&.kind.method_body?).not_nil!

    safe_form = exclusive_index_range_copy_node(read, name: "[]?", call_form: AdamasV2::CallForm::IndexReadSafe)
    exclusive_index_range_expect_rejected_tree(tree, [safe_form])

    other_call_form = exclusive_index_range_copy_node(read, call_form: AdamasV2::CallForm::ReceiverParenthesized)
    exclusive_index_range_expect_rejected_tree(tree, [other_call_form])

    wrong_slot = exclusive_index_range_copy_node(read, children: read.children.reverse)
    exclusive_index_range_expect_rejected_tree(tree, [wrong_slot])

    # This mutation tests generic MethodBody shape validation, not the range-specific owner guard.
    malformed_ancestor = exclusive_index_range_copy_node(method_body, kind: AdamasV2::SyntaxNodeKind::Expressions)
    exclusive_index_range_expect_rejected_tree(tree, [malformed_ancestor])
  end

  it "rejects a forged receiver name detached from its source span" do
    tree = exclusive_index_range_parse(exclusive_index_range_probe_source).tree.not_nil!
    read = exclusive_index_range_call(tree)
    receiver = tree.resolve(read.children[0])
    exclusive_index_range_expect_rejected_tree(tree, [exclusive_index_range_copy_node(receiver, name: "other_bytes")])
  end

  it "rejects a forged lower endpoint name" do
    tree = exclusive_index_range_parse(exclusive_index_range_probe_source).tree.not_nil!
    range = exclusive_index_range_literal(tree)
    lower = tree.resolve(range.children[0])
    exclusive_index_range_expect_rejected_tree(tree, [exclusive_index_range_copy_node(lower, name: "scalar_end")])
  end

  it "rejects a forged upper endpoint name" do
    tree = exclusive_index_range_parse(exclusive_index_range_probe_source).tree.not_nil!
    range = exclusive_index_range_literal(tree)
    upper = tree.resolve(range.children[1])
    exclusive_index_range_expect_rejected_tree(tree, [exclusive_index_range_copy_node(upper, name: "scalar_start")])
  end

  it "rejects forged Var names inside measured arithmetic endpoints" do
    source = exclusive_index_range_tuple_source("start_byte + 1...cursor - 1")

    lower_tree = exclusive_index_range_parse(source).tree.not_nil!
    lower_range = exclusive_index_range_literal(lower_tree)
    lower = lower_tree.resolve(lower_range.children.first)
    lower_variable = lower_tree.resolve(lower.children.first)
    exclusive_index_range_span_text(lower_tree, lower_variable).should eq("start_byte")
    exclusive_index_range_expect_rejected_tree(
      lower_tree,
      [exclusive_index_range_copy_node(lower_variable, name: "cursor")]
    )

    upper_tree = exclusive_index_range_parse(source).tree.not_nil!
    upper_range = exclusive_index_range_literal(upper_tree)
    upper = upper_tree.resolve(upper_range.children.last)
    upper_variable = upper_tree.resolve(upper.children.first)
    exclusive_index_range_span_text(upper_tree, upper_variable).should eq("cursor")
    exclusive_index_range_expect_rejected_tree(
      upper_tree,
      [exclusive_index_range_copy_node(upper_variable, name: "start_byte")]
    )
  end

  it "rejects a forged prior assignment name even when formal parameters bind both endpoints" do
    source = "private module SyntaxFrontierProbe\n  def self.read(bytes : Bytes, scalar_start : Int32, scalar_end : Int32) : Bytes\n    prefix = scalar_start\n    bytes[scalar_start...scalar_end]\n  end\nend\n"
    tree = exclusive_index_range_parse(source).tree.not_nil!
    assignment = tree.nodes.find(&.kind.assign?).not_nil!
    target = tree.resolve(assignment.children.first)
    target.name.should eq("prefix")
    exclusive_index_range_expect_rejected_tree(
      tree,
      [exclusive_index_range_copy_node(target, name: "scalar_start")]
    )
  end

  it "rejects a narrowed lower endpoint source span" do
    tree = exclusive_index_range_parse(exclusive_index_range_probe_source).tree.not_nil!
    range = exclusive_index_range_literal(tree)
    lower = tree.resolve(range.children[0])
    narrowed_lower = AdamasV2::SourceSpan.new(tree.revision, lower.span.start_byte + 1, lower.span.end_byte)
    exclusive_index_range_expect_rejected_tree(tree, [exclusive_index_range_copy_node(lower, span: narrowed_lower)])
  end

  it "rejects reversed lower and upper endpoint order" do
    tree = exclusive_index_range_parse(exclusive_index_range_probe_source).tree.not_nil!
    range = exclusive_index_range_literal(tree)
    exclusive_index_range_expect_rejected_tree(tree, [exclusive_index_range_copy_node(range, children: range.children.reverse)])
  end

  it "admits a complete comment separator across CRLF source lines" do
    source = "private module SyntaxFrontierProbe\r\n  def self.read(bytes : Bytes, scalar_start : Int32, scalar_end : Int32) : Bytes\r\n    lower = scalar_start\r\n    # a complete source comment\r\n    bytes[lower...scalar_end]\r\n  end\r\nend\r\n"
    parsed = exclusive_index_range_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    body = tree.nodes.find(&.kind.method_body?).not_nil!
    statements = tree.resolve(body.children.first)
    statements.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    statements.children.size.should eq(2)
    tree.resolve(exclusive_index_range_call(tree).children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::RangeLiteral)
  end

  it "admits a semicolon separator between direct receiver-method statements" do
    source = "private module SyntaxFrontierProbe\n  def self.read(bytes : Bytes, scalar_start : Int32, scalar_end : Int32) : Bytes\n    lower = scalar_start; bytes[lower...scalar_end]\n  end\nend\n"
    parsed = exclusive_index_range_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    body = tree.nodes.find(&.kind.method_body?).not_nil!
    statements = tree.resolve(body.children.first)
    statements.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    statements.children.size.should eq(2)
    tree.resolve(exclusive_index_range_call(tree).children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::RangeLiteral)
  end

  it "rejects a whitespace-only gap between a bound assignment and range read" do
    source = "private module SyntaxFrontierProbe\n  def self.read(bytes : Bytes, scalar_start : Int32, scalar_end : Int32) : Bytes\n    lower = scalar_start\n    bytes[lower...scalar_end]\n  end\nend\n"
    parsed = exclusive_index_range_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!

    gap_marker = "scalar_start\n    bytes["
    gap_start = source.index(gap_marker).not_nil! + "scalar_start".bytesize
    forged_source = source.byte_slice(0, gap_start) + " " + source.byte_slice(gap_start + 1, source.bytesize - gap_start - 1)
    forged_source.bytesize.should eq(source.bytesize)

    forged_parse = exclusive_index_range_parse(forged_source)
    forged_parse.status.should_not eq(AdamasV2::ParseStatus::Complete)
    forged_parse.tree.should be_nil
    forged_parse.root.should be_nil

    expect_raises(ArgumentError) do
      exclusive_index_range_rebase_tree(tree, forged_source)
    end
  end

  it "rejects a whitespace-only gap from the method signature to its first statement" do
    source = exclusive_index_range_probe_source
    parsed = exclusive_index_range_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!

    gap_marker = ") : Bytes\n    bytes["
    gap_start = source.index(gap_marker).not_nil! + ") : Bytes".bytesize
    forged_source = source.byte_slice(0, gap_start) + " " + source.byte_slice(gap_start + 1, source.bytesize - gap_start - 1)
    forged_source.bytesize.should eq(source.bytesize)

    forged_parse = exclusive_index_range_parse(forged_source)
    forged_parse.status.should_not eq(AdamasV2::ParseStatus::Complete)
    forged_parse.tree.should be_nil
    forged_parse.root.should be_nil

    expect_raises(ArgumentError) do
      exclusive_index_range_rebase_tree(tree, forged_source)
    end
  end

  it "rejects source-consistent RangeLiteral trees under a receiver-free method owner" do
    source = "private module SyntaxFrontierProbe\n  def read(bytes : Bytes, scalar_start : Int32, scalar_end : Int32) : Bytes\n    bytes[scalar_start]\n  end\nend\n"
    parsed = exclusive_index_range_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    scalar_tree = parsed.tree.not_nil!
    scalar_read = exclusive_index_range_call(scalar_tree)
    scalar_tree.resolve(scalar_read.children[1]).name.should eq("scalar_start")

    # The helper rebuilds a fully source-consistent arena with a valid RangeLiteral
    # under IndexRead; only the unsupported receiver-free owner should reject it.
    error = expect_raises(ArgumentError) do
      exclusive_index_range_receiver_free_forgery(scalar_tree, source)
    end
    error.message.not_nil!.should eq("RangeLiteral must be an admitted exclusive index of an ordinary IndexRead in a receiver-method statement corridor")
  end

  it "rejects a delimiter whose source bytes or endpoint gap are forged" do
    source = exclusive_index_range_probe_source
    tree = exclusive_index_range_parse(source).tree.not_nil!
    marker = "scalar_start...scalar_end"
    source_start = source.index(marker).not_nil!
    operator_start = source_start + "scalar_start".bytesize

    {".. ", ". .", ".# "}.each do |replacement|
      forged_source = source.byte_slice(0, operator_start) + replacement + source.byte_slice(operator_start + 3, source.bytesize - operator_start - 3)
      expect_raises(ArgumentError) do
        exclusive_index_range_rebase_tree(tree, forged_source)
      end
    end
  end

  it "rejects RangeLiteral nodes carrying unrelated metadata" do
    tree = exclusive_index_range_parse(exclusive_index_range_probe_source).tree.not_nil!
    range = exclusive_index_range_literal(tree)

    exclusive_index_range_expect_rejected_tree(tree, [exclusive_index_range_copy_node(range, name: "forged")])
    exclusive_index_range_expect_rejected_tree(tree, [exclusive_index_range_copy_node(range, call_form: AdamasV2::CallForm::Operator)])
    payload = AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal)
    exclusive_index_range_expect_rejected_tree(tree, [exclusive_index_range_copy_node(range, integer_literal: payload)])
    exclusive_index_range_expect_rejected_tree(tree, [exclusive_index_range_copy_node(range, path_is_absolute: true)])
  end

  it "refuses bare, assigned, controlled, receiver-free, and non-method range owners without a tree" do
    cases = [
      {"bare range argument", "consume(scalar_start...scalar_end)"},
      {"assignment", "result = bytes[scalar_start...scalar_end]"},
      {"opassign", "bytes[scalar_start...scalar_end] += fallback"},
      {"call receiver", "bytes[scalar_start...scalar_end].to_s"},
      {"return", "return bytes[scalar_start...scalar_end]"},
      {"conditional body", "if scalar_start > 0\n  bytes[scalar_start...scalar_end]\nelse\n  bytes[scalar_start]\nend"},
    ]
    cases.each do |label, expression|
      source = exclusive_index_range_probe_source(expression)
      parsed = exclusive_index_range_parse(source)
      parsed.status.should_not eq(AdamasV2::ParseStatus::Complete), "#{label} unexpectedly parsed"
      parsed.tree.should be_nil, "#{label} published a partial tree"
      parsed.root.should be_nil, "#{label} published a root"
    end

    unsupported_owners = [
      {"receiver-free function", "def read(bytes : Bytes, scalar_start : Int32, scalar_end : Int32) : Bytes\n  bytes[scalar_start...scalar_end]\nend\n"},
      {"class instance method", "class SyntaxFrontierProbe\n  def read(bytes : Bytes, scalar_start : Int32, scalar_end : Int32) : Bytes\n    bytes[scalar_start...scalar_end]\n  end\nend\n"},
      {"top-level expression", "bytes[scalar_start...scalar_end]\n"},
      {"unbound lower endpoint", "private module SyntaxFrontierProbe\n  def self.read(bytes : Bytes, scalar_end : Int32) : Bytes\n    bytes[scalar_start...scalar_end]\n  end\nend\n"},
      {"unbound upper endpoint", "private module SyntaxFrontierProbe\n  def self.read(bytes : Bytes, scalar_start : Int32) : Bytes\n    bytes[scalar_start...scalar_end]\n  end\nend\n"},
    ]
    unsupported_owners.each do |label, source|
      parsed = exclusive_index_range_parse(source)
      parsed.status.should_not eq(AdamasV2::ParseStatus::Complete), "#{label} unexpectedly parsed"
      parsed.tree.should be_nil, "#{label} published a partial tree"
      parsed.root.should be_nil, "#{label} published a root"
    end

    call_block_source = "private module SyntaxFrontierProbe\n  def self.read(bytes : Bytes, scalar_start : Int32, scalar_end : Int32) : Bytes\n    bytes.each do |element|\n      bytes[scalar_start...scalar_end]\n    end\n    bytes[scalar_start]\n  end\nend\n"
    call_block = exclusive_index_range_parse(call_block_source)
    call_block.status.should_not eq(AdamasV2::ParseStatus::Complete), "CallWithBlock body unexpectedly admitted a range"
    call_block.tree.should be_nil
    call_block.root.should be_nil
  end
end

module AdamasV2
  describe "exclusive index range numeric scanner context" do
    it "keeps numeric triple-dot admission scoped and restores legacy classification after abort" do
      revision = SourceRevision.capture(
        SourceUnitKey.new("exclusive-index-range-cursor", "mem://exclusive-index-range/cursor", "root"),
        "1...cursor".to_slice
      )
      cursor = TokenCursor.new(revision)
      original_context = cursor.context

      legacy = cursor.raw_item_at(0).as(ParseUnsupported)
      legacy.kind.should eq(LexUnsupportedKind::Syntax)
      legacy.span.start_byte.should eq(0_i64)
      legacy.span.end_byte.should eq(10_i64)

      expect_raises(ParserAbort) do
        cursor.with_exclusive_index_range_delimiter_tokens do
          cursor.context.exclusive_index_range_delimiter_tokens_enabled?.should be_true
          number = cursor.raw_item_at(0).as(ParseToken)
          number.kind.should eq(LexTokenKind::IntegerLiteral)
          number.value.should eq("1")
          number.span.start_byte.should eq(0_i64)
          number.span.end_byte.should eq(1_i64)
          cursor.advance_raw(1)

          delimiter = cursor.raw_item_at(0).as(ParseToken)
          delimiter.kind.should eq(LexTokenKind::ExclusiveIndexRangeDelimiter)
          delimiter.value.should eq("...")
          delimiter.span.start_byte.should eq(1_i64)
          delimiter.span.end_byte.should eq(4_i64)
          suffix = cursor.raw_item_at(1).as(ParseToken)
          suffix.kind.should eq(LexTokenKind::Identifier)
          suffix.value.should eq("cursor")
          suffix.span.start_byte.should eq(4_i64)
          suffix.span.end_byte.should eq(10_i64)
          raise ParserAbort.new(
            ParseStatus::Unsupported,
            ParseIssue.new(
              ParseIssueCode::UnsupportedSyntax,
              "range scanner context restore probe",
              SourceSpan.new(revision, 1_i64, 4_i64)
            )
          )
        end
      end

      cursor.context.should eq(original_context)
      cursor.context.exclusive_index_range_delimiter_tokens_enabled?.should be_false
      restored = cursor.raw_item_at(0).as(ParseUnsupported)
      restored.kind.should eq(LexUnsupportedKind::Syntax)
      restored.span.start_byte.should eq(1_i64)
      restored.span.end_byte.should eq(10_i64)
    end
  end
end
