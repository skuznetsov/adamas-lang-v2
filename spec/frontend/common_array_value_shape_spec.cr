require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def common_array_shape_parse(
  source : String,
  label : String,
) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-array-value", "mem://common-array-value/#{label}", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def common_array_shape_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def common_array_shape_assert_span(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
  expected : String,
) : Nil
  span.validate_for!(revision)
  common_array_shape_text(revision, span).should eq(expected)
end

private def common_array_shape_append_path(
  nodes : Array(AdamasV2::SyntaxNode),
  revision : AdamasV2::SourceRevision,
  arena : AdamasV2::ArenaId,
  start_byte : Int64,
  end_byte : Int64,
  name : String,
) : AdamasV2::NodeRef
  segment_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  path_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64 + 1_i64)
  span = AdamasV2::SourceSpan.new(revision, start_byte, end_byte)
  nodes << AdamasV2::SyntaxNode.new(
    segment_ref,
    AdamasV2::SyntaxNodeKind::PathSegment,
    span,
    name,
    nil,
    [] of AdamasV2::NodeRef
  )
  nodes << AdamasV2::SyntaxNode.new(
    path_ref,
    AdamasV2::SyntaxNodeKind::Path,
    span,
    nil,
    nil,
    [segment_ref]
  )
  path_ref
end

