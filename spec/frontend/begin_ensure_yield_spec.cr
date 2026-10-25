require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def begin_ensure_yield_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("begin-ensure-yield-spec", "mem://begin-ensure-yield/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def begin_ensure_yield_source_only_tree(source : String, label : String) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("begin-ensure-yield-spec", "mem://begin-ensure-yield/#{label}", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "source-only-#{label}")
  root = AdamasV2::NodeRef.new(arena, 0_i64)
  nop = AdamasV2::SyntaxNode.new(
    root,
    AdamasV2::SyntaxNodeKind::Nop,
    AdamasV2::SourceSpan.new(revision, 0_i64, 0_i64),
    nil,
    nil,
    [] of AdamasV2::NodeRef
  )
  AdamasV2::SyntaxTree.new(revision, arena, root, [nop])
end

private def begin_ensure_yield_complete(source : String, label : String) : AdamasV2::ParseResult
  result = begin_ensure_yield_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  result.tree.should_not be_nil
  result
end

private def begin_ensure_yield_copy_node(
  node : AdamasV2::SyntaxNode,
  span : AdamasV2::SourceSpan,
  children : Array(AdamasV2::NodeRef),
  name_span : AdamasV2::SourceSpan?,
  header_span : AdamasV2::SourceSpan?,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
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
    node.end_span,
    node.integer_literal,
    node.block_parameters,
    header_span,
    node.multi_assignment_layout,
    node.external_parameter_name,
    node.float_literal
  )
end

private def begin_ensure_yield_rebuild_reachable(
  tree : AdamasV2::SyntaxTree,
  label : String,
  children : Array(AdamasV2::NodeRef)? = nil,
  span_end_byte : Int64? = nil,
) : AdamasV2::SyntaxTree
  target = tree.nodes.find(&.kind.yield?).not_nil!
  SyntaxTreeMutationHelpers.rebase_reachable(tree, target.ref, label) do |node|
    if node.ref == target.ref
      span = if ending = span_end_byte
               AdamasV2::SourceSpan.new(tree.revision, node.span.start_byte, ending)
             else
               node.span
             end
      begin_ensure_yield_copy_node(node, span, children || node.children, node.name_span, node.header_span)
    else
      node
    end
  end
end

private def begin_ensure_yield_shifted_node(
  node : AdamasV2::SyntaxNode,
  revision : AdamasV2::SourceRevision,
  delta : Int64,
) : AdamasV2::SyntaxNode
  shifted_span = AdamasV2::SourceSpan.new(revision, node.span.start_byte + delta, node.span.end_byte + delta)
  shifted_name_span = node.name_span.try do |span|
    AdamasV2::SourceSpan.new(revision, span.start_byte + delta, span.end_byte + delta)
  end
  shifted_header_span = node.header_span.try do |span|
    AdamasV2::SourceSpan.new(revision, span.start_byte + delta, span.end_byte + delta)
  end
  begin_ensure_yield_copy_node(node, shifted_span, node.children, shifted_name_span, shifted_header_span)
end

private def begin_ensure_yield_not_complete(source : String, label : String) : AdamasV2::ParseResult
  result = begin_ensure_yield_parse(source, label)
  result.status.should_not eq(AdamasV2::ParseStatus::Complete), label
  result.tree.should be_nil
  result
end

private def begin_ensure_yield_unsupported(source : String, label : String) : AdamasV2::ParseResult
  result = begin_ensure_yield_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), label
  result.tree.should be_nil
  result
end

private def begin_ensure_yield_slice(source : String, span : AdamasV2::SourceSpan) : String
  source.byte_slice(span.start_byte.to_i32, (span.end_byte - span.start_byte).to_i32)
end

private def begin_ensure_yield_body_statements(
  tree : AdamasV2::SyntaxTree,
  body : AdamasV2::SyntaxNode,
) : Array(AdamasV2::SyntaxNode)
  if body.kind.method_body?
    body.children.map { |reference| tree.resolve(reference) }.flat_map do |node|
      if node.kind.expressions?
        node.children.map { |reference| tree.resolve(reference) }
      else
        [node]
      end
    end
  elsif body.kind.expressions?
    body.children.map { |reference| tree.resolve(reference) }
  else
    [body]
  end
end

private def begin_ensure_yield_assert_body_span(
  source : String,
  tree : AdamasV2::SyntaxTree,
  body : AdamasV2::SyntaxNode,
) : Array(AdamasV2::SyntaxNode)
  statements = begin_ensure_yield_body_statements(tree, body)
  statements.should_not be_empty
  body.span.start_byte.should eq(statements.first.span.start_byte)
  body.span.end_byte.should eq(statements.last.span.end_byte)
  if body.kind.expressions?
    body.children.size.should eq(statements.size)
  else
    statements.size.should eq(1)
  end
  begin_ensure_yield_slice(source, body.span).should eq(source.byte_slice(
    statements.first.span.start_byte.to_i32,
    (statements.last.span.end_byte - statements.first.span.start_byte).to_i32
  ))
  statements
end

private def begin_ensure_yield_assert_leaf(source : String, node : AdamasV2::SyntaxNode, spelling : String) : Nil
  node.kind.should eq(AdamasV2::SyntaxNodeKind::Yield)
  begin_ensure_yield_slice(source, node.span).should eq(spelling)
  node.children.should be_empty
  node.name.should be_nil
  node.value.should be_nil
  node.name_span.should be_nil
  node.header_span.should be_nil
  node.end_span.should be_nil
  node.integer_literal.should be_nil
  node.block_parameters.should be_empty
  node.call_form.should be_nil
  node.path_is_absolute.should be_false
  node.is_struct.should be_false
  node.is_abstract.should be_false
  node.visibility.should be_nil
end

private def begin_ensure_yield_ancestors(
  tree : AdamasV2::SyntaxTree,
  node : AdamasV2::SyntaxNode,
) : Array(AdamasV2::SyntaxNode)
  ancestors = [] of AdamasV2::SyntaxNode
  child = node.ref
  loop do
    parent = tree.nodes.find { |candidate| candidate.children.any? { |reference| reference == child } }
    break unless parent
    ancestors << parent
    child = parent.ref
  end
  ancestors
end

private def begin_ensure_yield_assert_arguments(
  source : String,
  tree : AdamasV2::SyntaxTree,
  node : AdamasV2::SyntaxNode,
  spelling : String,
  expected_arguments : Array(String),
) : Nil
  node.kind.should eq(AdamasV2::SyntaxNodeKind::Yield)
  begin_ensure_yield_slice(source, node.span).should eq(spelling)
  keyword = node.header_span.not_nil!
  begin_ensure_yield_slice(source, keyword).should eq("yield")
  node.span.start_byte.should eq(keyword.start_byte)
  ending = node.end_span.not_nil!
  begin_ensure_yield_slice(source, ending).should eq(")")
  node.span.end_byte.should eq(ending.end_byte)
  node.children.map { |reference| begin_ensure_yield_slice(source, tree.resolve(reference).span) }.should eq(expected_arguments)
end

private def begin_ensure_yield_assert_command_arguments(
  source : String,
  tree : AdamasV2::SyntaxTree,
  node : AdamasV2::SyntaxNode,
  spelling : String,
  expected_arguments : Array(String),
) : Nil
  node.kind.should eq(AdamasV2::SyntaxNodeKind::Yield)
  begin_ensure_yield_slice(source, node.span).should eq(spelling)
  keyword = node.header_span.not_nil!
  begin_ensure_yield_slice(source, keyword).should eq("yield")
  node.span.start_byte.should eq(keyword.start_byte)
  node.end_span.should be_nil
  node.children.map { |reference| begin_ensure_yield_slice(source, tree.resolve(reference).span) }.should eq(expected_arguments)
  node.span.end_byte.should eq(tree.resolve(node.children.last).span.end_byte)
end

