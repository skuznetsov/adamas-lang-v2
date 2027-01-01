require "../spec_helper"

private def wrapping_add_wire_tree(
  *,
  source : String = "left &+ right",
  name : String = "&+",
  name_start : Int64? = nil,
  name_end : Int64? = nil,
  include_name_span : Bool = true,
  right_start : Int64? = nil,
  name_span_revision : AdamasV2::SourceRevision? = nil,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("wrapping-add-wire", "mem://wrapping-add/wire", "root"),
    source.to_slice,
  )
  operator_start = source.index("&+").not_nil!.to_i64
  operator_end = operator_start + 2_i64
  right_start = right_start || source.index("right").not_nil!.to_i64
  left_end = source.index("left").not_nil!.to_i64 + 4_i64
  arena = AdamasV2::ArenaId.create(revision, "wrapping-add-wire")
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
      nil,
      [left_ref, right_ref],
      AdamasV2::CallForm::Operator,
      include_name_span ? AdamasV2::SourceSpan.new(
        name_span_revision || revision,
        name_start || operator_start,
        name_end || operator_end,
      ) : nil,
    ),
  ]
  AdamasV2::SyntaxTree.new(revision, arena, root_ref, nodes)
end

private def wrapping_add_receiver_wire_tree : AdamasV2::SyntaxTree
  source = "left.&+(right)"
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("wrapping-add-receiver-wire", "mem://wrapping-add/receiver", "root"),
    source.to_slice,
  )
  arena = AdamasV2::ArenaId.create(revision, "wrapping-add-receiver-wire")
  left_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  right_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  root_ref = AdamasV2::NodeRef.new(arena, 2_i64)
  nodes = [
    AdamasV2::SyntaxNode.new(left_ref, AdamasV2::SyntaxNodeKind::Var, AdamasV2::SourceSpan.new(revision, 0_i64, 4_i64), "left", nil, [] of AdamasV2::NodeRef),
    AdamasV2::SyntaxNode.new(right_ref, AdamasV2::SyntaxNodeKind::Var, AdamasV2::SourceSpan.new(revision, 8_i64, 13_i64), "right", nil, [] of AdamasV2::NodeRef),
    AdamasV2::SyntaxNode.new(
      root_ref,
      AdamasV2::SyntaxNodeKind::Call,
      AdamasV2::SourceSpan.new(revision, 0_i64, source.bytesize.to_i64),
      "&+",
      nil,
      [left_ref, right_ref],
      AdamasV2::CallForm::ReceiverParenthesized,
      AdamasV2::SourceSpan.new(revision, 5_i64, 7_i64),
    ),
  ]
  AdamasV2::SyntaxTree.new(revision, arena, root_ref, nodes)
end

private def wrapping_add_direct_wire_tree : AdamasV2::SyntaxTree
  source = "&+(left, right)"
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("wrapping-add-direct-wire", "mem://wrapping-add/direct", "root"),
    source.to_slice,
  )
  arena = AdamasV2::ArenaId.create(revision, "wrapping-add-direct-wire")
  left_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  right_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  root_ref = AdamasV2::NodeRef.new(arena, 2_i64)
  nodes = [
    AdamasV2::SyntaxNode.new(left_ref, AdamasV2::SyntaxNodeKind::Var, AdamasV2::SourceSpan.new(revision, 3_i64, 7_i64), "left", nil, [] of AdamasV2::NodeRef),
    AdamasV2::SyntaxNode.new(right_ref, AdamasV2::SyntaxNodeKind::Var, AdamasV2::SourceSpan.new(revision, 9_i64, 14_i64), "right", nil, [] of AdamasV2::NodeRef),
    AdamasV2::SyntaxNode.new(
      root_ref,
      AdamasV2::SyntaxNodeKind::Call,
      AdamasV2::SourceSpan.new(revision, 0_i64, source.bytesize.to_i64),
      "&+",
      nil,
      [left_ref, right_ref],
      AdamasV2::CallForm::ParenthesizedDirect,
      AdamasV2::SourceSpan.new(revision, 0_i64, 2_i64),
    ),
  ]
  AdamasV2::SyntaxTree.new(revision, arena, root_ref, nodes)
end

private def wrapping_add_unary_wire_tree : AdamasV2::SyntaxTree
  source = "&+left"
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("wrapping-add-unary-wire", "mem://wrapping-add/unary", "root"),
    source.to_slice,
  )
  arena = AdamasV2::ArenaId.create(revision, "wrapping-add-unary-wire")
  operand_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  root_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  nodes = [
    AdamasV2::SyntaxNode.new(operand_ref, AdamasV2::SyntaxNodeKind::Var, AdamasV2::SourceSpan.new(revision, 2_i64, 6_i64), "left", nil, [] of AdamasV2::NodeRef),
    AdamasV2::SyntaxNode.new(
      root_ref,
      AdamasV2::SyntaxNodeKind::Call,
      AdamasV2::SourceSpan.new(revision, 0_i64, 6_i64),
      "&+",
      nil,
      [operand_ref],
      AdamasV2::CallForm::Operator,
      AdamasV2::SourceSpan.new(revision, 0_i64, 2_i64),
    ),
  ]
  AdamasV2::SyntaxTree.new(revision, arena, root_ref, nodes)
end

describe "source-authenticated wrapping-add syntax tree" do
  it "accepts only a binary operator call with an exact same-revision name span" do
    tree = wrapping_add_wire_tree
    root = tree.resolve(tree.root)
    root.name.should eq("&+")
    root.call_form.should eq(AdamasV2::CallForm::Operator)
    root.name_span.not_nil!.start_byte.should eq(5_i64)
    root.name_span.not_nil!.end_byte.should eq(7_i64)

    expect_raises(ArgumentError) { wrapping_add_wire_tree(include_name_span: false) }
    expect_raises(ArgumentError) { wrapping_add_wire_tree(name: "+") }
    expect_raises(ArgumentError) { wrapping_add_wire_tree(name_end: 6_i64) }

    foreign_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("wrapping-add-foreign", "mem://wrapping-add/foreign", "root"),
      "left &+ right".to_slice,
    )
    expect_raises(ArgumentError) { wrapping_add_wire_tree(name_span_revision: foreign_revision) }
  end

  it "rejects forged operator substrings inside &&+ and compound assignment" do
    and_plus = "left &&+right"
    second_amp = and_plus.index("&+").not_nil!.to_i64
    right = and_plus.index("right").not_nil!.to_i64
    expect_raises(ArgumentError) do
      wrapping_add_wire_tree(source: and_plus, name_start: second_amp, name_end: second_amp + 2, right_start: right)
    end

    compound = "left &+=right"
    operator = compound.index("&+").not_nil!.to_i64
    compound_right = compound.index("right").not_nil!.to_i64
    expect_raises(ArgumentError) do
      wrapping_add_wire_tree(source: compound, name_start: operator, name_end: operator + 2, right_start: compound_right)
    end
  end

  it "admits a receiver call, but no direct or unary form, next to the binary addition rule" do
    tree = wrapping_add_receiver_wire_tree
    tree.resolve(tree.root).call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    expect_raises(ArgumentError) { wrapping_add_direct_wire_tree }
    expect_raises(ArgumentError) { wrapping_add_unary_wire_tree }
  end
end
