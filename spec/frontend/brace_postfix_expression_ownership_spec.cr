require "../spec_helper"

private def brace_postfix_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("brace-postfix-ownership", "mem://brace-postfix-ownership/#{label}", "root"),
    source.to_slice
  )
end

private def brace_postfix_parse(source : String, label : String) : AdamasV2::ParseResult
  AdamasV2::Parser.new(brace_postfix_revision(source, label)).parse
end

private def brace_postfix_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def brace_postfix_complete(source : String, label : String) : AdamasV2::ParseResult
  result = brace_postfix_parse(source, label)
  issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{issue}"
  result.issue.should be_nil
  result.tree.should_not be_nil
  result
end

private def brace_postfix_parent(tree : AdamasV2::SyntaxTree, child : AdamasV2::NodeRef) : AdamasV2::SyntaxNode
  tree.nodes.find { |node| node.children.includes?(child) }.not_nil!
end

private def brace_postfix_copy_node(
  node : AdamasV2::SyntaxNode,
  span : AdamasV2::SourceSpan,
  children : Array(AdamasV2::NodeRef),
  header_span : AdamasV2::SourceSpan?,
  end_span : AdamasV2::SourceSpan?,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    span,
    node.name,
    node.value,
    children,
    node.call_form,
    node.name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    end_span,
    node.integer_literal,
    node.block_parameters,
    header_span
  )
end

private def brace_postfix_replace_node(
  tree : AdamasV2::SyntaxTree,
  replacement : AdamasV2::SyntaxNode,
) : AdamasV2::SyntaxTree
  nodes = tree.nodes.map { |node| node.ref == replacement.ref ? replacement : node }
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

private def brace_postfix_rebase_span(
  span : AdamasV2::SourceSpan,
  revision : AdamasV2::SourceRevision,
  shifted_boundary : Int64?,
  boundary_delta : Int64,
) : AdamasV2::SourceSpan
  start_byte = shifted_boundary == span.start_byte ? span.start_byte + boundary_delta : span.start_byte
  end_byte = shifted_boundary == span.end_byte ? span.end_byte + boundary_delta : span.end_byte
  AdamasV2::SourceSpan.new(revision, start_byte, end_byte)
end

private def brace_postfix_rebind_tree(
  tree : AdamasV2::SyntaxTree,
  source : String,
  label : String,
  shifted_boundary : Int64? = nil,
  boundary_delta : Int64 = 0_i64,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, "brace-postfix-rebind-#{label}")
  refs = tree.nodes.map { |node| AdamasV2::NodeRef.new(arena, node.ref.index) }
  nodes = tree.nodes.map do |node|
    span = brace_postfix_rebase_span(node.span, revision, shifted_boundary, boundary_delta)
    children = node.children.map { |child| refs[child.index.to_i32] }
    name_span = node.name_span.try do |value|
      brace_postfix_rebase_span(value, revision, shifted_boundary, boundary_delta)
    end
    end_span = node.end_span.try do |value|
      brace_postfix_rebase_span(value, revision, shifted_boundary, boundary_delta)
    end
    header_span = node.header_span.try do |value|
      brace_postfix_rebase_span(value, revision, shifted_boundary, boundary_delta)
    end
    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(
        parameter.name,
        brace_postfix_rebase_span(parameter.name_span, revision, shifted_boundary, boundary_delta)
      )
    end
    AdamasV2::SyntaxNode.new(
      refs[node.ref.index.to_i32],
      node.kind,
      span,
      node.name,
      node.value,
      children,
      node.call_form,
      name_span,
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      end_span,
      node.integer_literal,
      parameters,
      header_span
    )
  end
  AdamasV2::SyntaxTree.new(revision, arena, refs[tree.root.index.to_i32], nodes)
end

private def brace_postfix_call_block(
  tree : AdamasV2::SyntaxTree,
  revision : AdamasV2::SourceRevision,
  expected_text : String,
) : AdamasV2::SyntaxNode
  tree.nodes.find do |node|
    node.kind.call_with_block? && brace_postfix_text(revision, node.span) == expected_text
  end.not_nil!
end

private def brace_postfix_implicit_call(node : AdamasV2::SyntaxNode) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    AdamasV2::SyntaxNodeKind::Call,
    node.span,
    node.name,
    nil,
    ([] of AdamasV2::NodeRef),
    AdamasV2::CallForm::Implicit,
    node.span,
    false,
    false,
    false,
    nil,
    nil,
    nil,
    ([] of AdamasV2::BlockParameterMetadata),
    nil
  )
