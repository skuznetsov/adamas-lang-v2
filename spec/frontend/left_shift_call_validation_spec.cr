require "../spec_helper"

private def left_shift_validation_parse(source_text : String) : AdamasV2::ParseResult
  wrapped_source = "class LeftShiftValidationProbe\n  def check(left, right)\n    #{source_text}\n  end\nend\n"
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("left-shift-validation-parser", "mem://left-shift-call/validation-parser", "root"),
    wrapped_source.to_slice,
  )
  AdamasV2::Parser.new(revision).parse
end

private def left_shift_validation_tree(
  *,
  source : String = "left << right",
  name : String? = "<<",
  form : AdamasV2::CallForm? = AdamasV2::CallForm::Operator,
  name_start : Int64? = nil,
  name_end : Int64? = nil,
  include_name_span : Bool = true,
  child_order : Array(Int32) = [0, 1],
  envelope_start : Int64 = 0_i64,
  envelope_end : Int64? = nil,
  extra_value : String? = nil,
  extra_header : Bool = false,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("left-shift-validation", "mem://left-shift-call/validation", "root"),
    source.to_slice,
  )
  token_start = source.index("<<").not_nil!.to_i64
  token_end = token_start + 2_i64
  left_start = source.index("left").not_nil!.to_i64
  left_end = left_start + 4_i64
  right_start = source.index("right").not_nil!.to_i64
  right_end = right_start + 5_i64
  arena = AdamasV2::ArenaId.create(revision, "left-shift-validation")
  left_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  right_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  call_ref = AdamasV2::NodeRef.new(arena, 2_i64)
  refs = child_order.map { |index| index == 0 ? left_ref : right_ref }
  nodes = [
    AdamasV2::SyntaxNode.new(left_ref, AdamasV2::SyntaxNodeKind::Var, AdamasV2::SourceSpan.new(revision, left_start, left_end), "left", nil, [] of AdamasV2::NodeRef),
    AdamasV2::SyntaxNode.new(right_ref, AdamasV2::SyntaxNodeKind::Var, AdamasV2::SourceSpan.new(revision, right_start, right_end), "right", nil, [] of AdamasV2::NodeRef),
    AdamasV2::SyntaxNode.new(
      call_ref,
      AdamasV2::SyntaxNodeKind::Call,
      AdamasV2::SourceSpan.new(revision, envelope_start, envelope_end || right_end),
      name,
      extra_value,
      refs,
      form,
      include_name_span ? AdamasV2::SourceSpan.new(revision, name_start || token_start, name_end || token_end) : nil,
      header_span: extra_header ? AdamasV2::SourceSpan.new(revision, left_start, left_end) : nil,
    ),
  ]
  AdamasV2::SyntaxTree.new(revision, arena, call_ref, nodes)
end

private def left_shift_forged_implicit_call_tree : AdamasV2::SyntaxTree
  source = "<<"
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("left-shift-fallback", "mem://left-shift-call/fallback", "root"),
    source.to_slice,
  )
  arena = AdamasV2::ArenaId.create(revision, "left-shift-fallback")
  call_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  call = AdamasV2::SyntaxNode.new(
    call_ref,
    AdamasV2::SyntaxNodeKind::Call,
    AdamasV2::SourceSpan.new(revision, 0_i64, 2_i64),
    "<<",
    nil,
    ([] of AdamasV2::NodeRef),
    AdamasV2::CallForm::Implicit,
    AdamasV2::SourceSpan.new(revision, 0_i64, 2_i64),
  )
  AdamasV2::SyntaxTree.new(revision, arena, call_ref, [call])
end

private def left_shift_rebuild_with_call_identity(
  result : AdamasV2::ParseResult,
  *,
  name : String,
  erase_name_span : Bool = false,
  replace_form : Bool = false,
  call_form : AdamasV2::CallForm? = nil,
  replace_kind : Bool = false,
  kind : AdamasV2::SyntaxNodeKind? = nil,
) : AdamasV2::SyntaxTree
  tree = result.tree.not_nil!
  call = tree.nodes.find { |node| node.kind.call? && node.name == "<<" }.not_nil!
  changed = AdamasV2::SyntaxNode.new(
    call.ref,
    replace_kind ? kind.not_nil! : call.kind,
    call.span,
    name,
    call.value,
    call.children,
    replace_form ? call_form : call.call_form,
    erase_name_span ? nil : call.name_span,
    call.path_is_absolute,
    call.is_struct,
    call.is_abstract,
    call.visibility,
    call.end_span,
    call.integer_literal,
    call.block_parameters,
    call.header_span,
  )
  nodes = tree.nodes.map { |node| node.ref == call.ref ? changed : node }
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

