require "../spec_helper"

module AdamasV2
  def self.validate_try_prefix_shape_for_spec!(
    revision : SourceRevision,
    node : SyntaxNode,
    nodes : Array(SyntaxNode),
  ) : Nil
    children = node.children.compact_map { |ref| nodes[ref.index.to_i32]? }
    raise ArgumentError.new("test fixture has unresolved child refs") unless children.size == node.children.size

    layout = SyntaxSourceLayout.new(
      revision,
      nodes,
      language_profile: SourceLanguageProfile::ExperimentalAdamas,
    )
    input = SyntaxNodeShapeInput.new(revision, node, children, [] of SyntaxNode)
    SyntaxNodeExpressionValidator.new(revision, layout, nodes).validate!(input, SyntaxNodeShapeFacts.new(node))
  end
end

private def adamas_try_shape_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("adamas-try-prefix-shape-spec", "mem://adamas-try-prefix-shape/#{label}", "root"),
    source.to_slice,
  )
end

private def adamas_try_shape_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = adamas_try_shape_revision(source, label)
  AdamasV2::Parser.new(
    revision,
    language_profile: AdamasV2::SourceLanguageProfile::ExperimentalAdamas,
  ).parse
end

private def adamas_try_shape_node(
  revision : AdamasV2::SourceRevision,
  arena : AdamasV2::ArenaId,
  index : Int64,
  kind : AdamasV2::SyntaxNodeKind,
  start_byte : Int64,
  end_byte : Int64,
  name : String? = nil,
  children : Array(AdamasV2::NodeRef) = [] of AdamasV2::NodeRef,
  call_form : AdamasV2::CallForm? = nil,
  name_range : Tuple(Int64, Int64)? = nil,
) : AdamasV2::SyntaxNode
  name_span = name_range.try { |range| AdamasV2::SourceSpan.new(revision, range[0], range[1]) }
  AdamasV2::SyntaxNode.new(
    AdamasV2::NodeRef.new(arena, index),
    kind,
    AdamasV2::SourceSpan.new(revision, start_byte, end_byte),
    name,
    nil,
    children,
    call_form,
    name_span,
  )
end