private def common_array_shape_array_fragment(
  source : String,
  label : String,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-array-value-fragment", "mem://common-array-value-fragment/#{label}", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "common-array-value-fragment-#{label}")
  array_start = source.index("[] of Int32").not_nil!.to_i64
  type_start = array_start + "[] of ".bytesize.to_i64
  array_end = array_start + "[] of Int32".bytesize.to_i64
  nodes = [] of AdamasV2::SyntaxNode
  segment_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  path_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  array_ref = AdamasV2::NodeRef.new(arena, 2_i64)
  type_span = AdamasV2::SourceSpan.new(revision, type_start, array_end)
  nodes << AdamasV2::SyntaxNode.new(
    segment_ref,
    AdamasV2::SyntaxNodeKind::PathSegment,
    type_span,
    "Int32",
    nil,
    [] of AdamasV2::NodeRef
  )
  nodes << AdamasV2::SyntaxNode.new(
    path_ref,
    AdamasV2::SyntaxNodeKind::Path,
    type_span,
    nil,
    nil,
    [segment_ref]
  )
  array = AdamasV2::SyntaxNode.new(
    array_ref,
    AdamasV2::SyntaxNodeKind::ArrayLiteral,
    AdamasV2::SourceSpan.new(revision, array_start, array_end),
    nil,
    nil,
    [path_ref]
  )
  nodes << array
  AdamasV2::SyntaxTree.new(revision, arena, array_ref, nodes)
end

private def common_array_shape_forge_direct_postfix(
  fragment : AdamasV2::SyntaxTree,
  form : String,
) : AdamasV2::SyntaxTree
  revision = fragment.revision
  arena = fragment.arena_id
  nodes = fragment.nodes
  array = fragment.resolve(fragment.root)
  array_ref = array.ref
  source_end = revision.byte_size
  parent_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  parent_span = AdamasV2::SourceSpan.new(revision, array.span.start_byte, source_end)

  parent = case form
           when "call"
             AdamasV2::SyntaxNode.new(
               parent_ref,
               AdamasV2::SyntaxNodeKind::Call,
               parent_span,
               "size",
               nil,
               [array_ref],
               AdamasV2::CallForm::Receiver,
               AdamasV2::SourceSpan.new(revision, 12_i64, source_end)
             )
           when "index"
             index_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
             nodes << AdamasV2::SyntaxNode.new(
               index_ref,
               AdamasV2::SyntaxNodeKind::NumberLiteral,
               AdamasV2::SourceSpan.new(revision, 12_i64, 13_i64),
               nil,
               "0",
               [] of AdamasV2::NodeRef,
               integer_literal: AdamasV2::IntegerLiteralPayload.new(
                 "0", 0_i64, AdamasV2::IntegerLiteralKind::Decimal
               )
             )
             parent_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
             AdamasV2::SyntaxNode.new(
               parent_ref,
               AdamasV2::SyntaxNodeKind::Call,
               parent_span,
               "[]",
               nil,
               [array_ref, index_ref],
               AdamasV2::CallForm::IndexRead,
               AdamasV2::SourceSpan.new(revision, array.span.end_byte, array.span.end_byte)
             )
           when "nil?"
             AdamasV2::SyntaxNode.new(
               parent_ref,
               AdamasV2::SyntaxNodeKind::NilPredicate,
               parent_span,
               nil,
               nil,
               [array_ref]
             )
           when "as", "as?"
             target_start = form == "as" ? 15_i64 : 16_i64
             target_ref = common_array_shape_append_path(
               nodes, revision, arena, target_start, target_start + 5_i64, "Int32"
             )
             parent_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
             kind = form == "as" ? AdamasV2::SyntaxNodeKind::Cast : AdamasV2::SyntaxNodeKind::NilableCast
             AdamasV2::SyntaxNode.new(
               parent_ref,
               kind,
               parent_span,
               nil,
               nil,
               [array_ref, target_ref]
             )
           when "ivar"
             AdamasV2::SyntaxNode.new(
               parent_ref,
               AdamasV2::SyntaxNodeKind::ReadInstanceVar,
               parent_span,
               "@field",
               nil,
               [array_ref],
               name_span: AdamasV2::SourceSpan.new(revision, 12_i64, 18_i64)
             )
           else
             raise ArgumentError.new("unknown direct postfix forgery: #{form}")
           end
  nodes << parent
  AdamasV2::SyntaxTree.new(revision, arena, parent_ref, nodes)
end

private def common_array_shape_rebase_revision(
  tree : AdamasV2::SyntaxTree,
  label : String,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, tree.revision.bytes)
  arena = AdamasV2::ArenaId.create(revision, "common-array-value-rebase-#{label}")
  refs = tree.nodes.map { |node| AdamasV2::NodeRef.new(arena, node.ref.index) }
  nodes = tree.nodes.map do |node|
    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(
        parameter.name,
        AdamasV2::SourceSpan.new(revision, parameter.name_span.start_byte, parameter.name_span.end_byte)
      )
    end
    AdamasV2::SyntaxNode.new(
      refs[node.ref.index.to_i32],
      node.kind,
      AdamasV2::SourceSpan.new(revision, node.span.start_byte, node.span.end_byte),
      node.name,
      node.value,
      node.children.map { |child| refs[child.index.to_i32] },
      node.call_form,
      node.name_span.try { |span| AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte) },
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span.try { |span| AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte) },
      node.integer_literal,
      parameters,
      node.header_span.try { |span| AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte) }
    )
  end
  AdamasV2::SyntaxTree.new(revision, arena, refs[tree.root.index.to_i32], nodes)
end