end

private def brace_postfix_reindexed_ref(index : Int64, removed_index : Int32) : Int64
  index > removed_index.to_i64 ? index - 1 : index
end

private def brace_postfix_without_visibility(
  tree : AdamasV2::SyntaxTree,
  visibility : AdamasV2::SyntaxNode,
) : AdamasV2::SyntaxTree
  removed_index = visibility.ref.index.to_i32
  method_ref = visibility.children.first
  nodes = [] of AdamasV2::SyntaxNode
  tree.nodes.each_with_index do |node, old_index|
    next if old_index == removed_index

    children = node.children.map do |child|
      replacement = child == visibility.ref ? method_ref : child
      AdamasV2::NodeRef.new(
        tree.arena_id,
        brace_postfix_reindexed_ref(replacement.index, removed_index)
      )
    end
    nodes << AdamasV2::SyntaxNode.new(
      AdamasV2::NodeRef.new(
        tree.arena_id,
        brace_postfix_reindexed_ref(node.ref.index, removed_index)
      ),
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

  root = AdamasV2::NodeRef.new(
    tree.arena_id,
    brace_postfix_reindexed_ref(tree.root.index, removed_index)
  )
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, root, nodes)
end

private def brace_postfix_assert_one_parameter_block!(
  tree : AdamasV2::SyntaxTree,
  revision : AdamasV2::SourceRevision,
  call_block : AdamasV2::SyntaxNode,
  expected_call_text : String,
  expected_block_text : String,
) : AdamasV2::SyntaxNode
  call_block.children.size.should eq(2)
  call = tree.resolve(call_block.children.first)
  block = tree.resolve(call_block.children.last)
  call.kind.call?.should be_true
  call.call_form.should eq(AdamasV2::CallForm::Receiver)
  call.name.should eq("try")
  call.children.size.should eq(1)
  block.kind.block?.should be_true
  block.block_parameters.map(&.name).should eq(["item"])
  brace_postfix_text(revision, call.span).should eq(expected_call_text)
  brace_postfix_text(revision, block.span).should eq(expected_block_text)
  header = block.header_span.not_nil!
  brace_postfix_text(revision, header).should eq("|item|")
  brace_postfix_text(revision, block.block_parameters.first.name_span).should eq("item")
  ending = block.end_span.not_nil!
  brace_postfix_text(revision, ending).should eq("}")
  block.children.size.should eq(1)
  body = tree.resolve(block.children.first)
  body.kind.var?.should be_true
  body.name.should eq("item")
  brace_postfix_text(revision, call_block.span).should eq(expected_call_text + " { |item| item }")
  call_block.name.should be_nil
  call_block.value.should be_nil
  call_block.call_form.should be_nil
  call_block
end