describe "Experimental Adamas try prefix source and shape validation" do
  it "rejects an Adamas propagation node in a Crystal syntax tree" do
    result = adamas_try_shape_parse("try(read())", "crystal-profile")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.resolve(tree.root).kind.try_propagation?.should be_true

    expect_raises(ArgumentError, /TryPropagation requires/) do
      AdamasV2::SyntaxTree.new(
        tree.revision, tree.arena_id, tree.root, tree.nodes,
        language_profile: AdamasV2::SourceLanguageProfile::Crystal,
      )
    end
  end

  it "accepts same-line prefixes in a parameter default and after prefix not" do
    source = "def f(x = try read_data())\n  try !predicate()\nend\n"
    result = adamas_try_shape_parse(source, "default-and-not")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.tree.not_nil!.nodes.count(&.kind.try_propagation?).should eq(2)
  end

  it "keeps a lib aggregate field named try as a declaration target" do
    source = "lib Lib\n  struct Result\n    try : Int32\n  end\nend\n"
    result = adamas_try_shape_parse(source, "lib-field")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    field = tree.nodes.find(&.kind.lib_aggregate_field?).not_nil!
    target = tree.resolve(field.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("try")
  end

  it "rejects an old receiver-free Var representation of try" do
    source = "try"
    revision = adamas_try_shape_revision(source, "bare-var-forgery")
    arena = AdamasV2::ArenaId.create(revision, "try-var-forgery")
    node = adamas_try_shape_node(
      revision,
      arena,
      0_i64,
      AdamasV2::SyntaxNodeKind::Var,
      0_i64,
      source.bytesize.to_i64,
      "try",
    )

    error = expect_raises(ArgumentError) do
      AdamasV2.validate_try_prefix_shape_for_spec!(revision, node, [node])
    end
    error.message.not_nil!.should contain("receiver-free try")
  end

  it "rejects an old receiver-free Call representation of try" do
    source = "try(value)"
    revision = adamas_try_shape_revision(source, "bare-call-forgery")
    arena = AdamasV2::ArenaId.create(revision, "try-call-forgery")
    value_start = source.index("value").not_nil!.to_i64
    value = adamas_try_shape_node(
      revision,
      arena,
      0_i64,
      AdamasV2::SyntaxNodeKind::Var,
      value_start,
      source.bytesize.to_i64,
      "value",
    )
    call = adamas_try_shape_node(
      revision,
      arena,
      1_i64,
      AdamasV2::SyntaxNodeKind::Call,
      0_i64,
      source.bytesize.to_i64,
      "try",
      [value.ref],
      AdamasV2::CallForm::ParenthesizedDirect,
      {0_i64, 3_i64},
    )

    error = expect_raises(ArgumentError) do
      AdamasV2.validate_try_prefix_shape_for_spec!(revision, call, [value, call])
    end
    error.message.not_nil!.should contain("receiver-free try")
  end

  it "rejects a low-precedence binary expression forged as the prefix operand" do
    source = "try left + right"
    revision = adamas_try_shape_revision(source, "binary-operand-forgery")
    arena = AdamasV2::ArenaId.create(revision, "try-binary-forgery")
    left_start = source.index("left").not_nil!.to_i64
    right_start = source.index("right").not_nil!.to_i64
    left = adamas_try_shape_node(revision, arena, 0_i64, AdamasV2::SyntaxNodeKind::Var,
      left_start, left_start + 4_i64, "left")
    right = adamas_try_shape_node(revision, arena, 1_i64, AdamasV2::SyntaxNodeKind::Var,
      right_start, source.bytesize.to_i64, "right")
    plus_start = source.index("+").not_nil!.to_i64
    binary = adamas_try_shape_node(
      revision,
      arena,
      2_i64,
      AdamasV2::SyntaxNodeKind::Call,
      left_start,
      source.bytesize.to_i64,
      "+",
      [left.ref, right.ref],
      AdamasV2::CallForm::Operator,
      {plus_start, plus_start + 1_i64},
    )
    prefix = adamas_try_shape_node(
      revision,
      arena,
      3_i64,
      AdamasV2::SyntaxNodeKind::TryPropagation,
      0_i64,
      source.bytesize.to_i64,
      children: [binary.ref],
    )

    error = expect_raises(ArgumentError) do
      AdamasV2.validate_try_prefix_shape_for_spec!(revision, prefix, [left, right, binary, prefix])
    end
    error.message.not_nil!.should contain("TryPropagation requires")
  end

  it "rejects a postfix outside the try operand's opening group" do
    source = "try (value).member"
    revision = adamas_try_shape_revision(source, "group-postfix-forgery")
    arena = AdamasV2::ArenaId.create(revision, "try-group-postfix-forgery")
    group_start = 4_i64
    group_end = 11_i64
    end_byte = source.bytesize.to_i64
    value = adamas_try_shape_node(revision, arena, 0_i64, AdamasV2::SyntaxNodeKind::Var,
      group_start + 1, group_end - 1, "value")
    group = adamas_try_shape_node(revision, arena, 1_i64, AdamasV2::SyntaxNodeKind::ExpressionsParen,
      group_start, group_end, children: [value.ref])
    member = adamas_try_shape_node(revision, arena, 2_i64, AdamasV2::SyntaxNodeKind::Call,
      group_start, end_byte, "member", [group.ref], AdamasV2::CallForm::Receiver, {group_end + 1, end_byte})
    prefix = adamas_try_shape_node(revision, arena, 3_i64, AdamasV2::SyntaxNodeKind::TryPropagation,
      0_i64, end_byte, children: [member.ref])

    error = expect_raises(ArgumentError) do
      AdamasV2.validate_try_prefix_shape_for_spec!(revision, prefix, [value, group, member, prefix])
    end
    error.message.not_nil!.should contain("TryPropagation requires")
  end

  it "rejects a receiver try selector rehomed as a propagation prefix" do
    source = "receiver.try value"
    revision = adamas_try_shape_revision(source, "receiver-selector-rehoming")
    arena = AdamasV2::ArenaId.create(revision, "try-selector-rehoming")
    value_start = source.index("value").not_nil!.to_i64
    operand = adamas_try_shape_node(revision, arena, 0_i64, AdamasV2::SyntaxNodeKind::Var,
      value_start, source.bytesize.to_i64, "value")
    try_start = source.index("try").not_nil!.to_i64
    prefix = adamas_try_shape_node(
      revision,
      arena,
      1_i64,
      AdamasV2::SyntaxNodeKind::TryPropagation,
      try_start,
      source.bytesize.to_i64,
      children: [operand.ref],
    )

    error = expect_raises(ArgumentError) do
      AdamasV2.validate_try_prefix_shape_for_spec!(revision, prefix, [operand, prefix])
    end
    error.message.not_nil!.should contain("TryPropagation requires")
  end

  it "rejects a postfix control node directly forged as the operand" do
    source = "try do_work() if flag"
    revision = adamas_try_shape_revision(source, "postfix-control-forgery")
    arena = AdamasV2::ArenaId.create(revision, "try-postfix-control-forgery")
    call_start = source.index("do_work").not_nil!.to_i64
    call_end = call_start + "do_work()".bytesize.to_i64
    call = adamas_try_shape_node(
      revision,
      arena,
      0_i64,
      AdamasV2::SyntaxNodeKind::Call,
      call_start,
      call_end,
      "do_work",
      call_form: AdamasV2::CallForm::ParenthesizedDirect,
      name_range: {call_start, call_start + "do_work".bytesize.to_i64},
    )
    flag_start = source.index("flag").not_nil!.to_i64
    flag = adamas_try_shape_node(revision, arena, 1_i64, AdamasV2::SyntaxNodeKind::Var,
      flag_start, source.bytesize.to_i64, "flag")
    placeholder = adamas_try_shape_node(revision, arena, 2_i64, AdamasV2::SyntaxNodeKind::NilLiteral,
      source.bytesize.to_i64, source.bytesize.to_i64)
    postfix_if = adamas_try_shape_node(
      revision,
      arena,
      3_i64,
      AdamasV2::SyntaxNodeKind::If,
      call_start,
      source.bytesize.to_i64,
      children: [flag.ref, call.ref, placeholder.ref],
    )
    prefix = adamas_try_shape_node(
      revision,
      arena,
      4_i64,
      AdamasV2::SyntaxNodeKind::TryPropagation,
      0_i64,
      source.bytesize.to_i64,
      children: [postfix_if.ref],
    )

    error = expect_raises(ArgumentError) do
      AdamasV2.validate_try_prefix_shape_for_spec!(revision, prefix, [call, flag, placeholder, postfix_if, prefix])
    end
    error.message.not_nil!.should contain("TryPropagation requires")
  end
end

describe "Experimental Adamas postfix propagation ownership" do
  it "refuses a detached marker and the same arena in Crystal" do
    tree = adamas_try_shape_parse("read()?.value", "detached-propagation").tree.not_nil!
    marker = tree.nodes.find!(&.kind.try_propagation?)
    expect_raises(ArgumentError, /postfix propagation must own/) do
      AdamasV2::SyntaxTree.new(
        tree.revision, tree.arena_id, marker.ref, tree.nodes.first(marker.ref.index.to_i + 1),
        language_profile: AdamasV2::SourceLanguageProfile::ExperimentalAdamas,
      )
    end
    expect_raises(ArgumentError, /TryPropagation requires/) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, tree.nodes)
    end
  end
end