describe "source-authenticated left-shift Call shape" do
  it "accepts exactly two ordered operands and a mandatory two-byte source name span" do
    tree = left_shift_validation_tree
    tree.node_count.should eq(3_i64)
    call = tree.resolve(tree.root)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.call_form.should eq(AdamasV2::CallForm::Operator)
    call.name.should eq("<<")
    call.name_span.not_nil!.start_byte.should eq(5_i64)
    call.name_span.not_nil!.end_byte.should eq(7_i64)
  end

  it "rejects erased, shifted, shortened, extended, or changed operator identity" do
    expect_raises(ArgumentError) { left_shift_validation_tree(include_name_span: false) }
    expect_raises(ArgumentError) { left_shift_validation_tree(name_start: 4_i64) }
    expect_raises(ArgumentError) { left_shift_validation_tree(name_end: 6_i64) }
    expect_raises(ArgumentError) { left_shift_validation_tree(name_end: 8_i64) }
    expect_raises(ArgumentError) { left_shift_validation_tree(name: "+") }
    expect_raises(ArgumentError) { left_shift_validation_tree(form: AdamasV2::CallForm::Implicit) }
  end

  it "rejects swapped operands, an incomplete envelope, and unrelated payload" do
    expect_raises(ArgumentError) { left_shift_validation_tree(child_order: [1, 0]) }
    expect_raises(ArgumentError) { left_shift_validation_tree(envelope_end: 11_i64) }
    expect_raises(ArgumentError) { left_shift_validation_tree(extra_value: "forged") }
    expect_raises(ArgumentError) { left_shift_validation_tree(extra_header: true) }
  end

  it "rejects comments or line breaks before the shift operator" do
    ["left # note\n<< right", "left\n<< right"].each do |source|
      expect_raises(ArgumentError) do
        left_shift_validation_tree(
          source: source,
          name_start: source.index("<<").not_nil!.to_i64,
          envelope_end: source.index("right").not_nil!.to_i64 + 5_i64,
        )
      end
    end
  end

  it "authenticates comments and line breaks after the shift operator" do
    ["left << # note\nright", "left <<\nright"].each do |source|
      tree = left_shift_validation_tree(
        source: source,
        name_start: source.index("<<").not_nil!.to_i64,
        envelope_end: source.index("right").not_nil!.to_i64 + 5_i64,
      )
      call = tree.resolve(tree.root)
      call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      call.call_form.should eq(AdamasV2::CallForm::Operator)
      call.name.should eq("<<")
      call.name_span.not_nil!.start_byte.should eq(source.index("<<").not_nil!.to_i64)
      call.name_span.not_nil!.end_byte.should eq(source.index("<<").not_nil!.to_i64 + 2_i64)
      String.new(tree.revision.bytes[call.span.start_byte.to_i...call.span.end_byte.to_i]).should eq(source)
      left = tree.resolve(call.children[0])
      right = tree.resolve(call.children[1])
      left.name.should eq("left")
      right.name.should eq("right")
      left.span.end_byte.should eq(4_i64)
      right.span.start_byte.should eq(source.index("right").not_nil!.to_i64)
      right.span.end_byte.should eq(source.index("right").not_nil!.to_i64 + 5_i64)
    end
  end

  it "rejects erased or changed tags when source still exposes the binary operator corridor" do
    # This needs a validator hook that discovers the physical `<<` corridor
    # before trusting the mutable Call name/form/name_span fields.
    expect_raises(ArgumentError) { left_shift_validation_tree(name: "+", include_name_span: false) }
  end

  it "does not let a source-spelled shift fall through to implicit-call validation" do
    expect_raises(ArgumentError) { left_shift_forged_implicit_call_tree }
  end

  it "rejects identity erasure on an authentic parser-produced operator Call" do
    parsed = left_shift_validation_parse("left << right")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    expect_raises(ArgumentError) do
      left_shift_rebuild_with_call_identity(parsed, name: "+")
    end
    expect_raises(ArgumentError) do
      left_shift_rebuild_with_call_identity(parsed, name: "<<", erase_name_span: true)
    end
    expect_raises(ArgumentError) do
      left_shift_rebuild_with_call_identity(
        parsed,
        name: "<<",
        replace_form: true,
        call_form: AdamasV2::CallForm::Implicit,
      )
    end
    expect_raises(ArgumentError) do
      left_shift_rebuild_with_call_identity(
        parsed,
        name: "<<",
        replace_kind: true,
        kind: AdamasV2::SyntaxNodeKind::Var,
      )
    end
  end

  it "rejects a two-byte prefix that hides a compound or longer operator" do
    ["left <<= right", "left <<< right"].each do |source|
      right_start = source.index("right").not_nil!.to_i64
      expect_raises(ArgumentError) do
        left_shift_validation_tree(source: source, envelope_end: right_start + 5_i64)
      end
    end
  end
end
