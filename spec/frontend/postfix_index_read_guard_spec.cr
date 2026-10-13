require "../spec_helper"

private def postfix_index_guard_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("postfix-index-guard", "mem://postfix-index-guard/spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def postfix_index_guard_replace_call(
  tree : AdamasV2::SyntaxTree,
  original : AdamasV2::SyntaxNode,
  name : String?,
  form : AdamasV2::CallForm?,
  name_span : AdamasV2::SourceSpan?,
  children : Array(AdamasV2::NodeRef),
  span : AdamasV2::SourceSpan? = nil,
) : AdamasV2::SyntaxTree
  replacement = AdamasV2::SyntaxNode.new(
    original.ref,
    original.kind,
    span || original.span,
    name,
    original.value,
    children,
    form,
    name_span,
    original.path_is_absolute,
    original.is_struct,
    original.is_abstract,
    original.visibility,
    original.end_span,
    original.integer_literal
  )
  nodes = tree.nodes
  nodes[original.ref.index.to_i32] = replacement
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

describe "postfix index read tree guards" do
  it "validates the parsed donor before rejecting forged form, name, and child order" do
    source = "class IndexReadGuard\n  def value(items : Array(Int32)) : Int32\n    items[1]\n  end\nend\n"
    parsed = postfix_index_guard_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    call = tree.nodes.find { |node| node.kind.call? && node.call_form.try(&.index_read?) }.not_nil!
    tree.resolve(call.ref).call_form.should eq(AdamasV2::CallForm::IndexRead)

    form_error = expect_raises(ArgumentError) do
      postfix_index_guard_replace_call(
        tree, call, call.name, AdamasV2::CallForm::Receiver, call.name_span, call.children
      )
    end
    form_error.message.not_nil!.should contain("Call form or arity does not match the bounded grammar")

    name_span = call.name_span.not_nil!
    displaced_name = AdamasV2::SourceSpan.new(tree.revision, name_span.start_byte + 1, name_span.end_byte + 1)
    name_error = expect_raises(ArgumentError) do
      postfix_index_guard_replace_call(
        tree, call, call.name, call.call_form, displaced_name, call.children
      )
    end
    name_error.message.not_nil!.should contain("Call form or arity does not match the bounded grammar")

    order_error = expect_raises(ArgumentError) do
      postfix_index_guard_replace_call(
        tree, call, call.name, call.call_form, call.name_span, call.children.reverse
      )
    end
    order_error.message.not_nil!.should contain("syntax child spans must be ordered and non-overlapping")
  end

  it "does not allow an ordinary form to stop before an authored safe suffix" do
    source = "class IndexReadSafeSuffixGuard\n  def value(items : Array(Int32)) : Int32\n    items[0]?\n  end\nend\n"
    parsed = postfix_index_guard_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    safe_read = tree.nodes.find { |node| node.kind.call? && node.call_form.try(&.index_read_safe?) }.not_nil!
    safe_read.span.end_byte.should be > 0

    ordinary_end = safe_read.span.end_byte - 1
    ordinary_span = AdamasV2::SourceSpan.new(tree.revision, safe_read.span.start_byte, ordinary_end)
    error = expect_raises(ArgumentError) do
      postfix_index_guard_replace_call(
        tree,
        safe_read,
        "[]",
        AdamasV2::CallForm::IndexRead,
        safe_read.name_span,
        safe_read.children,
        ordinary_span
      )
    end
    error.message.not_nil!.should contain("Call form or arity does not match the bounded grammar")
  end

  it "keeps a RangeLiteral index owned by the ordinary IndexRead Call form" do
    source = "private module RangeReadGuard\n  def self.read(bytes : Bytes, lower : Int32, upper : Int32) : Bytes\n    bytes[lower...upper]\n  end\nend\n"
    parsed = postfix_index_guard_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    read = tree.nodes.find { |node| node.kind.call? && node.call_form == AdamasV2::CallForm::IndexRead }.not_nil!
    range = tree.resolve(read.children[1])
    range.kind.should eq(AdamasV2::SyntaxNodeKind::RangeLiteral)

    expect_raises(ArgumentError) do
      postfix_index_guard_replace_call(
        tree,
        read,
        "[]?",
        AdamasV2::CallForm::IndexReadSafe,
        read.name_span,
        read.children
      )
    end
  end

  it "rejects a source-shaped index Call with a zero-width Nop receiver" do
    source = "[1]"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("postfix-index-nop-guard", "mem://postfix-index-guard/nop", "root"),
      source.to_slice
    )
    arena = AdamasV2::ArenaId.create(revision, "syntax")
    point = AdamasV2::SourceSpan.new(revision, 0_i64, 0_i64)
    receiver_ref = AdamasV2::NodeRef.new(arena, 0_i64)
    receiver = AdamasV2::SyntaxNode.new(
      receiver_ref, AdamasV2::SyntaxNodeKind::Nop, point, nil, nil, [] of AdamasV2::NodeRef
    )
    index_span = AdamasV2::SourceSpan.new(revision, 1_i64, 2_i64)
    index_ref = AdamasV2::NodeRef.new(arena, 1_i64)
    index = AdamasV2::SyntaxNode.new(
      index_ref,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      index_span,
      nil,
      "1",
      [] of AdamasV2::NodeRef,
      nil,
      nil,
      false,
      false,
      false,
      nil,
      nil,
      AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal)
    )
    call_ref = AdamasV2::NodeRef.new(arena, 2_i64)
    call = AdamasV2::SyntaxNode.new(
      call_ref,
      AdamasV2::SyntaxNodeKind::Call,
      AdamasV2::SourceSpan.new(revision, 0_i64, 3_i64),
      "[]",
      nil,
      [receiver_ref, index_ref],
      AdamasV2::CallForm::IndexRead,
      point
    )

    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, arena, call_ref, [receiver, index, call])
    end
    error.message.not_nil!.should contain("Call form or arity does not match the bounded grammar")
  end
end
