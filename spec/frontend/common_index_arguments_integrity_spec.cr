require "../spec_helper"

private def common_index_arguments_integrity_spans(
  source : String,
  names : Array(String),
) : Array(Tuple(Int64, Int64))
  names.map do |name|
    start_byte = source.index(name).not_nil!.to_i64
    {start_byte, start_byte + name.bytesize.to_i64}
  end
end

private def common_index_arguments_integrity_tree(
  label : String,
  source : String,
  argument_spans : Array(Tuple(Int64, Int64)),
  safe : Bool = false,
  child_order : Array(Int32)? = nil,
  call_name : String? = nil,
  call_form : AdamasV2::CallForm? = nil,
  value_span : Tuple(Int64, Int64)? = nil,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new(
      "common-index-arguments-integrity",
      "mem://common-index-arguments-integrity/#{label}",
      "root"
    ),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "syntax")
  opening = source.index("[").not_nil!.to_i64
  receiver_span = AdamasV2::SourceSpan.new(revision, 0_i64, opening)
  receiver_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  receiver_name = String.new(source.to_slice[0...opening.to_i])
  nodes = [AdamasV2::SyntaxNode.new(
    receiver_ref,
    AdamasV2::SyntaxNodeKind::Var,
    receiver_span,
    receiver_name,
    nil,
    [] of AdamasV2::NodeRef
  )]

  argument_refs = argument_spans.each_with_index.map do |(start_byte, end_byte), index|
    span = AdamasV2::SourceSpan.new(revision, start_byte, end_byte)
    ref = AdamasV2::NodeRef.new(arena, (index + 1).to_i64)
    name = String.new(source.to_slice[start_byte.to_i...end_byte.to_i])
    nodes << AdamasV2::SyntaxNode.new(
      ref,
      AdamasV2::SyntaxNodeKind::Var,
      span,
      name,
      nil,
      [] of AdamasV2::NodeRef
    )
    ref
  end.to_a

  ordered_indices = child_order || (0...argument_refs.size).map { |index| index.to_i32 }
  children = [receiver_ref]
  ordered_indices.each { |index| children << argument_refs[index] }

  if value_span
    value_start, value_end = value_span.not_nil!
    value_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    value = AdamasV2::SyntaxNode.new(
      value_ref,
      AdamasV2::SyntaxNodeKind::Var,
      AdamasV2::SourceSpan.new(revision, value_start, value_end),
      String.new(source.to_slice[value_start.to_i...value_end.to_i]),
      nil,
      [] of AdamasV2::NodeRef
    )
    nodes << value
    children << value_ref
  end

  root_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  form = call_form || (safe ? AdamasV2::CallForm::IndexReadSafe : AdamasV2::CallForm::IndexRead)
  name = call_name || (form.index_write? ? "[]=" : (safe ? "[]?" : "[]"))
  node_end = value_span.try { |span| span[1] } || source.bytesize.to_i64
  root = AdamasV2::SyntaxNode.new(
    root_ref,
    AdamasV2::SyntaxNodeKind::Call,
    AdamasV2::SourceSpan.new(revision, 0_i64, node_end),
    name,
    nil,
    children,
    form,
    AdamasV2::SourceSpan.new(revision, opening, opening)
  )
  nodes << root
  AdamasV2::SyntaxTree.new(revision, arena, root_ref, nodes)
end

