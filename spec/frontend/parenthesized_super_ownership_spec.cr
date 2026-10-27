require "../spec_helper"

private def parenthesized_super_ownership_shift_offset(
  offset : Int64,
  insertions : Array(Tuple(Int64, String)),
  include_insertion : Bool,
) : Int64
  shifted = offset
  insertions.each do |insertion|
    point = insertion[0]
    next unless offset > point || (include_insertion && offset == point)

    shifted += insertion[1].bytesize.to_i64
  end
  shifted
end

private def parenthesized_super_ownership_remap_span(
  span : AdamasV2::SourceSpan,
  revision : AdamasV2::SourceRevision,
  insertions : Array(Tuple(Int64, String)),
) : AdamasV2::SourceSpan
  AdamasV2::SourceSpan.new(
    revision,
    parenthesized_super_ownership_shift_offset(span.start_byte, insertions, true),
    parenthesized_super_ownership_shift_offset(span.end_byte, insertions, false)
  )
end

private def parenthesized_super_ownership_remap_optional_span(
  span : AdamasV2::SourceSpan?,
  revision : AdamasV2::SourceRevision,
  insertions : Array(Tuple(Int64, String)),
) : AdamasV2::SourceSpan?
  return nil unless span

  parenthesized_super_ownership_remap_span(span, revision, insertions)
end

private def parenthesized_super_ownership_apply_insertions(
  source : String,
  insertions : Array(Tuple(Int64, String)),
) : String
  bytes = source.to_slice
  ordered = insertions.sort_by { |insertion| insertion[0] }
  String.build do |io|
    cursor = 0
    ordered.each do |insertion|
      point = insertion[0].to_i
      io.write(bytes[cursor...point])
      io << insertion[1]
      cursor = point
    end
    io.write(bytes[cursor...bytes.size])
  end
end

private def parenthesized_super_ownership_span(
  revision : AdamasV2::SourceRevision,
  bounds : Tuple(Int64, Int64),
) : AdamasV2::SourceSpan
  AdamasV2::SourceSpan.new(revision, bounds[0], bounds[1])
end