private def begin_ensure_yield_assert_begin_ensure(
  source : String,
  tree : AdamasV2::SyntaxTree,
  begin_node : AdamasV2::SyntaxNode,
) : Tuple(AdamasV2::SyntaxNode, AdamasV2::SyntaxNode, Array(AdamasV2::SyntaxNode), Array(AdamasV2::SyntaxNode))
  begin_node.kind.should eq(AdamasV2::SyntaxNodeKind::ExceptionHandler)
  begin_node.children.size.should eq(2)
  begin_header = begin_node.header_span.not_nil!
  begin_ensure_yield_slice(source, begin_header).should eq("begin")
  begin_node.span.start_byte.should eq(begin_header.start_byte)
  ending = begin_node.end_span.not_nil!
  begin_ensure_yield_slice(source, ending).should eq("end")
  begin_node.span.end_byte.should eq(ending.end_byte)

  protected_body = tree.resolve(begin_node.children[0])
  ensure_arm = tree.resolve(begin_node.children[1])
  ensure_arm.kind.should eq(AdamasV2::SyntaxNodeKind::ExceptionEnsureArm)
  ensure_arm.children.size.should eq(1)
  ensure_arm.end_span.should be_nil
  ensure_header = ensure_arm.header_span.not_nil!
  begin_ensure_yield_slice(source, ensure_header).should eq("ensure")
  ensure_arm.span.start_byte.should eq(ensure_header.start_byte)
  cleanup_body = tree.resolve(ensure_arm.children.first)
  ensure_arm.span.end_byte.should eq(cleanup_body.span.end_byte)

  protected_statements = begin_ensure_yield_assert_body_span(source, tree, protected_body)
  cleanup_statements = begin_ensure_yield_assert_body_span(source, tree, cleanup_body)
  protected_body.span.start_byte.should be >= begin_header.end_byte
  protected_body.span.end_byte.should be <= ensure_header.start_byte
  cleanup_body.span.start_byte.should be >= ensure_header.end_byte
  cleanup_body.span.end_byte.should be <= ending.start_byte
  begin_node.span.validate_for!(tree.revision)
  begin_ensure_yield_slice(source, begin_node.span).should start_with("begin")
  begin_ensure_yield_slice(source, begin_node.span).should end_with("end")
  {protected_body, ensure_arm, protected_statements, cleanup_statements}
end

private def begin_ensure_yield_rebase_tree(
  tree : AdamasV2::SyntaxTree,
  source : String,
  label : String,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, label)
  nodes = tree.nodes.map do |node|
    ref = AdamasV2::NodeRef.new(arena, node.ref.index)
    children = node.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
    AdamasV2::SyntaxNode.new(
      ref,
      node.kind,
      AdamasV2::SourceSpan.new(revision, node.span.start_byte, node.span.end_byte),
      node.name,
      node.value,
      children,
      node.call_form,
      node.name_span.try { |span| AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte) },
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span.try { |span| AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte) },
      node.integer_literal,
      node.block_parameters.map do |parameter|
        AdamasV2::BlockParameterMetadata.new(
          parameter.name,
          AdamasV2::SourceSpan.new(revision, parameter.name_span.start_byte, parameter.name_span.end_byte)
        )
      end,
      node.header_span.try { |span| AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte) }
    )
  end

  root = AdamasV2::NodeRef.new(arena, tree.root.index)
  AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
end

private def begin_ensure_yield_rebase_call_as_yield(
  tree : AdamasV2::SyntaxTree,
  source : String,
  label : String,
  spelling : String,
  expected_slice : String = "yield",
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, label)
  original_source = String.new(tree.revision.bytes)
  target = tree.nodes.find do |node|
    node.kind.call? && node.children.empty? &&
      begin_ensure_yield_slice(original_source, node.span) == spelling
  end.not_nil!
  begin_ensure_yield_slice(source, target.span).should eq(expected_slice)

  nodes = tree.nodes.map do |node|
    ref = AdamasV2::NodeRef.new(arena, node.ref.index)
    span = AdamasV2::SourceSpan.new(revision, node.span.start_byte, node.span.end_byte)
    if node.ref == target.ref
      AdamasV2::SyntaxNode.new(ref, AdamasV2::SyntaxNodeKind::Yield, span, nil, nil, [] of AdamasV2::NodeRef)
    else
      children = node.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
      AdamasV2::SyntaxNode.new(
        ref,
        node.kind,
        span,
        node.name,
        node.value,
        children,
        node.call_form,
        node.name_span.try { |value| AdamasV2::SourceSpan.new(revision, value.start_byte, value.end_byte) },
        node.path_is_absolute,
        node.is_struct,
        node.is_abstract,
        node.visibility,
        node.end_span.try { |value| AdamasV2::SourceSpan.new(revision, value.start_byte, value.end_byte) },
        node.integer_literal,
        node.block_parameters.map do |parameter|
          AdamasV2::BlockParameterMetadata.new(
            parameter.name,
            AdamasV2::SourceSpan.new(revision, parameter.name_span.start_byte, parameter.name_span.end_byte)
          )
        end,
        node.header_span.try { |value| AdamasV2::SourceSpan.new(revision, value.start_byte, value.end_byte) }
      )
    end
  end
  root = AdamasV2::NodeRef.new(arena, tree.root.index)
  AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
end

private def begin_ensure_yield_rebase_call_as_parenthesized_return(
  tree : AdamasV2::SyntaxTree,
  source : String,
  label : String,
  spelling : String,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, label)
  original_source = String.new(tree.revision.bytes)
  target = tree.nodes.find do |node|
    node.kind.call? && node.children.empty? &&
      begin_ensure_yield_slice(original_source, node.span) == spelling
  end.not_nil!
  begin_ensure_yield_slice(source, target.span).should eq("(xeturn)")

  target_index = target.ref.index.to_i32
  tree.root.index.to_i32.should be > target_index
  inserted_return_index = target_index.to_i64
  shifted_root_index = tree.root.index.to_i64 + 1
  inserted_return_ref = AdamasV2::NodeRef.new(arena, inserted_return_index)
  nodes = [] of AdamasV2::SyntaxNode

  tree.nodes.each do |node|
    if node.ref == target.ref
      nodes << AdamasV2::SyntaxNode.new(
        inserted_return_ref,
        AdamasV2::SyntaxNodeKind::Return,
        AdamasV2::SourceSpan.new(revision, target.span.start_byte + 1, target.span.end_byte - 1),
        nil,
        nil,
        [] of AdamasV2::NodeRef
      )
    end

    index = node.ref.index.to_i32
    rebased_index = index < target_index ? index.to_i64 : index.to_i64 + 1
    ref = AdamasV2::NodeRef.new(arena, rebased_index)
    span = AdamasV2::SourceSpan.new(revision, node.span.start_byte, node.span.end_byte)
    if node.ref == target.ref
      nodes << AdamasV2::SyntaxNode.new(
        ref,
        AdamasV2::SyntaxNodeKind::ExpressionsParen,
        span,
        nil,
        nil,
        [inserted_return_ref]
      )
    else
      children = node.children.map do |child|
        child_index = child.index.to_i32
        AdamasV2::NodeRef.new(arena, child_index < target_index ? child_index.to_i64 : child_index.to_i64 + 1)
      end
      nodes << AdamasV2::SyntaxNode.new(
        ref,
        node.kind,
        span,
        node.name,
        node.value,
        children,
        node.call_form,
        node.name_span.try { |value| AdamasV2::SourceSpan.new(revision, value.start_byte, value.end_byte) },
        node.path_is_absolute,
        node.is_struct,
        node.is_abstract,
        node.visibility,
        node.end_span.try { |value| AdamasV2::SourceSpan.new(revision, value.start_byte, value.end_byte) },
        node.integer_literal,
        node.block_parameters.map do |parameter|
          AdamasV2::BlockParameterMetadata.new(
            parameter.name,
            AdamasV2::SourceSpan.new(revision, parameter.name_span.start_byte, parameter.name_span.end_byte)
          )
        end,
        node.header_span.try { |value| AdamasV2::SourceSpan.new(revision, value.start_byte, value.end_byte) }
      )
    end
  end

  root = AdamasV2::NodeRef.new(arena, shifted_root_index)
  AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
end