private def common_index_arguments_integrity_parse(label : String, source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new(
      "common-index-arguments-integrity",
      "mem://common-index-arguments-integrity/#{label}",
      "root"
    ),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

describe "common index argument source integrity" do
  it "authenticates zero and ordered argument slots for ordinary and safe reads" do
    empty = common_index_arguments_integrity_tree("empty-read", "bytes[]", [] of Tuple(Int64, Int64))
    empty_call = empty.resolve(empty.root)
    empty_call.call_form.should eq(AdamasV2::CallForm::IndexRead)
    empty_call.name.should eq("[]")
    empty_call.children.map { |ref| empty.resolve(ref).name.not_nil! }.should eq(["bytes"])

    empty_safe = common_index_arguments_integrity_tree(
      "empty-safe-read-spaced", "bytes[ ]?", [] of Tuple(Int64, Int64), safe: true
    )
    safe_call = empty_safe.resolve(empty_safe.root)
    safe_call.call_form.should eq(AdamasV2::CallForm::IndexReadSafe)
    safe_call.name.should eq("[]?")
    safe_call.children.map { |ref| empty_safe.resolve(ref).name.not_nil! }.should eq(["bytes"])

    compact_empty_safe_error = expect_raises(ArgumentError) do
      common_index_arguments_integrity_tree(
        "empty-safe-read-compact-forgery", "bytes[]?", [] of Tuple(Int64, Int64), safe: true
      )
    end
    compact_empty_safe_error.message.not_nil!.should contain("Call form or arity does not match the bounded grammar")

    source = "bytes[\n  cursor, # first argument\n  width,\n]?"
    spans = common_index_arguments_integrity_spans(source, ["cursor", "width"])
    safe_plural = common_index_arguments_integrity_tree("safe-plural-read", source, spans, safe: true)
    plural_call = safe_plural.resolve(safe_plural.root)
    plural_call.call_form.should eq(AdamasV2::CallForm::IndexReadSafe)
    plural_call.name.should eq("[]?")
    plural_call.children.map { |ref| safe_plural.resolve(ref).name.not_nil! }.should eq(["bytes", "cursor", "width"])
    plural_call.children[1..].map { |ref| safe_plural.resolve(ref).span.start_byte }.should eq(spans.map(&.[0]))
  end

  it "rejects omitted, reordered, overlapping, or separator-forged argument ownership" do
    source = "bytes[cursor, width]"
    spans = common_index_arguments_integrity_spans(source, ["cursor", "width"])

    omitted = expect_raises(ArgumentError) do
      common_index_arguments_integrity_tree("omitted-argument", source, [spans.first])
    end
    omitted.message.not_nil!.should contain("Call form or arity does not match the bounded grammar")

    reordered = expect_raises(ArgumentError) do
      common_index_arguments_integrity_tree("reordered-arguments", source, spans, child_order: [1, 0])
    end
    reordered.message.not_nil!.should contain("syntax child spans must be ordered and non-overlapping")

    overlapping = expect_raises(ArgumentError) do
      common_index_arguments_integrity_tree("overlapping-arguments", source, [spans.first, spans.first])
    end
    overlapping.message.not_nil!.should contain("syntax child spans must be ordered and non-overlapping")

    [
      "bytes[cursor width]",
      "bytes[cursor; width]",
      "bytes[cursor,, width]",
      "bytes[cursor, width)",
      "bytes[cursor\n, width]",
    ].each_with_index do |bad_source, index|
      bad_spans = common_index_arguments_integrity_spans(bad_source, ["cursor", "width"])
      error = expect_raises(ArgumentError) do
        common_index_arguments_integrity_tree("separator-forgery-#{index}", bad_source, bad_spans)
      end
      error.message.not_nil!.should contain("Call form or arity does not match the bounded grammar")
    end

    trailing_newline_source = "bytes[cursor\n,]"
    trailing_newline_error = expect_raises(ArgumentError) do
      common_index_arguments_integrity_tree(
        "newline-before-trailing-comma",
        trailing_newline_source,
        common_index_arguments_integrity_spans(trailing_newline_source, ["cursor"])
      )
    end
    trailing_newline_error.message.not_nil!.should contain("Call form or arity does not match the bounded grammar")
  end

  it "binds the exact safe suffix and keeps indexed writes scalar" do
    safe_source = "bytes[cursor]?"
    safe_spans = common_index_arguments_integrity_spans(safe_source, ["cursor"])
    wrong_safe_name = expect_raises(ArgumentError) do
      common_index_arguments_integrity_tree(
        "safe-read-name-mismatch", safe_source, safe_spans,
        safe: true, call_name: "[]"
      )
    end
    wrong_safe_name.message.not_nil!.should contain("Call form or arity does not match the bounded grammar")

    missing_safe_suffix = expect_raises(ArgumentError) do
      common_index_arguments_integrity_tree(
        "safe-read-suffix-missing", "bytes[cursor]", common_index_arguments_integrity_spans("bytes[cursor]", ["cursor"]),
        safe: true
      )
    end
    missing_safe_suffix.message.not_nil!.should contain("Call form or arity does not match the bounded grammar")

    write_source = "bytes[cursor]=value"
    write_args = common_index_arguments_integrity_spans(write_source, ["cursor"])
    write_value = common_index_arguments_integrity_spans(write_source, ["value"]).first
    write = common_index_arguments_integrity_tree(
      "scalar-index-write", write_source, write_args,
      call_name: "[]=", call_form: AdamasV2::CallForm::IndexWrite, value_span: write_value
    )
    write_call = write.resolve(write.root)
    write_call.call_form.should eq(AdamasV2::CallForm::IndexWrite)
    write_call.children.size.should eq(3)

    multiwrite_source = "bytes[cursor, width]=value"
    multiwrite_args = common_index_arguments_integrity_spans(multiwrite_source, ["cursor", "width"])
    multiwrite_value = common_index_arguments_integrity_spans(multiwrite_source, ["value"]).first
    multiwrite = expect_raises(ArgumentError) do
      common_index_arguments_integrity_tree(
        "multi-index-write", multiwrite_source, multiwrite_args,
        call_name: "[]=", call_form: AdamasV2::CallForm::IndexWrite, value_span: multiwrite_value
      )
    end
    multiwrite.message.not_nil!.should contain("Call form or arity does not match the bounded grammar")
  end

  it "admits generic receiver and argument applications in ordered read slots" do
    receiver_source = <<-CR
      class IndexArgumentOwner
        def read(cursor : Int32, width : Int32)
          Array(Int32)[cursor, width]
        end
      end
      CR
    receiver_result = common_index_arguments_integrity_parse("generic-receiver", receiver_source)
    receiver_result.status.should eq(AdamasV2::ParseStatus::Complete), receiver_result.issue.try(&.message)
    receiver_tree = receiver_result.tree.not_nil!
    receiver_read = receiver_tree.nodes.find do |node|
      node.kind.call? && node.call_form.try(&.index_read?) == true
    end.not_nil!
    receiver_read.children.size.should eq(3)
    receiver_tree.resolve(receiver_read.children.first).kind.generic_application?.should be_true

    argument_source = <<-CR
      class IndexArgumentOwner
        def read(bytes : Bytes, cursor : Int32)
          bytes[cursor, Array(Int32)]
        end
      end
      CR
    argument_result = common_index_arguments_integrity_parse("generic-argument", argument_source)
    argument_result.status.should eq(AdamasV2::ParseStatus::Complete), argument_result.issue.try(&.message)
    argument_tree = argument_result.tree.not_nil!
    argument_tree.nodes.count(&.kind.generic_application?).should eq(1)
    argument_read = argument_tree.nodes.find do |node|
      node.kind.call? && node.call_form == AdamasV2::CallForm::IndexRead
    end.not_nil!
    argument_read.name.should eq("[]")
    argument_read.children.size.should eq(3)

    roles = argument_read.receiver_argument_children.not_nil!
    receiver_ref, argument_refs = roles
    receiver_ref.should eq(argument_read.children.first?)
    argument_refs.size.should eq(2)
    receiver = argument_tree.resolve(receiver_ref.not_nil!)
    receiver.name.should eq("bytes")
    first_argument = argument_tree.resolve(argument_refs[0])
    first_argument.name.should eq("cursor")
    generic = argument_tree.resolve(argument_refs[1])
    generic.kind.generic_application?.should be_true
    generic_source = "Array(Int32)"
    generic_start = argument_source.index(generic_source).not_nil!.to_i64
    generic.span.start_byte.should eq(generic_start)
    generic.span.end_byte.should eq(generic_start + generic_source.bytesize.to_i64)
    String.new(argument_result.revision.bytes[generic.span.start_byte.to_i...generic.span.end_byte.to_i])
      .should eq(generic_source)
  end
end