describe "common empty typed-array expression source roles" do
  it "accepts a grouped typed array as an ordinary postfix receiver" do
    source = "([] of Int32).size"
    revision, result = common_array_shape_parse(source, "grouped-receiver")
    issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    result.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{result.status}, issue=#{issue}"
    tree = result.tree.not_nil!
    call = tree.resolve(tree.root)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("size")
    call.call_form.should eq(AdamasV2::CallForm::Receiver)
    common_array_shape_assert_span(revision, call.span, source)

    grouped = tree.resolve(call.children.first)
    grouped.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    common_array_shape_assert_span(revision, grouped.span, "([] of Int32)")
    array = tree.resolve(grouped.children.first)
    array.kind.should eq(AdamasV2::SyntaxNodeKind::ArrayLiteral)
    common_array_shape_assert_span(revision, array.span, "[] of Int32")

    rebased = common_array_shape_rebase_revision(tree, "fresh-source")
    rebased.revision.should_not eq(revision)
    rebased.arena_id.should_not eq(tree.arena_id)
    rebased.resolve(rebased.root).kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    rebased.nodes.each { |node| node.span.validate_for!(rebased.revision) }
  end

  it "admits a direct typed array in an index argument and as a logical operand with exact spans" do
    index_source = "items[[] of Int32]"
    index_revision, index_result = common_array_shape_parse(index_source, "index-argument")
    issue = index_result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    index_result.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{index_result.status}, issue=#{issue}"
    index_tree = index_result.tree.not_nil!
    index = index_tree.resolve(index_tree.root)
    index.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    index.call_form.should eq(AdamasV2::CallForm::IndexRead)
    common_array_shape_assert_span(index_revision, index.span, index_source)
    array_argument = index_tree.resolve(index.children.last)
    array_argument.kind.should eq(AdamasV2::SyntaxNodeKind::ArrayLiteral)
    common_array_shape_assert_span(index_revision, array_argument.span, "[] of Int32")

    logical_source = "[] of Int32 && true"
    logical_revision, logical_result = common_array_shape_parse(logical_source, "and-operand")
    logical_issue = logical_result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    logical_result.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{logical_result.status}, issue=#{logical_issue}"
    logical_tree = logical_result.tree.not_nil!
    and_node = logical_tree.resolve(logical_tree.root)
    and_node.kind.should eq(AdamasV2::SyntaxNodeKind::And)
    common_array_shape_assert_span(logical_revision, and_node.span, logical_source)
    array_operand = logical_tree.resolve(and_node.children.first)
    array_operand.kind.should eq(AdamasV2::SyntaxNodeKind::ArrayLiteral)
    common_array_shape_assert_span(logical_revision, array_operand.span, "[] of Int32")
  end

  it "rejects direct postfix receivers after independently authenticating each array child" do
    [
      {"call", "[] of Int32.size"},
      {"index", "[] of Int32[0]"},
      {"nil?", "[] of Int32.nil?"},
      {"as", "[] of Int32.as(Int32)"},
      {"as?", "[] of Int32.as?(Int32)"},
      {"ivar", "[] of Int32.@field"},
    ].each do |form, source|
      fragment = common_array_shape_array_fragment(source, "direct-#{form}")
      array = fragment.resolve(fragment.root)
      array.kind.should eq(AdamasV2::SyntaxNodeKind::ArrayLiteral), form
      common_array_shape_assert_span(fragment.revision, array.span, "[] of Int32")
      expect_raises(ArgumentError) do
        common_array_shape_forge_direct_postfix(fragment, form)
      end
    end
  end

  it "authenticates logical operator and TYPE ownership instead of trusting node kinds" do
    logical_source = "[] of Int32 && true"
    _revision, logical_result = common_array_shape_parse(logical_source, "logical-control")
    logical_result.status.should eq(AdamasV2::ParseStatus::Complete), logical_result.issue.try(&.message)
    logical_tree = logical_result.tree.not_nil!
    logical_tree.resolve(logical_tree.root).kind.should eq(AdamasV2::SyntaxNodeKind::And)
    common_array_shape_assert_span(logical_tree.revision, logical_tree.resolve(logical_tree.root).span, logical_source)
    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(logical_tree, "wrong-array-logical-operator") do |node|
        if node.kind.and?
          AdamasV2::SyntaxNode.new(
            node.ref,
            AdamasV2::SyntaxNodeKind::Or,
            node.span,
            node.name,
            node.value,
            node.children,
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
        else
          node
        end
      end
    end

    or_source = "[] of Int32 || true"
    _or_revision, or_result = common_array_shape_parse(or_source, "or-control")
    or_result.status.should eq(AdamasV2::ParseStatus::Complete), or_result.issue.try(&.message)
    or_tree = or_result.tree.not_nil!
    or_tree.resolve(or_tree.root).kind.should eq(AdamasV2::SyntaxNodeKind::Or)
    common_array_shape_assert_span(or_tree.revision, or_tree.resolve(or_tree.root).span, or_source)
    rebased_or = SyntaxTreeMutationHelpers.rebase_reachable(or_tree, "rebased-array-or") { |node| node }
    rebased_or.resolve(rebased_or.root).kind.should eq(AdamasV2::SyntaxNodeKind::Or)
    rebased_or.nodes.each { |node| node.span.validate_for!(rebased_or.revision) }
    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(or_tree, "wrong-array-and-operator") do |node|
        if node.kind.or?
          AdamasV2::SyntaxNode.new(
            node.ref,
            AdamasV2::SyntaxNodeKind::And,
            node.span,
            node.name,
            node.value,
            node.children,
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
        else
          node
        end
      end
    end

    array_source = "[] of Int32"
    valid_array = common_array_shape_array_fragment(array_source, "foreign-type-control")
    foreign_revision = AdamasV2::SourceRevision.capture(valid_array.revision.unit, valid_array.revision.bytes)
    foreign_nodes = valid_array.nodes.map do |node|
      if node.kind.path?
        AdamasV2::SyntaxNode.new(
          node.ref,
          node.kind,
          AdamasV2::SourceSpan.new(foreign_revision, node.span.start_byte, node.span.end_byte),
          node.name,
          node.value,
          node.children,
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
      else
        node
      end
    end
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(valid_array.revision, valid_array.arena_id, valid_array.root, foreign_nodes)
    end

    generic_source = "[] of Array(Int32)"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("common-array-widened-type", "mem://common-array-widened-type", "root"),
      generic_source.to_slice
    )
    arena = AdamasV2::ArenaId.create(revision, "common-array-widened-type")
    nodes = [] of AdamasV2::SyntaxNode
    base_path = common_array_shape_append_path(nodes, revision, arena, 6_i64, 11_i64, "Array")
    argument_path = common_array_shape_append_path(nodes, revision, arena, 12_i64, 17_i64, "Int32")
    generic_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    generic = AdamasV2::SyntaxNode.new(
      generic_ref,
      AdamasV2::SyntaxNodeKind::GenericType,
      AdamasV2::SourceSpan.new(revision, 6_i64, 18_i64),
      nil,
      nil,
      [base_path, argument_path]
    )
    nodes << generic

    array_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    nodes << AdamasV2::SyntaxNode.new(
      array_ref,
      AdamasV2::SyntaxNodeKind::ArrayLiteral,
      AdamasV2::SourceSpan.new(revision, 0_i64, generic_source.bytesize.to_i64),
      nil,
      nil,
      [generic_ref]
    )
    generic_array_tree = AdamasV2::SyntaxTree.new(revision, arena, array_ref, nodes)
    generic_array = generic_array_tree.resolve(generic_array_tree.root)
    generic_array.kind.should eq(AdamasV2::SyntaxNodeKind::ArrayLiteral)
    common_array_shape_assert_span(revision, generic_array.span, generic_source)
    generic_type = generic_array_tree.resolve(generic_array.children.first)
    generic_type.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    common_array_shape_assert_span(revision, generic_type.span, "Array(Int32)")
    common_array_shape_assert_span(revision, generic_array_tree.resolve(generic_type.children.first).span, "Array")
    common_array_shape_assert_span(revision, generic_array_tree.resolve(generic_type.children.last).span, "Int32")

    mismatched_nodes = [] of AdamasV2::SyntaxNode
    nested_path = common_array_shape_append_path(mismatched_nodes, revision, arena, 12_i64, 17_i64, "Int32")
    mismatched_array_ref = AdamasV2::NodeRef.new(arena, mismatched_nodes.size.to_i64)
    mismatched_nodes << AdamasV2::SyntaxNode.new(
      mismatched_array_ref,
      AdamasV2::SyntaxNodeKind::ArrayLiteral,
      AdamasV2::SourceSpan.new(revision, 0_i64, generic_source.bytesize.to_i64),
      nil,
      nil,
      [nested_path]
    )
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, arena, mismatched_array_ref, mismatched_nodes)
    end
  end
end