private def begin_ensure_yield_rebuild_children(
  tree : AdamasV2::SyntaxTree,
  label : String,
  child_indexes : Hash(Int32, Array(Int32)),
) : AdamasV2::SyntaxTree
  arena = AdamasV2::ArenaId.create(tree.revision, label)
  refs = {} of Int32 => AdamasV2::NodeRef
  tree.nodes.each do |node|
    refs[node.ref.index.to_i32] = AdamasV2::NodeRef.new(arena, node.ref.index)
  end
  nodes = tree.nodes.map do |node|
    children = if indexes = child_indexes[node.ref.index.to_i32]?
                 indexes.map { |index| refs[index] }
               else
                 node.children.map { |child| refs[child.index.to_i32] }
               end
    AdamasV2::SyntaxNode.new(
      refs[node.ref.index.to_i32],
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
  AdamasV2::SyntaxTree.new(tree.revision, arena, refs[tree.root.index.to_i32], nodes)
end

private def begin_ensure_yield_rebuild_node(
  tree : AdamasV2::SyntaxTree,
  label : String,
  child_indexes : Array(Int32)? = nil,
  span_start_delta : Int64 = 0_i64,
  span_end_delta : Int64 = 0_i64,
  erase_header_span : Bool = false,
  erase_end_span : Bool = false,
) : AdamasV2::SyntaxTree
  target = tree.nodes.find(&.kind.yield?).not_nil!
  arena = AdamasV2::ArenaId.create(tree.revision, label)
  refs = {} of Int32 => AdamasV2::NodeRef
  tree.nodes.each do |node|
    refs[node.ref.index.to_i32] = AdamasV2::NodeRef.new(arena, node.ref.index)
  end
  nodes = tree.nodes.map do |node|
    indexes = if node.ref == target.ref && child_indexes
                child_indexes
              else
                node.children.map(&.index.to_i32)
              end
    children = indexes.map { |index| refs[index] }
    span = if node.ref == target.ref
             AdamasV2::SourceSpan.new(
               tree.revision,
               node.span.start_byte + span_start_delta,
               node.span.end_byte + span_end_delta
             )
           else
             node.span
           end
    header_span = if node.ref == target.ref && erase_header_span
                    nil
                  else
                    node.header_span
                  end
    end_span = if node.ref == target.ref && erase_end_span
                 nil
               else
                 node.end_span
               end
    AdamasV2::SyntaxNode.new(
      refs[node.ref.index.to_i32],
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
  AdamasV2::SyntaxTree.new(tree.revision, arena, refs[tree.root.index.to_i32], nodes)
end

private def begin_ensure_yield_replace_equal(source : String, old : String, replacement : String) : String
  old.bytesize.should eq(replacement.bytesize)
  offset = source.index(old).not_nil!.to_i
  source.byte_slice(0, offset) + replacement + source.byte_slice(offset + old.bytesize, source.bytesize - offset - old.bytesize)
end

describe "bare yield and explicit begin/ensure" do
  it "admits bare yield as an ordinary expression in If, assignment, and callback positions" do
    sources = {
      "yield-inside-if" => <<-CRYSTAL,
        class NestedYield
          def run
            if condition
              yield
            end
          end
        end
        CRYSTAL
      "yield-as-assigned-value" => <<-CRYSTAL,
        class AssignedYield
          def run
            result = yield
          end
        end
        CRYSTAL
      "yield-inside-callback" => <<-CRYSTAL,
        class CallbackYield
          def run
            invoke do
              yield
            end
          end
        end
        CRYSTAL
    }

    sources.each do |label, source|
      result = begin_ensure_yield_complete(source, label)
      tree = result.tree.not_nil!
      yielded_nodes = tree.nodes.select(&.kind.yield?)
      yielded_nodes.size.should eq(1)
      yielded = yielded_nodes.first
      begin_ensure_yield_assert_leaf(source, yielded, "yield")
      ancestors = begin_ensure_yield_ancestors(tree, yielded)
      case label
      when "yield-inside-if"
        ancestors.any?(&.kind.if?).should be_true
      when "yield-as-assigned-value"
        ancestors.any?(&.kind.assign?).should be_true
      when "yield-inside-callback"
        ancestors.any?(&.kind.call_with_block?).should be_true
      else
        fail "unexpected Yield fixture #{label}"
      end
    end
  end

  it "binds an explicit ensure handler as the direct body expression of a nested If" do
    source = <<-CRYSTAL
      class NestedBegin
        def run
          if condition
            begin
              prepare
            ensure
              cleanup
            end
          end
        end
      end
      CRYSTAL

    result = begin_ensure_yield_complete(source, "begin-expression-inside-if")
    tree = result.tree.not_nil!
    conditional = tree.nodes.find(&.kind.if?).not_nil!
    conditional.children.size.should eq(3)
    tree.resolve(conditional.children.first).name.should eq("condition")
    handler = tree.nodes.find(&.kind.exception_handler?).not_nil!
    if_body = tree.resolve(conditional.children[1])
    if_body.ref.should eq(handler.ref)
    if_body.kind.should eq(AdamasV2::SyntaxNodeKind::ExceptionHandler)
    else_body = tree.resolve(conditional.children[2])
    else_body.kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
    begin_ensure_yield_slice(source, if_body.span).should start_with("begin")
    begin_ensure_yield_slice(source, if_body.span).should end_with("end")

    _, _, protected_statements, cleanup_statements =
      begin_ensure_yield_assert_begin_ensure(source, tree, handler)
    protected_statements.map(&.name).should eq(["prepare"])
    cleanup_statements.map(&.name).should eq(["cleanup"])
  end

  it "admits bare yield in an ordinary method without a block formal" do
    source = <<-CRYSTAL
      class YieldWithoutFormal
        def run
          yield
        end
      end
      CRYSTAL

    result = begin_ensure_yield_complete(source, "ordinary-bare-yield")
    tree = result.tree.not_nil!
    method_body = tree.nodes.find(&.kind.method_body?).not_nil!
    statements = begin_ensure_yield_body_statements(tree, method_body)
    statements.size.should eq(1)
    begin_ensure_yield_assert_leaf(source, statements.first, "yield")
    tree.nodes.count(&.kind.yield?).should eq(1)
  end

  it "admits bare yield with the target anonymous typed block formal" do
    source = <<-CRYSTAL
      class Mutex
        def synchronize(& : -> _)
          yield
        end
      end
      CRYSTAL

    result = begin_ensure_yield_complete(source, "target-anonymous-block-yield")
    tree = result.tree.not_nil!
    method_body = tree.nodes.find(&.kind.method_body?).not_nil!
    statements = begin_ensure_yield_body_statements(tree, method_body)
    statements.size.should eq(1)
    begin_ensure_yield_assert_leaf(source, statements.first, "yield")
    tree.nodes.none? { |node| node.kind.var? && node.name == "yield" }.should be_true
  end

  it "parses a leading parenthesized yield through the ordinary logical expression grammar" do
    source = <<-CRYSTAL
      class YieldLogicalOperand
        def run
          yield(1) && ready
        end
      end
      CRYSTAL

    result = begin_ensure_yield_complete(source, "yield-leading-logical-operand")
    tree = result.tree.not_nil!
    logical = tree.nodes.find(&.kind.and?).not_nil!
    yielded = tree.resolve(logical.children.first)
    yielded.kind.should eq(AdamasV2::SyntaxNodeKind::Yield)
    yielded.children.size.should eq(1)
    tree.resolve(yielded.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    begin_ensure_yield_slice(source, yielded.span).should eq("yield(1)")
    begin_ensure_yield_slice(source, yielded.header_span.not_nil!).should eq("yield")
  end

  it "preserves ordinary postfix and infix continuations after bare yield" do
    expressions = {
      "postfix-if"     => "yield if ready",
      "postfix-unless" => "yield unless ready",
      "logical-and"    => "yield && ready",
      "logical-or"     => "yield || ready",
      "receiver"       => "yield.to_s",
      "index"          => "yield[0]",
      "multiply"       => "yield * values",
      "add"            => "yield + 1",
      "subtract"       => "yield - 1",
    }

    failures = [] of String
    expressions.each do |label, expression|
      source = "class YieldContinuations\n  def run\n    #{expression}\n  end\nend\n"
      begin
        result = begin_ensure_yield_complete(source, "yield-#{label}")
        tree = result.tree.not_nil!
        yields = tree.nodes.select(&.kind.yield?)
        yields.size.should eq(1), label
        begin_ensure_yield_slice(source, yields.first.span).should eq("yield")
        yields.first.children.should be_empty

        case label
        when "postfix-if"
          tree.nodes.any?(&.kind.if?).should be_true
        when "postfix-unless"
          tree.nodes.any?(&.kind.unless?).should be_true
        when "logical-and"
          tree.nodes.any?(&.kind.and?).should be_true
        when "logical-or"
          tree.nodes.any?(&.kind.or?).should be_true
        when "receiver"
          tree.nodes.any? { |node| node.kind.call? && node.name == "to_s" }.should be_true
        when "index"
          tree.nodes.any? { |node| node.kind.call? && node.call_form == AdamasV2::CallForm::IndexRead }.should be_true
        when "multiply", "add", "subtract"
          expected_name = {"multiply" => "*", "add" => "+", "subtract" => "-"}[label]
          operator = tree.nodes.find do |node|
            node.kind.call? && node.call_form == AdamasV2::CallForm::Operator && node.name == expected_name
          end.not_nil!
          operator.children.size.should eq(2)
          tree.resolve(operator.children.first).kind.yield?.should be_true
          begin_ensure_yield_slice(source, operator.span).should eq(expression)
        end
      rescue error : ArgumentError
        failures << "#{label}: #{error.message}"
      end
    end
    fail failures.join("\n") unless failures.empty?
  end

  it "preserves positional Yield arguments and their nested delimiters" do
    source = <<-CRYSTAL
      class YieldForwarder
        def forward
          sink(yield(first(1, 2), second), third)
          yield(yield(3), 4,)
        end
      end
      CRYSTAL

    result = begin_ensure_yield_complete(source, "yield-positional-arguments")
    tree = result.tree.not_nil!
    yielded_nodes = tree.nodes.select(&.kind.yield?)
    yielded_nodes.size.should eq(3)

    nested_call_yield = yielded_nodes.find { |node| begin_ensure_yield_slice(source, node.span) == "yield(first(1, 2), second)" }.not_nil!
    begin_ensure_yield_assert_arguments(source, tree, nested_call_yield, "yield(first(1, 2), second)", ["first(1, 2)", "second"])
    begin_ensure_yield_ancestors(tree, nested_call_yield).any? { |node| node.kind.call? && node.name == "sink" }.should be_true

    nested_yield = yielded_nodes.find { |node| begin_ensure_yield_slice(source, node.span) == "yield(yield(3), 4,)" }.not_nil!
    begin_ensure_yield_assert_arguments(source, tree, nested_yield, "yield(yield(3), 4,)", ["yield(3)", "4"])
    inner_yield = yielded_nodes.find { |node| begin_ensure_yield_slice(source, node.span) == "yield(3)" }.not_nil!
    begin_ensure_yield_assert_arguments(source, tree, inner_yield, "yield(3)", ["3"])
  end

  it "parses same-line command Yield arguments with the shared expression grammar" do
    source = "class YieldCommandGrammar\n" +
             "  def run(node, ready, first, second)\n" +
             "    yield first, second\n" +
             "    yield -node\n" +
             "    yield +node\n" +
             "    yield !ready\n" +
             "    yield consume(Array(Int32).new, node.value(1))\n" +
             "    yield first,\n" +
             "      second\n" +
             "    yield (node)\n" +
             "    yield -1\n" +
             "    yield +1\n" +
             "    yield +\"value\"\n" +
             "    yield not ready\n" +
             "    yield [0]\n" +
             "    yield node = 1\n" +
             "    yield node if ready\n" +
             "    yield node + second\n" +
             "  end\n" +
             "end\n"

    result = begin_ensure_yield_complete(source, "command-yield-expression-grammar")
    tree = result.tree.not_nil!
    yields = tree.nodes.select(&.kind.yield?).sort_by(&.span.start_byte)
    yields.size.should eq(15)

    begin_ensure_yield_assert_command_arguments(source, tree, yields[0], "yield first, second", ["first", "second"])
    begin_ensure_yield_assert_command_arguments(source, tree, yields[1], "yield -node", ["-node"])
    minus = tree.resolve(yields[1].children.first)
    minus.kind.call?.should be_true
    minus.call_form.should eq(AdamasV2::CallForm::Operator)
    minus.name.should eq("-")
    minus.children.size.should eq(1)
    tree.resolve(minus.children.first).name.should eq("node")

    begin_ensure_yield_assert_command_arguments(source, tree, yields[2], "yield +node", ["+node"])
    plus = tree.resolve(yields[2].children.first)
    plus.kind.call?.should be_true
    plus.call_form.should eq(AdamasV2::CallForm::Operator)
    plus.name.should eq("+")
    tree.resolve(plus.children.first).name.should eq("node")

    begin_ensure_yield_assert_command_arguments(source, tree, yields[3], "yield !ready", ["!ready"])
    bang = tree.resolve(yields[3].children.first)
    bang.kind.should eq(AdamasV2::SyntaxNodeKind::Not)
    tree.resolve(bang.children.first).name.should eq("ready")

    begin_ensure_yield_assert_command_arguments(
      source,
      tree,
      yields[4],
      "yield consume(Array(Int32).new, node.value(1))",
      ["consume(Array(Int32).new, node.value(1))"]
    )
    begin_ensure_yield_assert_command_arguments(source, tree, yields[5], "yield first,\n      second", ["first", "second"])

    grouped = yields[6]
    begin_ensure_yield_slice(source, grouped.span).should eq("yield (node)")
    begin_ensure_yield_slice(source, grouped.header_span.not_nil!).should eq("yield")
    grouped.end_span.should be_nil
    grouped.children.size.should eq(1)

    begin_ensure_yield_assert_command_arguments(source, tree, yields[7], "yield -1", ["-1"])
    tree.resolve(yields[7].children.first).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    begin_ensure_yield_assert_command_arguments(source, tree, yields[8], "yield +1", ["+1"])
    tree.resolve(yields[8].children.first).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    begin_ensure_yield_assert_command_arguments(source, tree, yields[9], "yield +\"value\"", ["+\"value\""])
    signed_string = tree.resolve(yields[9].children.first)
    signed_string.kind.call?.should be_true
    signed_string.call_form.should eq(AdamasV2::CallForm::Operator)
    signed_string.name.should eq("+")
    tree.resolve(signed_string.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::StringLiteral)
    begin_ensure_yield_assert_command_arguments(source, tree, yields[10], "yield not ready", ["not ready"])
    not_call = tree.resolve(yields[10].children.first)
    not_call.kind.call?.should be_true
    not_call.name.should eq("not")
    not_call.children.size.should eq(1)
    tree.resolve(not_call.children.first).name.should eq("ready")
    begin_ensure_yield_assert_command_arguments(source, tree, yields[11], "yield [0]", ["[0]"])
    array = tree.resolve(yields[11].children.first)
    array.kind.should eq(AdamasV2::SyntaxNodeKind::NonemptyArrayLiteral)
    array.children.size.should eq(1)
    tree.resolve(array.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)

    assignment = yields[12]
    begin_ensure_yield_slice(source, assignment.span).should eq("yield node = 1")
    assignment.children.size.should eq(1)
    tree.resolve(assignment.children.first).kind.assign?.should be_true
    begin_ensure_yield_slice(source, assignment.header_span.not_nil!).should eq("yield")
    assignment.end_span.should be_nil

    postfix = yields[13]
    begin_ensure_yield_slice(source, postfix.span).should eq("yield node")
    postfix.end_span.should be_nil
    begin_ensure_yield_ancestors(tree, postfix).any?(&.kind.if?).should be_true

    binary = yields[14]
    begin_ensure_yield_assert_command_arguments(source, tree, binary, "yield node + second", ["node + second"])
    addition = tree.resolve(binary.children.first)
    addition.kind.call?.should be_true
    addition.call_form.should eq(AdamasV2::CallForm::Operator)
    addition.name.should eq("+")
    addition.children.size.should eq(2)
    tree.resolve(addition.children[0]).name.should eq("node")
    tree.resolve(addition.children[1]).name.should eq("second")
  end

  it "keeps a later-line command candidate separate and preserves spaced infix operators" do
    source = "class YieldCommandBoundaries\n" +
             "  def run(node)\n" +
             "    yield\n" +
             "    node\n" +
             "    yield - node\n" +
             "    yield + node\n" +
             "  end\n" +
             "end\n"
    tree = begin_ensure_yield_complete(source, "command-yield-line-and-operator-boundaries").tree.not_nil!
    body = tree.nodes.find(&.kind.method_body?).not_nil!
    statements = begin_ensure_yield_body_statements(tree, body)
    statements.size.should eq(4)
    begin_ensure_yield_assert_leaf(source, statements[0], "yield")
    begin_ensure_yield_slice(source, statements[1].span).should eq("node")

    ["-", "+"].each do |operator_name|
      operator = tree.nodes.find do |node|
        node.kind.call? && node.call_form == AdamasV2::CallForm::Operator && node.name == operator_name
      end.not_nil!
      begin_ensure_yield_slice(source, operator.span).should eq("yield #{operator_name} node")
      operator.children.size.should eq(2)
      tree.resolve(operator.children.first).kind.yield?.should be_true
      tree.resolve(operator.children.first).children.should be_empty
      begin_ensure_yield_slice(source, tree.resolve(operator.children.last).span).should eq("node")
    end
  end

  it "admits positional Yield syntax at root, in a free method, and inside a typed Proc" do
    root_source = "yield(1, 2)\n"
    root_tree = begin_ensure_yield_complete(root_source, "root-yield-arguments").tree.not_nil!
    root_yield = root_tree.nodes.find(&.kind.yield?).not_nil!
    begin_ensure_yield_assert_arguments(root_source, root_tree, root_yield, "yield(1, 2)", ["1", "2"])

    method_source = "def run\n  yield(3)\nend\n"
    method_tree = begin_ensure_yield_complete(method_source, "free-method-yield-arguments").tree.not_nil!
    method_yield = method_tree.nodes.find(&.kind.yield?).not_nil!
    begin_ensure_yield_assert_arguments(method_source, method_tree, method_yield, "yield(3)", ["3"])

    proc_source = <<-CRYSTAL
      class TypedProcYield
        def run
          ->(item : Int32) { yield(item, 4) }
        end
      end
      CRYSTAL
    proc_tree = begin_ensure_yield_complete(proc_source, "typed-proc-yield-arguments").tree.not_nil!
    proc_yield = proc_tree.nodes.find(&.kind.yield?).not_nil!
    begin_ensure_yield_assert_arguments(proc_source, proc_tree, proc_yield, "yield(item, 4)", ["item", "4"])
    begin_ensure_yield_ancestors(proc_tree, proc_yield).any? { |node| node.kind.to_s == "ProcLiteral" }.should be_true
  end

  it "authenticates empty and multiline positional lists with comments and trailing commas" do
    source = <<-CRYSTAL
      class YieldLayout
        def run
          yield()
          yield(
            # comments and newlines are delimiter trivia
            first(1, 2),
            second,
          )
        end
      end
      CRYSTAL

    result = begin_ensure_yield_complete(source, "yield-empty-and-multiline-layout")
    tree = result.tree.not_nil!
    yields = tree.nodes.select(&.kind.yield?).sort_by(&.span.start_byte)
    yields.size.should eq(2)
    begin_ensure_yield_assert_arguments(source, tree, yields[0], "yield()", [] of String)
    begin_ensure_yield_assert_arguments(source, tree, yields[1], "yield(\n      # comments and newlines are delimiter trivia\n      first(1, 2),\n      second,\n    )", ["first(1, 2)", "second"])
  end

  it "keeps named, block, and splat Yield argument forms outside the positional slice" do
    sources = {
      "named" => "class UnsupportedYieldArgs\n  def run\n    yield(value: 1)\n  end\nend\n",
      "block" => "class UnsupportedYieldArgs\n  def run\n    yield(&callback)\n  end\nend\n",
      "splat" => "class UnsupportedYieldArgs\n  def run\n    yield(*values)\n  end\nend\n",
    }

    sources.each do |label, source|
      begin_ensure_yield_unsupported(source, "yield-#{label}-arguments")
    end
  end

  it "rejects forged Yield payload order, multiplicity, and delimiter ownership" do
    source = <<-CRYSTAL
      class YieldPayloadOwnership
        def run
          yield(first, second)
        end
      end
      CRYSTAL
    tree = begin_ensure_yield_complete(source, "yield-payload-ownership").tree.not_nil!
    yielded = tree.nodes.find(&.kind.yield?).not_nil!
    argument_indexes = yielded.children.map(&.index.to_i32)
    argument_indexes.size.should eq(2)

    {
      "drop"      => [argument_indexes.first],
      "reorder"   => argument_indexes.reverse,
      "duplicate" => [argument_indexes.first, argument_indexes.first],
    }.each do |label, children|
      expect_raises(ArgumentError) do
        begin_ensure_yield_rebuild_node(tree, "yield-payload-#{label}", children)
      end
    end

    {
      "missing-header" => {0_i64, 0_i64, true, false},
      "missing-end"    => {0_i64, 0_i64, false, true},
      "keyword-erased" => {5_i64, 0_i64, false, false},
      "close-erased"   => {0_i64, -1_i64, false, false},
    }.each do |label, deltas|
      expect_raises(ArgumentError) do
        begin_ensure_yield_rebuild_node(
          tree,
          "yield-span-#{label}",
          nil,
          deltas[0],
          deltas[1],
          deltas[2],
          deltas[3]
        )
      end
    end
  end

  it "keeps named, block, splat, and with-scoped command Yield forms unsupported" do
    sources = {
      "named-command"     => "class UnsupportedYieldArgs\n  def run\n    yield key: value\n  end\nend\n",
      "block-command"     => "class UnsupportedYieldArgs\n  def run\n    yield &callback\n  end\nend\n",
      "with-scoped-yield" => <<-CRYSTAL,
        class YieldForwarder
          def forward(value)
            with value yield
          end
        end
        CRYSTAL
      "splat-command" => "class UnsupportedYieldArgs\n  def run\n    yield *values\n  end\nend\n",
    }

    sources.each do |label, source|
      begin_ensure_yield_unsupported(source, label)
    end
  end

  it "authenticates command Yield arguments, separators, and consumed extent" do
    source = "class YieldCommandOwnership\n" +
             "  def run\n" +
             "    yield first, second, third\n" +
             "    following\n" +
             "  end\n" +
             "end\n"
    tree = begin_ensure_yield_complete(source, "command-yield-source-ownership").tree.not_nil!
    yielded = tree.nodes.find(&.kind.yield?).not_nil!
    argument_indexes = yielded.children.map(&.index.to_i32)
    argument_indexes.size.should eq(3)

    {
      "drop"    => argument_indexes.first(2),
      "reorder" => argument_indexes.reverse,
    }.each do |label, children|
      error = expect_raises(ArgumentError) do
        child_refs = children.map { |index| tree.nodes[index].ref }
        begin_ensure_yield_rebuild_reachable(tree, "command-yield-#{label}-reachable", child_refs)
      end
      if label == "drop"
        error.message.not_nil!.should contain("command Yield requires an exact source-owned keyword")
      else
        error.message.not_nil!.should contain("syntax child spans must be ordered and non-overlapping")
      end
    end

    missing_comma_source = begin_ensure_yield_replace_equal(source, "first, second", "first  second")
    missing_comma_error = expect_raises(ArgumentError) do
      begin_ensure_yield_rebase_tree(tree, missing_comma_source, "command-yield-missing-comma")
    end
    missing_comma_error.message.not_nil!.should contain("command Yield requires an exact source-owned keyword")

    first_gap_source = begin_ensure_yield_replace_equal(source, "yield first", "yield\nfirst")
    first_gap_error = expect_raises(ArgumentError) do
      begin_ensure_yield_rebase_tree(tree, first_gap_source, "command-yield-newline-before-first-argument")
    end
    first_gap_error.message.not_nil!.should contain("command Yield requires an exact source-owned keyword")

    newline_comma_source = begin_ensure_yield_replace_equal(source, "first, second", "first\n,second")
    newline_comma_error = expect_raises(ArgumentError) do
      begin_ensure_yield_rebase_tree(tree, newline_comma_source, "command-yield-newline-before-comma")
    end
    newline_comma_error.message.not_nil!.should contain("command Yield requires an exact source-owned keyword")

    sibling = tree.nodes.find { |node| node.kind.call? && node.name == "following" }.not_nil!
    error = expect_raises(ArgumentError) do
      begin_ensure_yield_rebuild_reachable(
        tree,
        "command-yield-following-line-graft",
        span_end_byte: sibling.span.end_byte
      )
    end
    error.message.not_nil!.should contain("command Yield requires an exact source-owned keyword")

    extended = expect_raises(ArgumentError) do
      begin_ensure_yield_rebuild_reachable(
        tree,
        "command-yield-extent-spill-reachable",
        span_end_byte: yielded.span.end_byte + 1_i64
      )
    end
    extended.message.not_nil!.should contain("command Yield requires an exact source-owned keyword")
  end

  it "rejects a command Yield keyword transplanted into comment or string text" do
    source = "class YieldCommandDonation\n" +
             "  def run\n" +
             "    # yield item\n" +
             "    \"yield item\"\n" +
             "    yield item\n" +
             "  end\n" +
             "end\n"
    tree = begin_ensure_yield_complete(source, "command-yield-donation-source").tree.not_nil!
    yielded = tree.nodes.find(&.kind.yield?).not_nil!
    child = tree.resolve(yielded.children.first)
    target_starts = {
      "comment" => source.index("# yield item").not_nil!.to_i64 + 2_i64,
      "string"  => source.index("\"yield item\"").not_nil!.to_i64 + 1_i64,
    }

    target_starts.each do |label, target_start|
      delta = target_start - yielded.span.start_byte
      error = expect_raises(ArgumentError) do
        SyntaxTreeMutationHelpers.rebase_reachable(tree, yielded.ref, "command-yield-#{label}-donation") do |node|
          if node.ref == yielded.ref || node.ref == child.ref
            begin_ensure_yield_shifted_node(node, tree.revision, delta)
          else
            node
          end
        end
      end
      error.message.not_nil!.should contain("Yield source occurrence is outside the represented syntax slice")
    end
  end

  it "keeps prefix If inside a parenthesized Yield argument source-authenticated" do
    source = <<-CRYSTAL
      class YieldPrefixIfArgument
        def run
          yield(if ready
            1
          else
            0
          end)
        end
      end
      CRYSTAL
    result = begin_ensure_yield_complete(source, "yield-prefix-if-argument")
    tree = result.tree.not_nil!
    yielded = tree.nodes.find(&.kind.yield?).not_nil!
    yielded.children.size.should eq(1)
    argument = tree.resolve(yielded.children.first)
    argument.kind.if?.should be_true
    begin_ensure_yield_slice(source, yielded.span).should eq("yield(if ready\n      1\n    else\n      0\n    end)")
    begin_ensure_yield_slice(source, argument.span).should start_with("if ready")
  end

  it "rejects a missing positional Yield closing delimiter without publishing a tree" do
    source = "class MissingYieldClose\n  def run\n    yield(first(1, 2),\n"
    result = begin_ensure_yield_not_complete(source, "missing-yield-close")
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
  end

  it "admits yield in nonempty protected and cleanup bodies with comments and separators" do
    source = <<-CRYSTAL
      class EnsureStatements
        def run
          begin # protected work starts here
            prepare = 1; yield; work = prepare
          ensure # both cleanup statements belong to this ensure
            release = work; yield; audit = release
          end
        end
      end
      CRYSTAL

    result = begin_ensure_yield_complete(source, "multiple-statements-and-trivia")
    tree = result.tree.not_nil!
    begin_node = tree.nodes.find { |node| node.kind.to_s == "ExceptionHandler" }.not_nil!
    protected_body, ensure_arm, protected_statements, cleanup_statements =
      begin_ensure_yield_assert_begin_ensure(source, tree, begin_node)

    protected_statements.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::Assign,
      AdamasV2::SyntaxNodeKind::Yield,
      AdamasV2::SyntaxNodeKind::Assign,
    ])
    cleanup_statements.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::Assign,
      AdamasV2::SyntaxNodeKind::Yield,
      AdamasV2::SyntaxNodeKind::Assign,
    ])
    begin_ensure_yield_assert_leaf(source, protected_statements[1], "yield")
    begin_ensure_yield_assert_leaf(source, cleanup_statements[1], "yield")
    protected_first_target = tree.resolve(protected_statements[0].children.first)
    protected_last_target = tree.resolve(protected_statements[2].children.first)
    protected_last_value = tree.resolve(protected_statements[2].children[1])
    protected_first_target.name.should eq("prepare")
    protected_last_target.name.should eq("work")
    protected_last_value.kind.var?.should be_true
    protected_last_value.name.should eq("prepare")

    cleanup_first_target = tree.resolve(cleanup_statements[0].children.first)
    cleanup_first_value = tree.resolve(cleanup_statements[0].children[1])
    cleanup_last_target = tree.resolve(cleanup_statements[2].children.first)
    cleanup_last_value = tree.resolve(cleanup_statements[2].children[1])
    cleanup_first_target.name.should eq("release")
    cleanup_first_value.kind.var?.should be_true
    cleanup_first_value.name.should eq("work")
    cleanup_last_target.name.should eq("audit")
    cleanup_last_value.kind.var?.should be_true
    cleanup_last_value.name.should eq("release")

    begin_ensure_yield_slice(source, protected_body.span).should contain("prepare = 1; yield; work = prepare")
    begin_ensure_yield_slice(source, tree.resolve(ensure_arm.children.first).span).should contain("release = work; yield; audit = release")
    tree.nodes.count(&.kind.yield?).should eq(2)
  end

  it "admits a nonempty ensure-only control without yield" do
    source = <<-CRYSTAL
      class EnsureOnly
        def run
          begin
            prepare
          ensure
            cleanup
          end
        end
      end
      CRYSTAL

    result = begin_ensure_yield_complete(source, "nonempty-ensure-only")
    tree = result.tree.not_nil!
    begin_node = tree.nodes.find { |node| node.kind.to_s == "ExceptionHandler" }.not_nil!
    _, _, protected_statements, cleanup_statements = begin_ensure_yield_assert_begin_ensure(source, tree, begin_node)
    protected_statements.size.should eq(1)
    cleanup_statements.size.should eq(1)
    tree.nodes.none?(&.kind.yield?).should be_true
  end

  it "admits singleton Yield statements in both protected and cleanup bodies" do
    source = <<-CRYSTAL
      class Mutex
        def synchronize
          begin
            yield
          ensure
            yield
          end
        end
      end
      CRYSTAL

    result = begin_ensure_yield_complete(source, "singleton-yield-bodies")
    tree = result.tree.not_nil!
    begin_node = tree.nodes.find { |node| node.kind.to_s == "ExceptionHandler" }.not_nil!
    _, _, protected_statements, cleanup_statements =
      begin_ensure_yield_assert_begin_ensure(source, tree, begin_node)

    protected_statements.size.should eq(1)
    cleanup_statements.size.should eq(1)
    begin_ensure_yield_assert_leaf(source, protected_statements.first, "yield")
    begin_ensure_yield_assert_leaf(source, cleanup_statements.first, "yield")
  end

  it "preserves an explicit handler with a protected symbol and typed return arm" do
    source = <<-CRYSTAL
      class LegacyRescueSymbol
        def run
          begin
            :ready
          rescue problem: Fault::Primary
            return problem
          end
        end
      end
      CRYSTAL

    result = begin_ensure_yield_complete(source, "legacy-rescue-symbol-control")
    tree = result.tree.not_nil!
    begin_node = tree.nodes.find { |node| node.kind.to_s == "ExceptionHandler" }.not_nil!
    method_body = tree.nodes.find(&.kind.method_body?).not_nil!
    begin_ensure_yield_body_statements(tree, method_body).any? { |node| node.ref == begin_node.ref }.should be_true

    begin_node.children.size.should eq(2)
    protected_body = tree.resolve(begin_node.children.first)
    protected_body.kind.to_s.should eq("SymbolLiteral")
    begin_ensure_yield_slice(source, protected_body.span).should eq(":ready")
    protected_body.value.should eq("ready")

    rescue_arm = tree.resolve(begin_node.children[1])
    rescue_arm.kind.to_s.should eq("RescueArm")
    rescue_arm.name.should eq("problem")
    rescue_arm.name_span.try { |span| begin_ensure_yield_slice(source, span) }.should eq("problem")
    return_node = tree.resolve(rescue_arm.children[1])
    return_node.kind.return?.should be_true
    return_value = tree.resolve(return_node.children.first)
    return_value.kind.var?.should be_true
    return_value.name.should eq("problem")
  end

  it "preserves the Begin/ensure owner shape with LF, CRLF, and semicolon separators" do
    lf = "class SeparatorProbe\n  def run\n    begin\n      before\n    ensure\n      after\n    end\n  end\nend\n"
    crlf = "class SeparatorProbe\r\n  def run\r\n    begin\r\n      before\r\n    ensure\r\n      after\r\n    end\r\n  end\r\nend\r\n"
    semicolon = "class SeparatorProbe; def run; begin; before; ensure; after; end; end; end"

    {"lf" => lf, "crlf" => crlf, "semicolon" => semicolon}.each do |label, source|
      tree = begin_ensure_yield_complete(source, "separators-#{label}").tree.not_nil!
      begin_node = tree.nodes.find { |node| node.kind.to_s == "ExceptionHandler" }.not_nil!
      _, _, protected_statements, cleanup_statements = begin_ensure_yield_assert_begin_ensure(source, tree, begin_node)
      protected_statements.map { |node| begin_ensure_yield_slice(source, node.span) }.should eq(["before"])
      cleanup_statements.map { |node| begin_ensure_yield_slice(source, node.span) }.should eq(["after"])
    end
  end

  it "rejects donated begin, ensure, yield, and end spellings in comments and strings" do
    source = <<-CRYSTAL
      class KeywordDonationProbe
        def run(seed)
          text = "begin ensure yield end"
          # begin ensure yield end
          begin
            prepare = seed
            yield
          ensure
            cleanup = seed
            yield
          end
        end
      end
      CRYSTAL
    tree = begin_ensure_yield_complete(source, "keyword-donation-source").tree.not_nil!
    replacements = {
      "begin"  => {"    begin\n", "    begun\n"},
      "ensure" => {"    ensure\n", "    ensurx\n"},
      "yield"  => {"      yield\n", "      yielx\n"},
      "end"    => {"    end\n", "    enx\n"},
    }

    replacements.each do |label, pair|
      changed_source = begin_ensure_yield_replace_equal(source, pair[0], pair[1])
      expect_raises(ArgumentError) do
        begin_ensure_yield_rebase_tree(tree, changed_source, "donated-#{label}")
      end
    end
  end

  it "accounts for interpolated yield source even when the completed tree omits Yield" do
    interpolation_open = String.build { |builder| builder << '#' << '{' }
    sources = {
      "quoted"  => "value = \"prefix " + interpolation_open + "yield} suffix\"\n",
      "percent" => "value = %Q{prefix " + interpolation_open + "yield} suffix}\n",
      "regex"   => "value = /prefix " + interpolation_open + "yield} suffix/\n",
    }

    sources.each do |label, source|
      yield_start = source.byte_index("yield").not_nil!.to_i64
      error = expect_raises(ArgumentError) do
        begin_ensure_yield_source_only_tree(source, "interpolated-yield-#{label}")
      end
      error.message.not_nil!.should contain("Yield source occurrence is outside the represented syntax slice")
      source.byte_slice(yield_start.to_i, "yield".bytesize).should eq("yield")
    end

    plain = "value = \"yield\"\n"
    escaped = String.build do |builder|
      builder << "value = \"literal "
      builder << '\\'
      builder << interpolation_open
      builder << "yield}\"\n"
    end
    noninterpolating_percent = "value = %q{" + interpolation_open + "yield}}\n"
    comment = "# yield\nvalue = 1\n"
    longer_identifier = "yieldable = 1\n"
    comment_controls = "value = 1 # yield\n"
    no_yield = "value = 1\n"

    {
      "plain"             => plain,
      "escaped"           => escaped,
      "percent-q"         => noninterpolating_percent,
      "comment"           => comment,
      "longer-identifier" => longer_identifier,
      "trailing-comment"  => comment_controls,
      "none"              => no_yield,
    }.each do |label, source|
      begin_ensure_yield_source_only_tree(source, "non-interpolated-yield-#{label}")
    end
  end

  it "parses a source-owned Yield expression inside string interpolation" do
    interpolation_open = String.build { |builder| builder << '#' << '{' }
    source = "class InterpolatedYield\n" +
             "  def render\n" +
             "    value = \"prefix " + interpolation_open + "yield(1)} suffix\"\n" +
             "  end\n" +
             "end\n"

    result = begin_ensure_yield_complete(source, "yield-in-code-interpolation")
    tree = result.tree.not_nil!
    yielded = tree.nodes.find(&.kind.yield?).not_nil!
    begin_ensure_yield_assert_arguments(source, tree, yielded, "yield(1)", ["1"])
    begin_ensure_yield_ancestors(tree, yielded).any?(&.kind.string_interpolation_expression?).should be_true
  end

  it "rejects a forged Yield that leaves an argument as a sibling statement" do
    original = <<-CRYSTAL
      class YieldArgumentGraft
        def run
          other; value
        end
      end
      CRYSTAL
    tree = begin_ensure_yield_complete(original, "yield-argument-source").tree.not_nil!
    source = begin_ensure_yield_replace_equal(original, "other;", "yield ")
    source.should contain("yield  value")

    error = expect_raises(ArgumentError) do
      begin_ensure_yield_rebase_call_as_yield(tree, source, "yield-argument-graft", "other")
    end
    error.message.not_nil!.should contain("Expressions nodes require multiple source-separated children and no payload")
  end

  it "rejects a Yield leaf without a source-owned yield token" do
    source = <<-CRYSTAL
      class UnmatchedYieldLeaf
        def run
          other
        end
      end
      CRYSTAL
    tree = begin_ensure_yield_complete(source, "unmatched-yield-source").tree.not_nil!

    error = expect_raises(ArgumentError) do
      begin_ensure_yield_rebase_call_as_yield(
        tree,
        source,
        "unmatched-yield-leaf",
        "other",
        "other"
      )
    end
    error.message.not_nil!.should contain("bare Yield requires one exact source keyword and no arguments")
  end

  it "rejects a Yield source token that has no corresponding tree node" do
    source = "yield\n"
    error = expect_raises(ArgumentError) do
      begin_ensure_yield_source_only_tree(source, "unrepresented-yield-source")
    end
    error.message.not_nil!.should contain("Yield source occurrence is outside the represented syntax slice")
  end

  it "preserves a grouped bare Return inside a Begin/ensure body" do
    source = <<-CRYSTAL
      class ParenthesizedDeferredRoot
        def run
          begin
            (return)
          ensure
            cleanup
          end
        end
      end
      CRYSTAL

    result = begin_ensure_yield_complete(source, "parenthesized-return-in-begin-ensure")
    tree = result.tree.not_nil!
    begin_node = tree.nodes.find { |node| node.kind.to_s == "ExceptionHandler" }.not_nil!
    protected_body, _, protected_statements, _ =
      begin_ensure_yield_assert_begin_ensure(source, tree, begin_node)
    protected_statements.size.should eq(1)
    grouped_return = protected_statements.first
    grouped_return.kind.to_s.should eq("ExpressionsParen")
    begin_ensure_yield_slice(source, grouped_return.span).should eq("(return)")
    grouped_return.children.size.should eq(1)
    return_node = tree.resolve(grouped_return.children.first)
    return_node.kind.return?.should be_true
    return_node.children.should be_empty
    begin_ensure_yield_slice(source, return_node.span).should eq("return")
    protected_body.ref.should eq(grouped_return.ref)
  end

  it "rejects a forged parenthesized Return whose span does not spell the keyword" do
    original = <<-CRYSTAL
      class ParenthesizedDeferredRoot
        def run
          begin
            ordinary
          ensure
            cleanup
          end
        end
      end
      CRYSTAL
    tree = begin_ensure_yield_complete(original, "parenthesized-deferred-source").tree.not_nil!
    source = begin_ensure_yield_replace_equal(original, "ordinary", "(xeturn)")

    expect_raises(ArgumentError) do
      begin_ensure_yield_rebase_call_as_parenthesized_return(
        tree,
        source,
        "parenthesized-deferred-return",
        "ordinary"
      )
    end
  end

  it "rejects trivia in place of each source statement boundary" do
    source = <<-CRYSTAL
      class SeparatorDonationProbe
        def run(seed)
          begin
            prepare = seed
            yield
          ensure
            cleanup = seed
            yield
          end
        end
      end
      CRYSTAL
    tree = begin_ensure_yield_complete(source, "separator-donation-source").tree.not_nil!
    replacements = {
      "header"          => {"    begin\n", "    begin "},
      "protected"       => {"      prepare = seed\n      yield\n", "      prepare = seed       yield\n"},
      "clause-boundary" => {"      yield\n    ensure\n", "      yield     ensure\n"},
      "cleanup"         => {"      cleanup = seed\n      yield\n", "      cleanup = seed       yield\n"},
      "end-boundary"    => {"      yield\n    end\n", "      yield     end\n"},
    }

    replacements.each do |label, pair|
      changed_source = begin_ensure_yield_replace_equal(source, pair[0], pair[1])
      expect_raises(ArgumentError) do
        begin_ensure_yield_rebase_tree(tree, changed_source, "missing-separator-#{label}")
      end
    end
  end

  it "admits clause-free begin expressions and preserves an empty ensure body" do
    empty_begin = <<-CRYSTAL
      class EmptyBegin
        def run
          begin
          end
        end
      end
      CRYSTAL
    empty_ensure = <<-CRYSTAL
      class EmptyEnsure
        def run
          begin
            work
          ensure
          end
        end
      end
      CRYSTAL

    begin_tree = begin_ensure_yield_complete(empty_begin, "empty-plain-begin").tree.not_nil!
    begin_expression = begin_tree.nodes.find(&.kind.begin_expression?).not_nil!
    begin_expression.children.size.should eq(1)
    begin_header = begin_expression.header_span.not_nil!
    begin_ensure_yield_slice(empty_begin, begin_header).should eq("begin")
    begin_ensure_yield_slice(empty_begin, begin_expression.end_span.not_nil!).should eq("end")
    begin_body = begin_tree.resolve(begin_expression.children.first)
    begin_body.kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
    begin_body.span.start_byte.should eq(begin_body.span.end_byte)
    begin_body.span.start_byte.should eq(begin_expression.end_span.not_nil!.start_byte)
    begin_ensure_yield_slice(empty_begin, begin_body.span).should be_empty

    tree = begin_ensure_yield_complete(empty_ensure, "empty-ensure-body").tree.not_nil!
    handler = tree.nodes.find { |node| node.kind.to_s == "ExceptionHandler" }.not_nil!
    handler.children.size.should eq(2)
    protected_body = tree.resolve(handler.children.first)
    begin_ensure_yield_slice(empty_ensure, protected_body.span).should eq("work")
    ensure_arm = tree.resolve(handler.children.last)
    ensure_arm.kind.should eq(AdamasV2::SyntaxNodeKind::ExceptionEnsureArm)
    ensure_body = tree.resolve(ensure_arm.children.first)
    ensure_body.kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
    ensure_body.span.start_byte.should eq(ensure_body.span.end_byte)
    ensure_body.span.start_byte.should eq(handler.end_span.not_nil!.start_byte)
    begin_ensure_yield_slice(empty_ensure, ensure_body.span).should be_empty
  end

  it "keeps malformed and duplicate rescue clauses tree-free" do
    sources = {
      "else-without-rescue" => <<-CRYSTAL,
        class InvalidBegin
          def run
            begin
              work
            else
              recover
            end
          end
        end
        CRYSTAL
      "duplicate-ensure" => <<-CRYSTAL,
        class InvalidBegin
          def run
            begin
              work
            rescue issue: Error
              return issue
            ensure
              cleanup
            ensure
              audit
            end
          end
        end
        CRYSTAL
      "duplicate-catchall-rescue" => <<-CRYSTAL,
        class InvalidBegin
          def run
            begin
              work
            rescue
              recover
            rescue
              retry_work
            end
          end
        end
        CRYSTAL
      "typed-rescue-after-catchall" => <<-CRYSTAL,
        class InvalidBegin
          def run
            begin
              work
            rescue
              recover
            rescue issue: Error
              retry_work
            end
          end
        end
        CRYSTAL
    }

    sources.each do |label, source|
      begin_ensure_yield_not_complete(source, label)
    end
  end

  it "rejects forged ExceptionHandler/ensure child order, duplication, and orphaning" do
    source = <<-CRYSTAL
      class BeginEnsureTopologyProbe
        def run(seed)
          begin
            prepare = seed; yield; work
          ensure
            cleanup = seed; yield; audit
          end
        end
      end
      CRYSTAL
    tree = begin_ensure_yield_complete(source, "topology-source").tree.not_nil!
    begin_node = tree.nodes.find { |node| node.kind.to_s == "ExceptionHandler" }.not_nil!
    protected_ref = begin_node.children[0]
    arm_ref = begin_node.children[1]

    expect_raises(ArgumentError) do
      begin_ensure_yield_rebuild_children(
        tree,
        "reordered-begin-ensure-children",
        {begin_node.ref.index.to_i32 => [arm_ref.index.to_i32, protected_ref.index.to_i32]}
      )
    end
    expect_raises(ArgumentError) do
      begin_ensure_yield_rebuild_children(
        tree,
        "duplicated-ensure-arm",
        {begin_node.ref.index.to_i32 => [protected_ref.index.to_i32, arm_ref.index.to_i32, arm_ref.index.to_i32]}
      )
    end
    expect_raises(ArgumentError) do
      begin_ensure_yield_rebuild_children(
        tree,
        "orphaned-ensure-arm",
        {begin_node.ref.index.to_i32 => [protected_ref.index.to_i32]}
      )
    end

    yield_node = tree.nodes.find(&.kind.yield?).not_nil!
    yield_parent = tree.nodes.find do |node|
      node.children.any? { |child| child == yield_node.ref }
    end.not_nil!
    yield_children = yield_parent.children.reject { |child| child == yield_node.ref }.map(&.index.to_i32)
    expect_raises(ArgumentError) do
      begin_ensure_yield_rebuild_children(
        tree,
        "orphaned-yield-leaf",
        {yield_parent.ref.index.to_i32 => yield_children}
      )
    end

    cleanup_body = tree.resolve(tree.resolve(arm_ref).children.first)
    cleanup_body.kind.expressions?.should be_true
    reordered = cleanup_body.children.reverse.map(&.index.to_i32)
    expect_raises(ArgumentError) do
      begin_ensure_yield_rebuild_children(
        tree,
        "reordered-cleanup-statements",
        {cleanup_body.ref.index.to_i32 => reordered}
      )
    end
  end
end