describe "brace postfix expression ownership" do
  it "publishes brace CallWithBlock through Or, assignment RHS, and a nested call argument" do
    source = <<-CRYSTAL
      class BracePostfixOwners
        def logical(input : Bool) : Bool
          input.try { |item| item } || false
        end

        def assign(other : Bool) : Bool
          chosen = other.try { |item| item } || false
          chosen
        end

        def nested(third : Bool) : Bool
          consume(third.try { |item| item } || false)
        end
      end
      CRYSTAL
    result = brace_postfix_complete(source, "or-assign-nested-call")
    tree = result.tree.not_nil!

    {
      "input.try { |item| item } || false" => "input.try { |item| item }",
      "other.try { |item| item } || false" => "other.try { |item| item }",
      "third.try { |item| item } || false" => "third.try { |item| item }",
    }.each do |expected_or_text, expected_call_block_text|
      conditional = tree.nodes.find do |node|
        node.kind.or? && brace_postfix_text(result.revision, node.span) == expected_or_text
      end.not_nil!
      conditional.children.size.should eq(2)
      call_block = tree.resolve(conditional.children.first)
      call_block.kind.call_with_block?.should be_true
      brace_postfix_assert_one_parameter_block!(
        tree,
        result.revision,
        call_block,
        expected_call_block_text.split(" {").first,
        "{ |item| item }"
      )
      brace_postfix_text(result.revision, tree.resolve(conditional.children.last).span).should eq("false")
      brace_postfix_text(result.revision, conditional.span).should eq(expected_or_text)
      brace_postfix_parent(tree, call_block.ref).ref.should eq(conditional.ref)
    end

    assigned_or = tree.nodes.find do |node|
      node.kind.or? && brace_postfix_text(result.revision, node.span).starts_with?("other.try")
    end.not_nil!
    assignment = brace_postfix_parent(tree, assigned_or.ref)
    assignment.kind.assign?.should be_true
    assignment.children.last.should eq(assigned_or.ref)
    target = tree.resolve(assignment.children.first)
    target.kind.var?.should be_true
    target.name.should eq("chosen")
    brace_postfix_text(result.revision, assignment.span).should eq(
      "chosen = other.try { |item| item } || false"
    )

    nested_or = tree.nodes.find do |node|
      node.kind.or? && brace_postfix_text(result.revision, node.span).starts_with?("third.try")
    end.not_nil!
    argument_call = brace_postfix_parent(tree, nested_or.ref)
    argument_call.kind.call?.should be_true
    argument_call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    argument_call.children.should contain(nested_or.ref)
    brace_postfix_text(result.revision, argument_call.span).should eq(
      "consume(third.try { |item| item } || false)"
    )

    rebased = brace_postfix_rebind_tree(tree, source, "unchanged-source")
    rebased_call_block = brace_postfix_call_block(
      rebased,
      rebased.revision,
      "input.try { |item| item }"
    )
    brace_postfix_text(rebased.revision, rebased_call_block.span).should eq("input.try { |item| item }")
    rebased.resolve(rebased_call_block.children.first).kind.call?.should be_true
    rebased.resolve(rebased_call_block.children.last).kind.block?.should be_true
  end

  it "rebinds an Or-owned call block to an equivalent do/end source tree" do
    source = <<-CRYSTAL
      class DoEndForgery
        def value(input : Bool) : Bool
          input.try { |item| item } || false
        end
      end
      CRYSTAL
    result = brace_postfix_complete(source, "do-end-source-forgery")
    tree = result.tree.not_nil!
    call_block = brace_postfix_call_block(tree, result.revision, "input.try { |item| item }")
    block = tree.resolve(call_block.children.last)
    old_close_end = block.span.end_byte
    forged_source = source.sub("{ |item| item } || false", "do|item| item end||false")
    forged_source.bytesize.should eq(source.bytesize)
    forged_source.should contain("input.try do|item| item end||false")

    rebased = brace_postfix_rebind_tree(tree, forged_source, "do-end-rebind", old_close_end, 2_i64)
    rebased.revision.bytes.should eq(forged_source.to_slice)
    rebound_or = rebased.nodes.find do |node|
      node.kind.or? && brace_postfix_text(rebased.revision, node.span) == "input.try do|item| item end||false"
    end.not_nil!
    rebound_or.children.size.should eq(2)
    rebound_call_block = rebased.resolve(rebound_or.children.first)
    rebound_call_block.kind.call_with_block?.should be_true
    rebound_call_block.children.size.should eq(2)
    rebound_call = rebased.resolve(rebound_call_block.children.first)
    rebound_call.kind.call?.should be_true
    rebound_call.name.should eq("try")
    rebound_block = rebased.resolve(rebound_call_block.children.last)
    rebound_block.kind.block?.should be_true
    rebound_block.block_parameters.map(&.name).should eq(["item"])
    rebound_block.children.size.should eq(1)
    rebound_value = rebased.resolve(rebound_block.children.first)
    rebound_value.kind.var?.should be_true
    rebound_value.name.should eq("item")
    brace_postfix_text(rebased.revision, rebound_block.end_span.not_nil!).should eq("end")
    end_start = forged_source.index("end||false").not_nil!.to_i64
    rebound_block.end_span.not_nil!.start_byte.should eq(end_start)
    rebound_block.end_span.not_nil!.end_byte.should eq(end_start + 3)
    rebased.resolve(rebound_or.children.last).kind.bool_literal?.should be_true
  end

  it "rejects a missing brace source and a CallWithBlock clipped before its closing brace" do
    source = <<-CRYSTAL
      class MissingBraceSource
        def value(input : Bool) : Bool
          input.try { |item| item } || false
        end
      end
      CRYSTAL
    result = brace_postfix_complete(source, "missing-brace-source")
    tree = result.tree.not_nil!
    call_block = brace_postfix_call_block(tree, result.revision, "input.try { |item| item }")

    replaced_source = source.sub("{ |item| item }", "( |item| item )")
    replaced_source.bytesize.should eq(source.bytesize)
    expect_raises(ArgumentError) do
      brace_postfix_rebind_tree(tree, replaced_source, "missing-brace-rebind")
    end

    clipped_span = AdamasV2::SourceSpan.new(
      tree.revision,
      call_block.span.start_byte,
      call_block.span.end_byte - 1
    )
    clipped = brace_postfix_copy_node(
      call_block,
      clipped_span,
      call_block.children,
      call_block.header_span,
      call_block.end_span
    )
    expect_raises(ArgumentError) { brace_postfix_replace_node(tree, clipped) }
  end

  it "rejects altered or omitted brace headers while retaining block parameter metadata" do
    source = <<-CRYSTAL
      class BraceHeaderForgery
        def value(input : Bool) : Bool
          input.try { |item| item } || false
        end
      end
      CRYSTAL
    result = brace_postfix_complete(source, "brace-header-forgery")
    tree = result.tree.not_nil!
    call_block = brace_postfix_call_block(tree, result.revision, "input.try { |item| item }")
    block = tree.resolve(call_block.children.last)
    header = block.header_span.not_nil!
    wrong_header = AdamasV2::SourceSpan.new(
      tree.revision,
      header.start_byte + 1,
      header.end_byte
    )
    altered = brace_postfix_copy_node(block, block.span, block.children, wrong_header, block.end_span)
    expect_raises(ArgumentError) { brace_postfix_replace_node(tree, altered) }

    omitted = brace_postfix_copy_node(block, block.span, block.children, nil, block.end_span)
    expect_raises(ArgumentError) { brace_postfix_replace_node(tree, omitted) }
  end

  it "rejects a borrowed brace close and a CallWithBlock moved to the opposite Or child slot" do
    source = <<-CRYSTAL
      class BraceOwnerForgery
        def value(input : Bool, other : Bool) : Bool
          input.try { |item| item } || other.try { |item| item }
        end
      end
      CRYSTAL
    result = brace_postfix_complete(source, "borrowed-close-and-parent-slot")
    tree = result.tree.not_nil!
    call_blocks = tree.nodes.select(&.kind.call_with_block?).sort_by { |node| node.span.start_byte }
    call_blocks.size.should eq(2)
    first_block = tree.resolve(call_blocks.first.children.last)
    second_block = tree.resolve(call_blocks.last.children.last)
    borrowed_close = brace_postfix_copy_node(
      first_block,
      first_block.span,
      first_block.children,
      first_block.header_span,
      second_block.end_span
    )
    expect_raises(ArgumentError) { brace_postfix_replace_node(tree, borrowed_close) }

    conditional = tree.nodes.find(&.kind.or?).not_nil!
    moved = brace_postfix_copy_node(
      conditional,
      conditional.span,
      conditional.children.reverse,
      conditional.header_span,
      conditional.end_span
    )
    expect_raises(ArgumentError) { brace_postfix_replace_node(tree, moved) }
  end

  it "keeps an Or-owned brace block's parameter binding inside the nominal method" do
    source = <<-CRYSTAL
      class BracePostfixParameterBinding
        def choose(input : Bool) : Bool
          input.try { |item| item } || false
        end
      end
      CRYSTAL
    result = brace_postfix_complete(source, "or-block-parameter-binding")
    tree = result.tree.not_nil!
    call_block = brace_postfix_call_block(tree, result.revision, "input.try { |item| item }")
    block = tree.resolve(call_block.children.last)
    body = tree.resolve(block.children.first)
    body.kind.var?.should be_true
    body.name.should eq("item")

    rebased = brace_postfix_rebind_tree(tree, source, "parameter-binding-control")
    rebased_call_block = brace_postfix_call_block(
      rebased,
      rebased.revision,
      "input.try { |item| item }"
    )
    rebased.resolve(rebased.resolve(rebased_call_block.children.last).children.first).kind.var?.should be_true

    expect_raises(ArgumentError) do
      brace_postfix_replace_node(tree, brace_postfix_implicit_call(body))
    end
  end

  it "requires the visibility wrapper for a private nominal method with an Or-owned brace" do
    source = <<-CRYSTAL
      class PrivateBracePostfixOwner
        private def choose(input : Bool) : Bool
          input.try { |item| item } || false
        end
      end
      CRYSTAL
    result = brace_postfix_complete(source, "private-method-owner")
    tree = result.tree.not_nil!
    tree.nodes.any?(&.kind.visibility_modifier?).should be_true
    brace_postfix_call_block(tree, result.revision, "input.try { |item| item }")

    rebased = brace_postfix_rebind_tree(tree, source, "private-owner-control")
    brace_postfix_call_block(rebased, rebased.revision, "input.try { |item| item }")

    visibility = tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    expect_raises(ArgumentError) do
      brace_postfix_without_visibility(tree, visibility)
    end
  end
end
