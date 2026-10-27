require "../spec_helper"

private def floor_division_wire_tree(
  *,
  source : String = "left // right",
  name : String = "//",
  name_start : Int64? = nil,
  name_end : Int64? = nil,
  include_name_span : Bool = true,
  right_start : Int64? = nil,
  child_order : Array(Int32) = [0, 1],
  value : String? = nil,
  with_integer_literal : Bool = false,
  with_header_span : Bool = false,
  with_block_parameter : Bool = false,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("floor-division-wire", "mem://floor-division/wire", "root"),
    source.to_slice,
  )
  token_start = source.index("//").not_nil!.to_i64
  token_end = token_start + 2_i64
  right_start = right_start || source.index("right").not_nil!.to_i64
  left_end = source.index("left").not_nil!.to_i64 + 4_i64
  arena = AdamasV2::ArenaId.create(revision, "floor-division-wire")
  left_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  right_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  root_ref = AdamasV2::NodeRef.new(arena, 2_i64)
  nodes = [
    AdamasV2::SyntaxNode.new(
      left_ref,
      AdamasV2::SyntaxNodeKind::Var,
      AdamasV2::SourceSpan.new(revision, 0_i64, left_end),
      "left",
      nil,
      [] of AdamasV2::NodeRef,
    ),
    AdamasV2::SyntaxNode.new(
      right_ref,
      AdamasV2::SyntaxNodeKind::Var,
      AdamasV2::SourceSpan.new(revision, right_start, source.bytesize.to_i64),
      "right",
      nil,
      [] of AdamasV2::NodeRef,
    ),
    AdamasV2::SyntaxNode.new(
      root_ref,
      AdamasV2::SyntaxNodeKind::Call,
      AdamasV2::SourceSpan.new(revision, 0_i64, source.bytesize.to_i64),
      name,
      value,
      child_order.map { |index| index == 0 ? left_ref : right_ref },
      AdamasV2::CallForm::Operator,
      include_name_span ? AdamasV2::SourceSpan.new(revision, name_start || token_start, name_end || token_end) : nil,
      integer_literal: with_integer_literal ? AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal) : nil,
      block_parameters: with_block_parameter ? [AdamasV2::BlockParameterMetadata.new("item", AdamasV2::SourceSpan.new(revision, 0_i64, left_end))] : [] of AdamasV2::BlockParameterMetadata,
      header_span: with_header_span ? AdamasV2::SourceSpan.new(revision, 0_i64, left_end) : nil,
    ),
  ]
  AdamasV2::SyntaxTree.new(revision, arena, root_ref, nodes)
end

describe "source-authenticated floor-division syntax tree" do
  it "accepts a binary Call whose mandatory name span owns the exact // token" do
    tree = floor_division_wire_tree
    tree.node_count.should eq(3_i64)
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    root.name.should eq("//")
    root.call_form.should eq(AdamasV2::CallForm::Operator)
    root.name_span.not_nil!.start_byte.should eq(5_i64)
    root.name_span.not_nil!.end_byte.should eq(7_i64)
  end

  it "rejects an inexact operator name span" do
    expect_raises(ArgumentError) do
      floor_division_wire_tree(name_start: 4_i64, name_end: 6_i64)
    end
  end

  it "requires a present exact two-byte operator name span" do
    expect_raises(ArgumentError) { floor_division_wire_tree(include_name_span: false) }
    expect_raises(ArgumentError) { floor_division_wire_tree(name_end: 6_i64) }
    expect_raises(ArgumentError) { floor_division_wire_tree(name_end: 8_i64) }
  end

  it "requires a same-line gap before // and accepts continuation trivia after it" do
    comment_gap = "left # note\n// right"
    comment_token = comment_gap.index("//").not_nil!.to_i64
    comment_right = comment_gap.index("right").not_nil!.to_i64
    expect_raises(ArgumentError) do
      floor_division_wire_tree(source: comment_gap, name_start: comment_token, right_start: comment_right)
    end

    newline_gap = "left //\nright"
    newline_token = newline_gap.index("//").not_nil!.to_i64
    newline_right = newline_gap.index("right").not_nil!.to_i64
    tree = floor_division_wire_tree(source: newline_gap, name_start: newline_token, right_start: newline_right)
    root = tree.resolve(tree.root)
    root.name.should eq("//")
    root.call_form.should eq(AdamasV2::CallForm::Operator)
    root.name_span.not_nil!.start_byte.should eq(newline_token)
    root.name_span.not_nil!.end_byte.should eq(newline_token + 2)
    root.span.end_byte.should eq(newline_gap.bytesize.to_i64)
    right = tree.resolve(root.children.last)
    right.span.start_byte.should eq(newline_right)
    right.span.end_byte.should eq(newline_gap.bytesize.to_i64)
  end

  it "rejects slash and assignment continuations outside the exact // token" do
    slash_source = "left ///right"
    slash_token = slash_source.index("//").not_nil!.to_i64
    expect_raises(ArgumentError) do
      floor_division_wire_tree(source: slash_source, name_start: slash_token, right_start: slash_token + 2)
    end

    assign_source = "left //=right"
    assign_token = assign_source.index("//").not_nil!.to_i64
    expect_raises(ArgumentError) do
      floor_division_wire_tree(source: assign_source, name_start: assign_token, right_start: assign_token + 2)
    end
  end

  it "rejects reversed operands before publishing the arena" do
    error = expect_raises(ArgumentError) do
      floor_division_wire_tree(child_order: [1, 0])
    end
    error.message.not_nil!.should contain("syntax child spans must be ordered")
  end

  it "rejects unrelated Call payload metadata" do
    error = expect_raises(ArgumentError) do
      floor_division_wire_tree(value: "forged")
    end
    error.message.not_nil!.should contain("Call nodes require a name, form, and exact name span")
  end

  it "rejects integer, header, and block-parameter metadata" do
    expect_raises(ArgumentError) { floor_division_wire_tree(with_integer_literal: true) }
    expect_raises(ArgumentError) { floor_division_wire_tree(with_header_span: true) }
    expect_raises(ArgumentError) { floor_division_wire_tree(with_block_parameter: true) }
  end
end
