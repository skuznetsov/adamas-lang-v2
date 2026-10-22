require "../spec_helper"

module AdamasV2
  # Exercise the same source-token and node-shape seams used by tree validation
  # without granting a forged parent tree any additional authority.
  def self.range_token_for_spec?(
    revision : SourceRevision,
    start_byte : Int64,
    end_byte : Int64,
    kind : LexTokenKind,
  ) : Bool
    SyntaxSourceLayout.new(revision).range_operator_token_at?(start_byte, end_byte, kind)
  end

  def self.validate_expression_shape_for_spec!(
    revision : SourceRevision,
    node : SyntaxNode,
    children : Array(SyntaxNode),
  ) : Nil
    input = SyntaxNodeShapeInput.new(revision, node, children, [] of SyntaxNode)
    SyntaxNodeExpressionValidator.new(revision, SyntaxSourceLayout.new(revision), [] of SyntaxNode)
      .validate!(input, SyntaxNodeShapeFacts.new(node))
  end
end

private def range_shape_parse(source : String, label : String = "source") : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-range-shape", "mem://common-range-shape/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def range_shape_index_source(expression : String = "bytes[lower...upper]") : String
  "private module RangeShapeProbe\n  def self.read(bytes : Bytes, start_byte : Int32, upper : Int32) : Bytes\n    #{expression}\n  end\nend\n"
end