private def parenthesized_super_ownership_rebase(
  tree : AdamasV2::SyntaxTree,
  source : String,
  label : String,
  insertions : Array(Tuple(Int64, String)) = [] of Tuple(Int64, String),
  retag_call : AdamasV2::NodeRef? = nil,
  span_overrides : Array(Tuple(Int32, Tuple(Int64, Int64))) = [] of Tuple(Int32, Tuple(Int64, Int64)),
  call_name_span_override : Tuple(Int64, Int64)? = nil,
  call_form_override : AdamasV2::CallForm? = nil,
  omit_visibility_wrapper : Bool = false,
  visibility_override : AdamasV2::DeclarationVisibility? = nil,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("parenthesized-super-ownership", "mem://parenthesized-super-ownership/#{label}", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, label)
  originals = tree.nodes
  omitted_visibility_index = if omit_visibility_wrapper
                               originals.each_with_index.compact_map do |original, index|
                                 index.to_i32 if original.kind.visibility_modifier?
                               end.first?
                             end
  references = Array(AdamasV2::NodeRef?).new(originals.size, nil)
  next_index = 0_i64
  originals.each_with_index do |original, index|
    next if omitted_visibility_index == index.to_i32

    references[index] = AdamasV2::NodeRef.new(arena, next_index)
    next_index += 1
  end

  nodes = [] of AdamasV2::SyntaxNode
  originals.each_with_index do |original, index|
    next if omitted_visibility_index == index.to_i32

    children = original.children.map do |child|
      child_index = child.index.to_i32
      if omitted_visibility_index == child_index
        wrapper_child = originals[child_index].children.first
        references[wrapper_child.index.to_i32].not_nil!
      else
        references[child_index].not_nil!
      end
    end
    span = parenthesized_super_ownership_remap_span(original.span, revision, insertions)
    span_override = span_overrides.find { |entry| entry[0] == index.to_i32 }
    if span_override
      span = parenthesized_super_ownership_span(revision, span_override.not_nil![1])
    end
    header_span = parenthesized_super_ownership_remap_optional_span(original.header_span, revision, insertions)
    end_span = parenthesized_super_ownership_remap_optional_span(original.end_span, revision, insertions)
    call_form = original.call_form
    if retag_call == original.ref && call_form_override
      call_form = call_form_override.not_nil!
    end
    name_span = parenthesized_super_ownership_remap_optional_span(original.name_span, revision, insertions)
    if retag_call == original.ref && call_name_span_override
      name_span = parenthesized_super_ownership_span(revision, call_name_span_override.not_nil!)
    end
    block_parameters = original.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(
        parameter.name,
        parenthesized_super_ownership_remap_span(parameter.name_span, revision, insertions)
      )
    end
    visibility = if visibility_override && original.kind.visibility_modifier?
                   visibility_override
                 else
                   original.visibility
                 end
    nodes << AdamasV2::SyntaxNode.new(
      references[index].not_nil!,
      original.kind,
      span,
      retag_call == original.ref ? "super" : original.name,
      original.value,
      children,
      call_form,
      name_span,
      original.path_is_absolute,
      original.is_struct,
      original.is_abstract,
      visibility,
      end_span,
      original.integer_literal,
      block_parameters,
      header_span
    )
  end

  AdamasV2::SyntaxTree.new(revision, arena, references[tree.root.index.to_i32].not_nil!, nodes)
end

private def parenthesized_super_ownership_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("parenthesized-super-ownership", "mem://parenthesized-super-ownership/parse", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def parenthesized_super_ownership_parse_baseline(
  source : String,
) : Tuple(AdamasV2::SyntaxTree, AdamasV2::SyntaxNode)
  parsed = parenthesized_super_ownership_parse(source)
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  tree = parsed.tree.not_nil!
  original_calls = tree.nodes.select { |node| node.kind.call? && node.name == "other" }
  original_calls.size.should eq(1)
  {tree, original_calls.first}
end

private def parenthesized_super_ownership_super_source(source : String) : String
  super_source = source.sub("other()", "super()")
  super_source.bytesize.should eq(source.bytesize)
  super_source
end

describe "parenthesized super source ownership" do
  it "accepts a valid visibility-wrapper rebase and rejects omitted or mismatched wrappers" do
    source = "class C\n  private def f()\n    other()\n  end\nend"
    baseline, original_call = parenthesized_super_ownership_parse_baseline(source)
    super_source = parenthesized_super_ownership_super_source(source)

    real_control = parenthesized_super_ownership_rebase(
      baseline,
      super_source,
      "visibility-wrapper-real-control",
      [] of Tuple(Int64, String),
      original_call.ref
    )
    wrapper = real_control.nodes.find(&.kind.visibility_modifier?).not_nil!
    wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
    method = real_control.nodes.find(&.kind.method_def?).not_nil!
    wrapper.children.should eq([method.ref])
    real_control.nodes.any? { |node| node.kind.call? && node.name == "super" }.should be_true

    expect_raises(ArgumentError) do
      parenthesized_super_ownership_rebase(
        baseline,
        super_source,
        "visibility-wrapper-omitted",
        [] of Tuple(Int64, String),
        original_call.ref,
        omit_visibility_wrapper: true
      )
    end

    expect_raises(ArgumentError) do
      parenthesized_super_ownership_rebase(
        baseline,
        super_source,
        "visibility-wrapper-mismatched",
        [] of Tuple(Int64, String),
        original_call.ref,
        visibility_override: AdamasV2::DeclarationVisibility::Protected
      )
    end
  end

  it "rejects a MethodDef and super call forged from the same nominal-body comment" do
    source = "class C\n  1; def f(); other(); end\nend"
    parsed = parenthesized_super_ownership_parse(source)
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    original_calls = tree.nodes.select { |node| node.kind.call? && node.name == "other" }
    original_calls.size.should eq(1)
    original_call = original_calls.first

    super_source = parenthesized_super_ownership_super_source(source)
    super_source.should eq("class C\n  1; def f(); super(); end\nend")
    real_code = parenthesized_super_ownership_rebase(
      tree,
      super_source,
      "real-super-control",
      [] of Tuple(Int64, String),
      original_call.ref
    )
    method = real_code.nodes.find { |node| node.kind.method_def? }.not_nil!
    body = real_code.resolve(method.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    body.children.size.should eq(1)
    call = real_code.resolve(body.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("super")
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    call.span.start_byte.should eq(original_call.span.start_byte)
    call.span.end_byte.should eq(original_call.span.end_byte)
    call.name_span.not_nil!.start_byte.should eq(original_call.name_span.not_nil!.start_byte)
    call.name_span.not_nil!.end_byte.should eq(original_call.name_span.not_nil!.end_byte)
    call.ref.index.should eq(original_call.ref.index)
    super_bytes = real_code.revision.bytes
    name_span = call.name_span.not_nil!
    super_name = super_bytes[name_span.start_byte.to_i...name_span.end_byte.to_i]
    String.new(super_name).should eq("super")

    forged_source = super_source.sub("  1; def f(); super(); end", "  # 1; def f(); super(); end")
    forged_source.should eq("class C\n  # 1; def f(); super(); end\nend")
    insertion_byte = super_source.index("1; def f()").not_nil!.to_i64
    insertions = [] of Tuple(Int64, String)
    insertions << {insertion_byte, "# "}
    expect_raises(ArgumentError) do
      parenthesized_super_ownership_rebase(real_code, forged_source, "comment-bridge", insertions)
    end
  end

  it "rejects a hidden nominal-body if bridge around NumberLiteral and MethodDef members" do
    source = "class C\n  1; def f(); other(); end\nend"
    baseline, original_call = parenthesized_super_ownership_parse_baseline(source)
    super_source = parenthesized_super_ownership_super_source(source)
    real_control = parenthesized_super_ownership_rebase(baseline, super_source, "nested-if-real-control", [] of Tuple(Int64, String), original_call.ref)

    first_member = source.index("1; def f()").not_nil!.to_i64
    method_end = source.index("end\nend").not_nil!.to_i64 + "end".bytesize.to_i64
    insertions = [] of Tuple(Int64, String)
    insertions << {first_member, "if 1; "}
    insertions << {method_end, "; end"}
    forged_source = parenthesized_super_ownership_apply_insertions(super_source, insertions)
    forged_source.should eq("class C\n  if 1; 1; def f(); super(); end; end\nend")

    expect_raises(ArgumentError) do
      parenthesized_super_ownership_rebase(real_control, forged_source, "nested-if-owner-bridge", insertions)
    end
  end

  it "rejects a nominal header hidden by a leading comment while retaining the whole root span" do
    source = "class C\n  def f(); other(); end\nend"
    baseline, original_call = parenthesized_super_ownership_parse_baseline(source)
    super_source = parenthesized_super_ownership_super_source(source)
    real_control = parenthesized_super_ownership_rebase(baseline, super_source, "comment-header-real-control", [] of Tuple(Int64, String), original_call.ref)

    prefix = "# "
    insertions = [] of Tuple(Int64, String)
    insertions << {0_i64, prefix}
    forged_source = parenthesized_super_ownership_apply_insertions(super_source, insertions)
    forged_source.should eq("# class C\n  def f(); super(); end\nend")
    expect_raises(ArgumentError) do
      parenthesized_super_ownership_rebase(
        real_control,
        forged_source,
        "comment-header-owner",
        insertions
      )
    end
  end

  it "rejects a nominal Path borrowed from a later if-condition occurrence" do
    source = "class C\n  def f(); other(); end\nend"
    baseline, original_call = parenthesized_super_ownership_parse_baseline(source)
    super_source = parenthesized_super_ownership_super_source(source)
    real_control = parenthesized_super_ownership_rebase(baseline, super_source, "borrowed-path-real-control", [] of Tuple(Int64, String), original_call.ref)

    class_node = baseline.nodes.find(&.kind.class_def?).not_nil!
    class_path = baseline.resolve(class_node.children.first)
    class_segment = baseline.resolve(class_path.children.first)
    insertion_point = super_source.index("class C").not_nil!.to_i64 + "class ".bytesize.to_i64
    insertions = [] of Tuple(Int64, String)
    insertions << {insertion_point, "if C "}
    forged_source = parenthesized_super_ownership_apply_insertions(super_source, insertions)
    forged_source.should eq("class if C C\n  def f(); super(); end\nend")

    borrowed_start = insertion_point + "if ".bytesize.to_i64
    borrowed_span = {borrowed_start, borrowed_start + "C".bytesize.to_i64}
    span_overrides = [] of Tuple(Int32, Tuple(Int64, Int64))
    span_overrides << {class_path.ref.index.to_i32, borrowed_span}
    span_overrides << {class_segment.ref.index.to_i32, borrowed_span}
    expect_raises(ArgumentError) do
      parenthesized_super_ownership_rebase(
        real_control,
        forged_source,
        "borrowed-if-path-owner",
        insertions,
        span_overrides: span_overrides
      )
    end
  end

  it "rejects a nominal terminator whose end spelling is only a comment token" do
    source = "class C\n  def f()\n    other()\n  end\nend"
    baseline, original_call = parenthesized_super_ownership_parse_baseline(source)
    super_source = parenthesized_super_ownership_super_source(source)
    real_control = parenthesized_super_ownership_rebase(baseline, super_source, "comment-end-real-control", [] of Tuple(Int64, String), original_call.ref)

    class_end = source.index("\nend").not_nil!.to_i64 + 1_i64
    insertions = [] of Tuple(Int64, String)
    insertions << {class_end, "# "}
    forged_source = parenthesized_super_ownership_apply_insertions(super_source, insertions)
    forged_source.should eq("class C\n  def f()\n    super()\n  end\n# end")
    expect_raises(ArgumentError) do
      parenthesized_super_ownership_rebase(real_control, forged_source, "comment-end-owner", insertions)
    end
  end

  it "rejects a comment-only super spelling in an otherwise real method" do
    source = "class C\n  def f()\n    other()\n  end\nend"
    baseline, original_call = parenthesized_super_ownership_parse_baseline(source)
    super_source = parenthesized_super_ownership_super_source(source)
    real_control = parenthesized_super_ownership_rebase(baseline, super_source, "comment-super-real-control", [] of Tuple(Int64, String), original_call.ref)

    insertions = [] of Tuple(Int64, String)
    insertions << {original_call.span.start_byte, "# "}
    comment_source = parenthesized_super_ownership_apply_insertions(super_source, insertions)
    comment_source.should eq("class C\n  def f()\n    # super()\n  end\nend")
    expect_raises(ArgumentError) do
      parenthesized_super_ownership_rebase(baseline, comment_source, "comment-only-super", insertions, original_call.ref)
    end
  end

  it "rejects a bare super name borrowed from a comment after a valid bare control" do
    source = "class C\n  def f()\n    other\n  end\nend"
    baseline, original_call = parenthesized_super_ownership_parse_baseline(source)
    original_call.call_form.should eq(AdamasV2::CallForm::Implicit)
    super_source = source.sub("other\n", "super\n")
    super_source.bytesize.should eq(source.bytesize)
    real_control = parenthesized_super_ownership_rebase(
      baseline,
      super_source,
      "bare-super-real-control",
      [] of Tuple(Int64, String),
      original_call.ref
    )
    direct_call = real_control.nodes.find! { |node| node.kind.call? && node.name == "super" }
    direct_call.call_form.should eq(AdamasV2::CallForm::Implicit)

    insertions = [{original_call.span.start_byte, "# "}]
    comment_source = parenthesized_super_ownership_apply_insertions(super_source, insertions)
    comment_source.should eq("class C\n  def f()\n    # super\n  end\nend")
    expect_raises(ArgumentError) do
      parenthesized_super_ownership_rebase(real_control, comment_source, "bare-comment-super", insertions)
    end
  end

  it "rejects a command super name borrowed from a comment after a valid command control" do
    source = "class C\n  def f()\n    other 1\n  end\nend"
    baseline, original_call = parenthesized_super_ownership_parse_baseline(source)
    original_call.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    super_source = source.sub("other 1", "super 1")
    super_source.bytesize.should eq(source.bytesize)
    real_control = parenthesized_super_ownership_rebase(
      baseline,
      super_source,
      "command-super-real-control",
      [] of Tuple(Int64, String),
      original_call.ref
    )
    direct_call = real_control.nodes.find! { |node| node.kind.call? && node.name == "super" }
    direct_call.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)

    insertions = [{original_call.span.start_byte, "# "}]
    comment_source = parenthesized_super_ownership_apply_insertions(super_source, insertions)
    comment_source.should eq("class C\n  def f()\n    # super 1\n  end\nend")
    expect_raises(ArgumentError) do
      parenthesized_super_ownership_rebase(real_control, comment_source, "command-comment-super", insertions)
    end
  end

  it "rejects a command super call flattened from a nested ordinary call" do
    source = "class C\n  def f()\n    other 1\n  end\nend"
    baseline, original_call = parenthesized_super_ownership_parse_baseline(source)
    original_call.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    super_source = source.sub("other 1", "super 1")
    super_source.bytesize.should eq(source.bytesize)
    real_control = parenthesized_super_ownership_rebase(
      baseline,
      super_source,
      "nested-command-super-real-control",
      [] of Tuple(Int64, String),
      original_call.ref
    )

    insertions = [] of Tuple(Int64, String)
    insertions << {original_call.span.start_byte, "outer("}
    insertions << {original_call.span.end_byte, ")"}
    nested_ordinary_source = parenthesized_super_ownership_apply_insertions(source, insertions)
    nested_parse = parenthesized_super_ownership_parse(nested_ordinary_source)
    nested_parse.status.should eq(AdamasV2::ParseStatus::Complete), nested_parse.issue.try(&.message)
    nested_super_source = parenthesized_super_ownership_apply_insertions(super_source, insertions)
    nested_super_source.should eq("class C\n  def f()\n    outer(super 1)\n  end\nend")
    expect_raises(ArgumentError) do
      parenthesized_super_ownership_rebase(real_control, nested_super_source, "flattened-command-super", insertions)
    end
  end

  it "rejects an authentic super call grafted beneath a comment-only method header" do
    source = "class C\n  def f()\n    other()\n  end\nend"
    baseline, original_call = parenthesized_super_ownership_parse_baseline(source)
    super_source = parenthesized_super_ownership_super_source(source)
    real_control = parenthesized_super_ownership_rebase(baseline, super_source, "comment-def-real-control", [] of Tuple(Int64, String), original_call.ref)

    method_header = source.index("def f()").not_nil!.to_i64
    method_end = source.index("\n  end\n").not_nil!.to_i64 + 3_i64
    insertions = [] of Tuple(Int64, String)
    insertions << {method_header, "# "}
    insertions << {method_end, "# "}
    forged_source = parenthesized_super_ownership_apply_insertions(super_source, insertions)
    forged_source.should eq("class C\n  # def f()\n    super()\n  # end\nend")
    expect_raises(ArgumentError) do
      parenthesized_super_ownership_rebase(real_control, forged_source, "comment-def-authentic-super", insertions)
    end
  end

  it "rejects a flattened super call whose real source occurrence is nested in another call" do
    source = "class C\n  def f()\n    other()\n  end\nend"
    baseline, original_call = parenthesized_super_ownership_parse_baseline(source)
    super_source = parenthesized_super_ownership_super_source(source)
    real_control = parenthesized_super_ownership_rebase(baseline, super_source, "nested-call-real-control", [] of Tuple(Int64, String), original_call.ref)

    insertions = [] of Tuple(Int64, String)
    insertions << {original_call.span.start_byte, "outer("}
    insertions << {original_call.span.end_byte, ")"}
    ordinary_nested_source = parenthesized_super_ownership_apply_insertions(source, insertions)
    nested_parse = parenthesized_super_ownership_parse(ordinary_nested_source)
    nested_parse.status.should eq(AdamasV2::ParseStatus::Complete), nested_parse.issue.try(&.message)
    nested_super_source = parenthesized_super_ownership_apply_insertions(super_source, insertions)
    nested_super_source.should eq("class C\n  def f()\n    outer(super())\n  end\nend")
    expect_raises(ArgumentError) do
      parenthesized_super_ownership_rebase(real_control, nested_super_source, "flattened-nested-call", insertions)
    end
  end

  it "rejects a flattened super call whose real source occurrence is inside an if body" do
    source = "class C\n  def f()\n    other()\n  end\nend"
    baseline, original_call = parenthesized_super_ownership_parse_baseline(source)
    super_source = parenthesized_super_ownership_super_source(source)
    real_control = parenthesized_super_ownership_rebase(baseline, super_source, "nested-if-call-real-control", [] of Tuple(Int64, String), original_call.ref)

    insertions = [] of Tuple(Int64, String)
    insertions << {original_call.span.start_byte, "if true\n      "}
    insertions << {original_call.span.end_byte, "\n    end"}
    ordinary_if_source = parenthesized_super_ownership_apply_insertions(source, insertions)
    if_parse = parenthesized_super_ownership_parse(ordinary_if_source)
    if_parse.status.should eq(AdamasV2::ParseStatus::Complete), if_parse.issue.try(&.message)
    wrapped_super_source = parenthesized_super_ownership_apply_insertions(super_source, insertions)
    wrapped_super_source.should eq("class C\n  def f()\n    if true\n      super()\n    end\n  end\nend")
    expect_raises(ArgumentError) do
      parenthesized_super_ownership_rebase(real_control, wrapped_super_source, "flattened-if-body-super", insertions)
    end
  end

  it "accepts a direct super call alongside sibling method statements" do
    source = "class C\n  def f()\n    other()\n    tail()\n  end\nend"
    baseline, original_call = parenthesized_super_ownership_parse_baseline(source)
    super_source = parenthesized_super_ownership_super_source(source)
    tree = parenthesized_super_ownership_rebase(
      baseline,
      super_source,
      "sibling-super-owner",
      [] of Tuple(Int64, String),
      original_call.ref,
    )
    tree.nodes.any? { |node| node.kind.call? && node.name == "super" }.should be_true
  end

  it "rejects a super spelling with ordinary implicit-call metadata" do
    source = "class C\n  def f()\n    other()\n  end\nend"
    baseline, original_call = parenthesized_super_ownership_parse_baseline(source)
    super_source = parenthesized_super_ownership_super_source(source)
    expect_raises(ArgumentError) do
      parenthesized_super_ownership_rebase(
        baseline,
        super_source,
        "implicit-super-metadata",
        [] of Tuple(Int64, String),
        original_call.ref,
        call_form_override: AdamasV2::CallForm::Implicit
      )
    end
  end

  it "rejects direct-super metadata forged into a receiver call using an argument as receiver" do
    source = "class C\n  def f()\n    other(1)\n  end\nend"
    baseline, original_call = parenthesized_super_ownership_parse_baseline(source)
    super_source = source.sub("other(1)", "super(1)")
    super_source.bytesize.should eq(source.bytesize)
    real_control = parenthesized_super_ownership_rebase(
      baseline,
      super_source,
      "receiver-forgery-real-control",
      [] of Tuple(Int64, String),
      original_call.ref
    )

    direct_call = real_control.nodes.find! { |node| node.kind.call? && node.name == "super" }
    argument = real_control.resolve(direct_call.children.first)
    span_overrides = [] of Tuple(Int32, Tuple(Int64, Int64))
    span_overrides << {direct_call.ref.index.to_i32, {argument.span.start_byte, direct_call.span.end_byte}}

    expect_raises(ArgumentError, "Call form or arity does not match the bounded grammar") do
      parenthesized_super_ownership_rebase(
        real_control,
        super_source,
        "receiver-call-borrowed-argument",
        [] of Tuple(Int64, String),
        direct_call.ref,
        span_overrides: span_overrides,
        call_form_override: AdamasV2::CallForm::ReceiverParenthesized
      )
    end
  end

  it "rejects a super name span borrowed from a same-text comment occurrence" do
    source = "class C\n  def f()\n    other()\n    # super\n  end\nend"
    baseline, original_call = parenthesized_super_ownership_parse_baseline(source)
    super_source = parenthesized_super_ownership_super_source(source)
    real_control = parenthesized_super_ownership_rebase(baseline, super_source, "borrowed-name-real-control", [] of Tuple(Int64, String), original_call.ref)

    comment_name_start = super_source.index("# super").not_nil!.to_i64 + 2_i64
    expect_raises(ArgumentError) do
      parenthesized_super_ownership_rebase(
        baseline,
        super_source,
        "borrowed-comment-name",
        [] of Tuple(Int64, String),
        original_call.ref,
        call_name_span_override: {comment_name_start, comment_name_start + "super".bytesize.to_i64}
      )
    end
  end
end