private def range_shape_index_read(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxNode
  tree.nodes.find { |node| node.kind.call? && node.call_form.try(&.index_read?) == true }.not_nil!
end

private def range_shape_range(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxNode
  tree.nodes.find(&.kind.range_literal?).not_nil!
end

private def range_shape_span(revision : AdamasV2::SourceRevision, start_byte : Int64, end_byte : Int64) : AdamasV2::SourceSpan
  AdamasV2::SourceSpan.new(revision, start_byte, end_byte)
end

private def range_shape_number(
  revision : AdamasV2::SourceRevision,
  arena : AdamasV2::ArenaId,
  index : Int64,
  start_byte : Int64,
  end_byte : Int64,
  spelling : String,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    AdamasV2::NodeRef.new(arena, index),
    AdamasV2::SyntaxNodeKind::NumberLiteral,
    range_shape_span(revision, start_byte, end_byte),
    nil,
    spelling,
    [] of AdamasV2::NodeRef,
    integer_literal: AdamasV2::IntegerLiteralPayload.new(
      spelling,
      spelling.to_i64,
      AdamasV2::IntegerLiteralKind::Decimal
    )
  )
end

private def range_shape_parse_or_forgery(
  source : String,
  upper_kind : AdamasV2::SyntaxNodeKind,
  upper_start : Int64,
) : {AdamasV2::SourceRevision, AdamasV2::SyntaxNode, Array(AdamasV2::SyntaxNode)}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-range-forgery", "mem://common-range-forgery/#{upper_kind}", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "parse-or-range-forgery")
  lower = range_shape_number(revision, arena, 0_i64, 0_i64, 1_i64, "1")
  upper = AdamasV2::SyntaxNode.new(
    AdamasV2::NodeRef.new(arena, 1_i64),
    upper_kind,
    range_shape_span(revision, upper_start, source.bytesize.to_i64),
    nil,
    nil,
    [] of AdamasV2::NodeRef
  )
  range = AdamasV2::SyntaxNode.new(
    AdamasV2::NodeRef.new(arena, 2_i64),
    AdamasV2::SyntaxNodeKind::RangeLiteral,
    range_shape_span(revision, 0_i64, source.bytesize.to_i64),
    nil,
    "..",
    [lower.ref, upper.ref]
  )
  {revision, range, [lower, upper]}
end

private def range_shape_copy_node(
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

private def range_shape_expect_rejected_tree(
  tree : AdamasV2::SyntaxTree,
  replacements : Array(AdamasV2::SyntaxNode),
) : Nil
  nodes = tree.nodes
  replacements.each { |node| nodes[node.ref.index.to_i32] = node }
  expect_raises(ArgumentError) do
    AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
  end
end

private def range_shape_rebase_span(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan?,
) : AdamasV2::SourceSpan?
  return nil unless span

  AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte)
end

private def range_shape_rebase_tree(
  tree : AdamasV2::SyntaxTree,
  source : String,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, "common-range-shape-forgery")
  nodes = tree.nodes.map do |node|
    ref = AdamasV2::NodeRef.new(arena, node.ref.index)
    children = node.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
    block_parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(
        parameter.name,
        range_shape_rebase_span(revision, parameter.name_span).not_nil!
      )
    end
    AdamasV2::SyntaxNode.new(
      ref,
      node.kind,
      range_shape_rebase_span(revision, node.span).not_nil!,
      node.name,
      node.value,
      children,
      node.call_form,
      range_shape_rebase_span(revision, node.name_span),
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      range_shape_rebase_span(revision, node.end_span),
      node.integer_literal,
      block_parameters,
      range_shape_rebase_span(revision, node.header_span)
    )
  end
  root = AdamasV2::NodeRef.new(arena, tree.root.index)
  AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
end

private def range_shape_append_comment_assignment(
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

private def range_shape_clone_with_comment_assignment(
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
    range_shape_clone_with_comment_assignment(
      old_tree, child_ref, expressions_ref, arena, nodes, mapped_refs, source
    )
  end
  if old_ref == expressions_ref
    forged_assignment = range_shape_append_comment_assignment(old_tree.revision, arena, nodes, source)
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

private def range_shape_comment_assignment_forgery(
  tree : AdamasV2::SyntaxTree,
  source : String,
) : AdamasV2::SyntaxTree
  body = tree.nodes.find(&.kind.method_body?).not_nil!
  expressions_ref = body.children.first
  raise ArgumentError.new("expected multiple range-source statements") unless tree.resolve(expressions_ref).kind.expressions?

  arena = AdamasV2::ArenaId.create(tree.revision, "comment-assignment-common-range-forgery")
  nodes = [] of AdamasV2::SyntaxNode
  mapped_refs = Hash(Int32, AdamasV2::NodeRef).new
  root = range_shape_clone_with_comment_assignment(
    tree, tree.root, expressions_ref, arena, nodes, mapped_refs, source
  )
  AdamasV2::SyntaxTree.new(tree.revision, arena, root, nodes)
end

describe "source-authenticated common RangeLiteral shape" do
  it "admits parser-associated chains and grouped lower-precedence endpoints" do
    {
      {"1..2..3", "left-associated-chain"},
      {"1..(2..3)", "grouped-range-endpoint"},
      {"1..(flag ? 2 : 3)", "grouped-ternary-endpoint"},
    }.each do |source, label|
      parsed = range_shape_parse(source, label)
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{parsed.issue.try(&.message)}"
      tree = parsed.tree.not_nil!
      range = tree.nodes.select(&.kind.range_literal?).max_by(&.span.end_byte)
      range.should_not be_nil
      if source == "1..2..3"
        outer = range.not_nil!
        tree.resolve(outer.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::RangeLiteral)
        tree.resolve(outer.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      end
    end
  end

  it "rejects forged right-association and ungrouped low-precedence endpoints" do
    {
      {"1..2..3", AdamasV2::SyntaxNodeKind::RangeLiteral, 3_i64},
      {"1..x ? 2 : 3", AdamasV2::SyntaxNodeKind::Ternary, 3_i64},
      {"1..x = 3", AdamasV2::SyntaxNodeKind::Assign, 3_i64},
      {"1..x += 3", AdamasV2::SyntaxNodeKind::OpAssign, 3_i64},
    }.each do |source, upper_kind, upper_start|
      revision, range, children = range_shape_parse_or_forgery(source, upper_kind, upper_start)
      error = expect_raises(ArgumentError) do
        AdamasV2.validate_expression_shape_for_spec!(revision, range, children)
      end
      error.message.not_nil!.should contain("parse_or endpoints")
    end

    # The real parse keeps the range in the condition and the ternary outside it.
    parsed = range_shape_parse("1..x ? 2 : 3", "ternary-association-control")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    tree.resolve(tree.root).kind.should eq(AdamasV2::SyntaxNodeKind::Ternary)
    tree.nodes.count(&.kind.range_literal?).should eq(1)
  end

  it "authenticates delimiters only as exact code tokens, excluding literal and comment bytes" do
    code = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("range-token", "mem://range-token/code", "root"),
      "1..2".to_slice
    )
    AdamasV2.range_token_for_spec?(code, 1_i64, 3_i64, AdamasV2::LexTokenKind::InclusiveRangeDelimiter).should be_true
    AdamasV2.range_token_for_spec?(code, 1_i64, 3_i64, AdamasV2::LexTokenKind::ExclusiveRangeDelimiter).should be_false

    literal_source = "\"1..2\""
    literal = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("range-token", "mem://range-token/literal", "root"),
      literal_source.to_slice
    )
    AdamasV2.range_token_for_spec?(literal, 2_i64, 4_i64, AdamasV2::LexTokenKind::InclusiveRangeDelimiter).should be_false

    comment_source = "# ..\n1"
    comment = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("range-token", "mem://range-token/comment", "root"),
      comment_source.to_slice
    )
    AdamasV2.range_token_for_spec?(comment, 2_i64, 4_i64, AdamasV2::LexTokenKind::InclusiveRangeDelimiter).should be_false

    marker = "#" + "{"
    interpolated_source = "\".. " + marker + "1..2}" + "\""
    interpolated = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("range-token", "mem://range-token/interpolation", "root"),
      interpolated_source.to_slice
    )
    text_start = interpolated_source.index("..").not_nil!.to_i64
    code_start = interpolated_source.index("1..2").not_nil!.to_i64 + 1
    AdamasV2.range_token_for_spec?(interpolated, text_start, text_start + 2, AdamasV2::LexTokenKind::InclusiveRangeDelimiter).should be_false
    AdamasV2.range_token_for_spec?(interpolated, code_start, code_start + 2, AdamasV2::LexTokenKind::InclusiveRangeDelimiter).should be_true

    malformed_source = "\"unterminated 1..2"
    malformed = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("range-token", "mem://range-token/malformed", "root"),
      malformed_source.to_slice
    )
    malformed_start = malformed_source.index("..").not_nil!.to_i64
    AdamasV2.range_token_for_spec?(malformed, malformed_start, malformed_start + 2, AdamasV2::LexTokenKind::InclusiveRangeDelimiter).should be_false
  end

  it "rejects forged delimiters after symbol and ternary colons" do
    {":..", "consume(:..)", "flag ? :.."}.each_with_index do |source, index|
      revision = AdamasV2::SourceRevision.capture(
        AdamasV2::SourceUnitKey.new("range-colon-prefix-forgery", "mem://range-colon-prefix-forgery/#{index}", "root"),
        source.to_slice
      )
      operator_start = source.index("..").not_nil!.to_i64
      operator_end = operator_start + 2
      AdamasV2.range_token_for_spec?(
        revision,
        operator_start,
        operator_end,
        AdamasV2::LexTokenKind::InclusiveRangeDelimiter
      ).should be_false
      arena = AdamasV2::ArenaId.create(revision, "range-colon-prefix-forgery-#{index}")
      lower_ref = AdamasV2::NodeRef.new(arena, 0_i64)
      upper_ref = AdamasV2::NodeRef.new(arena, 1_i64)
      range_ref = AdamasV2::NodeRef.new(arena, 2_i64)
      lower = AdamasV2::SyntaxNode.new(
        lower_ref,
        AdamasV2::SyntaxNodeKind::Nop,
        range_shape_span(revision, operator_start, operator_start),
        nil,
        nil,
        [] of AdamasV2::NodeRef
      )
      upper = AdamasV2::SyntaxNode.new(
        upper_ref,
        AdamasV2::SyntaxNodeKind::Nop,
        range_shape_span(revision, operator_end, operator_end),
        nil,
        nil,
        [] of AdamasV2::NodeRef
      )
      forged_range = AdamasV2::SyntaxNode.new(
        range_ref,
        AdamasV2::SyntaxNodeKind::RangeLiteral,
        range_shape_span(revision, operator_start, operator_end),
        nil,
        "..",
        [lower_ref, upper_ref]
      )

      expect_raises(ArgumentError) do
        AdamasV2::SyntaxTree.new(revision, arena, range_ref, [lower, upper, forged_range])
      end
    end
  end

  it "keeps adjacent range openers valid after named-argument and ternary colons" do
    {
      {"consume(bounds:..upper)", "named-argument"},
      {"flag ? left : ..right", "ternary-arm"},
      {"flag ? false : ..2", "false-ternary-arm"},
    }.each do |source, label|
      parsed = range_shape_parse(source, "colon-#{label}")
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{parsed.issue.try(&.message)}"
      parsed.tree.not_nil!.nodes.count(&.kind.range_literal?).should eq(1)
      revision = parsed.tree.not_nil!.revision
      operator_start = source.index("..").not_nil!.to_i64
      AdamasV2.range_token_for_spec?(
        revision,
        operator_start,
        operator_start + 2,
        AdamasV2::LexTokenKind::InclusiveRangeDelimiter
      ).should be_true
    end
  end

  it "rejects unrelated metadata, forged endpoint names, and reordered children" do
    parsed = range_shape_parse("lower..upper", "metadata-guards")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    range = tree.nodes.find(&.kind.range_literal?).not_nil!
    endpoint = tree.resolve(range.children.last)

    unrelated = AdamasV2::SyntaxNode.new(
      range.ref, range.kind, range.span, "forged", range.value, range.children,
      range.call_form, range.name_span, range.path_is_absolute, range.is_struct,
      range.is_abstract, range.visibility, range.end_span, range.integer_literal,
      range.block_parameters, range.header_span
    )
    nodes = tree.nodes
    nodes[range.ref.index.to_i32] = unrelated
    expect_raises(ArgumentError) { AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes) }

    forged_endpoint = AdamasV2::SyntaxNode.new(
      endpoint.ref, endpoint.kind, endpoint.span, "other", endpoint.value, endpoint.children,
      endpoint.call_form, endpoint.name_span, endpoint.path_is_absolute, endpoint.is_struct,
      endpoint.is_abstract, endpoint.visibility, endpoint.end_span, endpoint.integer_literal,
      endpoint.block_parameters, endpoint.header_span
    )
    nodes = tree.nodes
    nodes[endpoint.ref.index.to_i32] = forged_endpoint
    expect_raises(ArgumentError) { AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes) }

    reordered = AdamasV2::SyntaxNode.new(
      range.ref, range.kind, range.span, range.name, range.value, range.children.reverse,
      range.call_form, range.name_span, range.path_is_absolute, range.is_struct,
      range.is_abstract, range.visibility, range.end_span, range.integer_literal,
      range.block_parameters, range.header_span
    )
    nodes = tree.nodes
    nodes[range.ref.index.to_i32] = reordered
    expect_raises(ArgumentError) { AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes) }
  end

  it "admits common ranges without the retired method-owner or endpoint-binding policy" do
    # These cases used to be refused solely because the range was outside a
    # receiver-method/index owner corridor or lacked an owner-specific binding.
    {"1..2", "consume(1..2)", "result = 1..2"}.each_with_index do |source, index|
      parsed = range_shape_parse(source, "owner-policy-retired-#{index}")
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      parsed.tree.not_nil!.nodes.count(&.kind.range_literal?).should eq(1)
    end
  end

  it "rejects forged call form, wrong index operand slot, and malformed ancestors" do
    tree = range_shape_parse(range_shape_index_source, "call-shape-guards").tree.not_nil!
    read = range_shape_index_read(tree)
    method_body = tree.nodes.find(&.kind.method_body?).not_nil!

    range_shape_expect_rejected_tree(
      tree,
      [range_shape_copy_node(read, name: "[]?", call_form: AdamasV2::CallForm::IndexReadSafe)]
    )
    range_shape_expect_rejected_tree(
      tree,
      [range_shape_copy_node(read, call_form: AdamasV2::CallForm::ReceiverParenthesized)]
    )
    range_shape_expect_rejected_tree(tree, [range_shape_copy_node(read, children: read.children.reverse)])

    # This remains a generic MethodBody shape check, independent of any range owner policy.
    malformed = range_shape_copy_node(method_body, kind: AdamasV2::SyntaxNodeKind::Expressions)
    range_shape_expect_rejected_tree(tree, [malformed])
  end

  it "rejects forged receiver and endpoint names" do
    tree = range_shape_parse(range_shape_index_source, "name-guards").tree.not_nil!
    read = range_shape_index_read(tree)
    receiver = tree.resolve(read.children.first)
    range = tree.resolve(read.children.last)
    lower = tree.resolve(range.children.first)
    upper = tree.resolve(range.children.last)

    range_shape_expect_rejected_tree(tree, [range_shape_copy_node(receiver, name: "other_bytes")])
    range_shape_expect_rejected_tree(tree, [range_shape_copy_node(lower, name: "upper")])
    range_shape_expect_rejected_tree(tree, [range_shape_copy_node(upper, name: "lower")])
  end

  it "rejects forged variable names inside arithmetic endpoints and prior assignments" do
    arithmetic_source = range_shape_index_source("bytes[start_byte + 1...upper - 1]")
    arithmetic_tree = range_shape_parse(arithmetic_source, "arithmetic-name-guards").tree.not_nil!
    arithmetic_range = range_shape_range(arithmetic_tree)
    lower = arithmetic_tree.resolve(arithmetic_range.children.first)
    upper = arithmetic_tree.resolve(arithmetic_range.children.last)
    lower_variable = arithmetic_tree.resolve(lower.children.first)
    upper_variable = arithmetic_tree.resolve(upper.children.first)
    lower_variable.name.should eq("start_byte")
    upper_variable.name.should eq("upper")
    range_shape_expect_rejected_tree(arithmetic_tree, [range_shape_copy_node(lower_variable, name: "upper")])
    range_shape_expect_rejected_tree(arithmetic_tree, [range_shape_copy_node(upper_variable, name: "start_byte")])

    assignment_source = "private module RangeShapeProbe\n  def self.read(bytes : Bytes, start_byte : Int32, upper : Int32) : Bytes\n    prefix = start_byte\n    bytes[start_byte...upper]\n  end\nend\n"
    assignment_tree = range_shape_parse(assignment_source, "prior-assignment-name-guard").tree.not_nil!
    assignment = assignment_tree.nodes.find(&.kind.assign?).not_nil!
    target = assignment_tree.resolve(assignment.children.first)
    target.name.should eq("prefix")
    range_shape_expect_rejected_tree(assignment_tree, [range_shape_copy_node(target, name: "start_byte")])
  end

  it "rejects narrowed endpoints, reversed children, and source-stale spans" do
    tree = range_shape_parse(range_shape_index_source, "span-and-order-guards").tree.not_nil!
    range = range_shape_range(tree)
    lower = tree.resolve(range.children.first)
    narrowed = AdamasV2::SourceSpan.new(tree.revision, lower.span.start_byte + 1, lower.span.end_byte)
    range_shape_expect_rejected_tree(tree, [range_shape_copy_node(lower, span: narrowed)])
    range_shape_expect_rejected_tree(tree, [range_shape_copy_node(range, children: range.children.reverse)])

    foreign_revision = AdamasV2::SourceRevision.capture(tree.revision.unit, tree.revision.bytes)
    foreign_span = AdamasV2::SourceSpan.new(foreign_revision, range.span.start_byte, range.span.end_byte)
    range_shape_expect_rejected_tree(tree, [range_shape_copy_node(range, span: foreign_span)])
    expect_raises(ArgumentError) do
      AdamasV2::SourceSpan.new(tree.revision, 0_i64, tree.revision.byte_size + 1)
    end
  end

  it "requires payload-free Nops at exact beginless and endless range anchors" do
    {
      {"consume(..upper)", 0},
      {"consume(lower..)", 1},
    }.each_with_index do |(source, child_index), index|
      tree = range_shape_parse(source, "nop-anchor-guards-#{index}").tree.not_nil!
      range = range_shape_range(tree)
      missing_endpoint = tree.resolve(range.children[child_index])
      missing_endpoint.kind.should eq(AdamasV2::SyntaxNodeKind::Nop)

      range_shape_expect_rejected_tree(tree, [range_shape_copy_node(missing_endpoint, name: "forged")])
      wrong_anchor = AdamasV2::SourceSpan.new(
        tree.revision,
        missing_endpoint.span.start_byte + 1,
        missing_endpoint.span.end_byte + 1
      )
      range_shape_expect_rejected_tree(tree, [range_shape_copy_node(missing_endpoint, span: wrong_anchor)])
    end
  end

  it "rejects a forged intermediate assignment inside a genuine comment" do
    source = "private module RangeShapeProbe\n  def self.read(bytes : Bytes, start_byte : Int32, upper : Int32) : Bytes\n    lower = start_byte + 1\n    # lower = 0\n    bytes[lower...upper]\n  end\nend\n"
    parsed = range_shape_parse(source, "comment-assignment-forgery")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    body = tree.nodes.find(&.kind.method_body?).not_nil!
    statements = tree.resolve(body.children.first)
    statements.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    statements.children.size.should eq(2)
    range = tree.resolve(range_shape_index_read(tree).children.last)
    range.children.map { |ref| tree.resolve(ref).name }.should eq(["lower", "upper"])

    error = expect_raises(ArgumentError) do
      range_shape_comment_assignment_forgery(tree, source)
    end
    error.message.not_nil!.should eq("Expressions nodes require multiple source-separated children and no payload")
  end

  it "preserves generic comment, semicolon, assignment, and method-signature boundaries" do
    comment_source = "private module RangeShapeProbe\r\n  def self.read(bytes : Bytes, start_byte : Int32, upper : Int32) : Bytes\r\n    lower = start_byte\r\n    # complete separator\r\n    bytes[lower...upper]\r\n  end\r\nend\r\n"
    comment_result = range_shape_parse(comment_source, "comment-statement-boundary")
    comment_result.status.should eq(AdamasV2::ParseStatus::Complete), comment_result.issue.try(&.message)
    comment_result.tree.not_nil!.nodes.count(&.kind.range_literal?).should eq(1)

    semicolon_source = "private module RangeShapeProbe\n  def self.read(bytes : Bytes, start_byte : Int32, upper : Int32) : Bytes\n    lower = start_byte; bytes[lower...upper]\n  end\nend\n"
    semicolon_result = range_shape_parse(semicolon_source, "semicolon-statement-boundary")
    semicolon_result.status.should eq(AdamasV2::ParseStatus::Complete), semicolon_result.issue.try(&.message)
    semicolon_result.tree.not_nil!.nodes.count(&.kind.range_literal?).should eq(1)

    assignment_source = "private module RangeShapeProbe\n  def self.read(bytes : Bytes, start_byte : Int32, upper : Int32) : Bytes\n    lower = start_byte\n    bytes[lower...upper]\n  end\nend\n"
    assignment_tree = range_shape_parse(assignment_source, "assignment-separator-boundary").tree.not_nil!
    assignment_marker = "start_byte\n    bytes["
    assignment_gap = assignment_source.index(assignment_marker).not_nil! + "start_byte".bytesize
    assignment_forged = assignment_source.byte_slice(0, assignment_gap) + " " +
                        assignment_source.byte_slice(assignment_gap + 1, assignment_source.bytesize - assignment_gap - 1)
    assignment_forged.bytesize.should eq(assignment_source.bytesize)
    range_shape_parse(assignment_forged, "assignment-whitespace-only-gap").status
      .should_not eq(AdamasV2::ParseStatus::Complete)
    expect_raises(ArgumentError) { range_shape_rebase_tree(assignment_tree, assignment_forged) }

    signature_source = range_shape_index_source
    signature_tree = range_shape_parse(signature_source, "signature-separator-boundary").tree.not_nil!
    signature_marker = ") : Bytes\n    bytes["
    signature_gap = signature_source.index(signature_marker).not_nil! + ") : Bytes".bytesize
    signature_forged = signature_source.byte_slice(0, signature_gap) + " " +
                       signature_source.byte_slice(signature_gap + 1, signature_source.bytesize - signature_gap - 1)
    signature_forged.bytesize.should eq(signature_source.bytesize)
    range_shape_parse(signature_forged, "signature-whitespace-only-gap").status
      .should_not eq(AdamasV2::ParseStatus::Complete)
    expect_raises(ArgumentError) { range_shape_rebase_tree(signature_tree, signature_forged) }
  end

  it "requires a complete source separator between method signatures and bodies" do
    source = "private module RangeShapeProbe\n  def empty\n  end\nend\n"
    parsed = range_shape_parse(source, "empty-method-separator")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    tree.nodes.count(&.kind.range_literal?).should eq(0)
    tree.nodes.find(&.kind.method_body?).not_nil!.children.should be_empty

    marker = "def empty\n"
    gap = source.index(marker).not_nil! + "def empty".bytesize
    forged = source.byte_slice(0, gap) + " " + source.byte_slice(gap + 1, source.bytesize - gap - 1)
    forged.bytesize.should eq(source.bytesize)
    range_shape_parse(forged, "empty-method-whitespace-only-separator").status
      .should_not eq(AdamasV2::ParseStatus::Complete)
    expect_raises(ArgumentError) { range_shape_rebase_tree(tree, forged) }

    semicolon_source = "private module RangeShapeProbe\n  def semicolon; 1\n  end\nend\n"
    semicolon_result = range_shape_parse(semicolon_source, "semicolon-method-separator")
    semicolon_result.status.should eq(AdamasV2::ParseStatus::Complete), semicolon_result.issue.try(&.message)
    semicolon_result.tree.not_nil!.nodes.count(&.kind.range_literal?).should eq(0)
  end

  it "rejects delimiter-byte and endpoint-gap forgeries" do
    source = range_shape_index_source
    tree = range_shape_parse(source, "delimiter-gap-guards").tree.not_nil!
    marker = "lower...upper"
    source_start = source.index(marker).not_nil!
    operator_start = source_start + "lower".bytesize

    {".. ", ". .", ".# "}.each_with_index do |replacement, index|
      forged = source.byte_slice(0, operator_start) + replacement +
               source.byte_slice(operator_start + 3, source.bytesize - operator_start - 3)
      forged.bytesize.should eq(source.bytesize)
      expect_raises(ArgumentError) { range_shape_rebase_tree(tree, forged) }
    end
  end

  it "keeps RangeLiteral out of parse_and operands while admitting local index and assignment slots" do
    parsed = range_shape_parse("items[lower...upper] = start..finish", "index-write-and-assignment")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    tree.nodes.count(&.kind.range_literal?).should eq(2)
    tree.nodes.any? { |node| node.kind.call? && node.call_form.try(&.index_write?) == true }.should be_true

    and_source = "1..2 && 3"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("range-and-forgery", "mem://range-and-forgery", "root"),
      and_source.to_slice
    )
    arena = AdamasV2::ArenaId.create(revision, "range-and-forgery")
    lower = range_shape_number(revision, arena, 0_i64, 0_i64, 1_i64, "1")
    upper = range_shape_number(revision, arena, 1_i64, 3_i64, 4_i64, "2")
    range = AdamasV2::SyntaxNode.new(
      AdamasV2::NodeRef.new(arena, 2_i64), AdamasV2::SyntaxNodeKind::RangeLiteral,
      range_shape_span(revision, 0_i64, 4_i64), nil, "..", [lower.ref, upper.ref]
    )
    rhs = range_shape_number(revision, arena, 3_i64, 8_i64, 9_i64, "3")
    and_node = AdamasV2::SyntaxNode.new(
      AdamasV2::NodeRef.new(arena, 4_i64), AdamasV2::SyntaxNodeKind::And,
      range_shape_span(revision, 0_i64, 9_i64), nil, nil, [range.ref, rhs.ref]
    )
    expect_raises(ArgumentError) do
      AdamasV2.validate_expression_shape_for_spec!(revision, and_node, [range, rhs])
    end

    or_source = "1..2 || 3"
    or_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("range-or-forgery", "mem://range-or-forgery", "root"),
      or_source.to_slice
    )
    or_arena = AdamasV2::ArenaId.create(or_revision, "range-or-forgery")
    or_lower = range_shape_number(or_revision, or_arena, 0_i64, 0_i64, 1_i64, "1")
    or_upper = range_shape_number(or_revision, or_arena, 1_i64, 3_i64, 4_i64, "2")
    or_range = AdamasV2::SyntaxNode.new(
      AdamasV2::NodeRef.new(or_arena, 2_i64), AdamasV2::SyntaxNodeKind::RangeLiteral,
      range_shape_span(or_revision, 0_i64, 4_i64), nil, "..", [or_lower.ref, or_upper.ref]
    )
    or_rhs = range_shape_number(or_revision, or_arena, 3_i64, 8_i64, 9_i64, "3")
    or_node = AdamasV2::SyntaxNode.new(
      AdamasV2::NodeRef.new(or_arena, 4_i64), AdamasV2::SyntaxNodeKind::Or,
      range_shape_span(or_revision, 0_i64, 9_i64), nil, nil, [or_range.ref, or_rhs.ref]
    )
    expect_raises(ArgumentError) do
      AdamasV2.validate_expression_shape_for_spec!(or_revision, or_node, [or_range, or_rhs])
    end
  end
end
