require "../spec_helper"

private def nonempty_hash_ownership_parse(
  source : String,
  label : String,
) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("nonempty-hash-ownership", "mem://nonempty-hash-ownership/#{label}", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def nonempty_hash_ownership_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def nonempty_hash_ownership_rehome_span(
  span : AdamasV2::SourceSpan?,
  revision : AdamasV2::SourceRevision,
) : AdamasV2::SourceSpan?
  span.try { |old| AdamasV2::SourceSpan.new(revision, old.start_byte, old.end_byte) }
end

private def nonempty_hash_ownership_append_postorder(
  tree : AdamasV2::SyntaxTree,
  ref : AdamasV2::NodeRef,
  visited : Array(Int64),
  ordered : Array(AdamasV2::SyntaxNode),
) : Nil
  return if visited.includes?(ref.index)

  visited << ref.index
  node = tree.resolve(ref)
  node.children.reverse.each do |child_ref|
    nonempty_hash_ownership_append_postorder(tree, child_ref, visited, ordered)
  end
  ordered << node
end

private def nonempty_hash_ownership_clone(
  tree : AdamasV2::SyntaxTree,
  source : String,
  label : String,
  mutation : Symbol = :none,
  reverse_allocation : Bool = false,
  hash_spelling : String = "{1 => 2, 3 => 4}",
  expected_hash_child_index : Int32? = nil,
  expected_hash_child_text : String? = nil,
  target_kind_name : String = "NonemptyHashLiteral",
) : AdamasV2::SyntaxTree
  source.bytesize.should eq(tree.revision.bytes.size)
  target = tree.nodes.find do |node|
    node.kind.to_s == target_kind_name &&
      nonempty_hash_ownership_text(tree.revision, node.span) == hash_spelling
  end.not_nil!

  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, "nonempty-hash-ownership-#{label}")
  ordered_indices = if reverse_allocation
                      reordered = [] of AdamasV2::SyntaxNode
                      nonempty_hash_ownership_append_postorder(tree, tree.root, [] of Int64, reordered)
                      reordered.map(&.ref.index)
                    else
                      tree.nodes.map(&.ref.index)
                    end

  wrapper_kind = case mutation
                 when :method_body_child
                   AdamasV2::SyntaxNodeKind::MethodBody
                 when :function_body_child
                   AdamasV2::SyntaxNodeKind::FunctionBody
                 when :method_body_key_once, :method_body_value_nested
                   AdamasV2::SyntaxNodeKind::MethodBody
                 when :function_body_value_once, :function_body_key_nested
                   AdamasV2::SyntaxNodeKind::FunctionBody
                 when :sentinel_child
                   AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver
                 else
                   nil
                 end

  nested_child_index : Int32? = case mutation
  when :method_body_key_once, :function_body_key_nested
    0
  when :function_body_value_once, :method_body_value_nested
    1
  else
    nil
  end
  wrapper_parent = target
  wrapped = tree.resolve(target.children.first)
  if child_index = nested_child_index
    if expected_index = expected_hash_child_index
      child_index.should eq(expected_index)
      role_root = tree.resolve(target.children[child_index])
      nonempty_hash_ownership_text(tree.revision, role_root.span).should eq(expected_hash_child_text.not_nil!)
    end
    wrapper_parent = tree.resolve(target.children[child_index])
    loop do
      wrapper_parent.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
      wrapper_parent.children.size.should eq(1)
      wrapped = tree.resolve(wrapper_parent.children.first)
      break if wrapped.kind.number_literal?
      wrapper_parent = wrapped
    end
  end

  if wrapper_kind
    if mutation == :sentinel_child
      wrapped = tree.resolve(target.children.first)
      wrapped_position = ordered_indices.index(wrapped.ref.index).not_nil!
      ordered_indices[wrapped_position] = -1_i64
    else
      target_position = ordered_indices.index(wrapper_parent.ref.index).not_nil!
      ordered_indices.insert(target_position, -1_i64)
    end
  end

  refs = {} of Int64 => AdamasV2::NodeRef
  ordered_indices.each_with_index do |old_index, index|
    next if old_index == -1_i64
    refs[old_index] = AdamasV2::NodeRef.new(arena, index.to_i64)
  end
  wrapper_ref = if wrapper_kind
                  AdamasV2::NodeRef.new(arena, ordered_indices.index(-1_i64).not_nil!.to_i64)
                end
  if mutation == :sentinel_child
    # The replaced key no longer has its own node, but the original parent
    # edge still needs to resolve while the forged tree is assembled.
    refs[tree.resolve(target.children.first).ref.index] = wrapper_ref.not_nil!
  end
  foreign_arena = AdamasV2::ArenaId.create(revision, "nonempty-hash-foreign-#{label}")

  nodes = ordered_indices.map do |old_index|
    if old_index == -1_i64
      kind = wrapper_kind.not_nil!
      if nested_child_index.nil?
        wrapped = tree.resolve(target.children.first)
      end
      span = if kind.implicit_block_receiver?
               point = wrapped.span.start_byte + 1
               AdamasV2::SourceSpan.new(revision, point, point)
             else
               AdamasV2::SourceSpan.new(revision, wrapped.span.start_byte, wrapped.span.end_byte)
             end
      AdamasV2::SyntaxNode.new(
        wrapper_ref.not_nil!,
        kind,
        span,
        nil,
        nil,
        kind.implicit_block_receiver? ? [] of AdamasV2::NodeRef : [refs[wrapped.ref.index]]
      )
    else
      node = tree.nodes[old_index.to_i]
      children = node.children.map { |child_ref| refs[child_ref.index] }
      if wrapper_kind && node.ref == wrapper_parent.ref
        children[0] = wrapper_ref.not_nil!
      elsif node.ref == target.ref
        case mutation
        when :reverse_children
          children = children.reverse
        when :duplicate_child
          children[1] = children[0]
        when :missing_last_child
          children.pop
        when :foreign_child_arena
          children[0] = AdamasV2::NodeRef.new(foreign_arena, children[0].index)
        when :method_body_child, :function_body_child, :sentinel_child
          children[0] = wrapper_ref.not_nil!
        when :typed_suffix_swap
          children = [children[0], children[2], children[1]]
        end
      end

      node_span = AdamasV2::SourceSpan.new(revision, node.span.start_byte, node.span.end_byte)
      if node.ref == target.ref && mutation == :wrong_revision
        node_span = node.span
      end

      AdamasV2::SyntaxNode.new(
        refs[node.ref.index],
        node.kind,
        node_span,
        node.ref == target.ref && mutation == :metadata ? "forged" : node.name,
        node.value,
        children,
        node.call_form,
        nonempty_hash_ownership_rehome_span(node.name_span, revision),
        node.path_is_absolute,
        node.is_struct,
        node.is_abstract,
        node.visibility,
        nonempty_hash_ownership_rehome_span(node.end_span, revision),
        node.integer_literal,
        node.block_parameters.map do |parameter|
          AdamasV2::BlockParameterMetadata.new(
            parameter.name,
            AdamasV2::SourceSpan.new(revision, parameter.name_span.start_byte, parameter.name_span.end_byte)
          )
        end,
        nonempty_hash_ownership_rehome_span(node.header_span, revision)
      )
    end
  end

  if nested_child_index
    wrapper = nodes[wrapper_ref.not_nil!.index.to_i]
    parent = nodes[refs[wrapper_parent.ref.index].index.to_i]
    wrapped_node = nodes[refs[wrapped.ref.index].index.to_i]
    wrapper.kind.should eq(wrapper_kind.not_nil!)
    wrapper.children.should eq([refs[wrapped.ref.index]])
    parent.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    parent.children.should eq([wrapper_ref.not_nil!])
    wrapped_node.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    wrapper.span.start_byte.should eq(wrapped_node.span.start_byte)
    wrapper.span.end_byte.should eq(wrapped_node.span.end_byte)
    nonempty_hash_ownership_text(revision, wrapper.span).should eq(nonempty_hash_ownership_text(tree.revision, wrapped.span))
  end

  if mutation == :sentinel_child
    sentinel = nodes[wrapper_ref.not_nil!.index.to_i]
    sentinel.kind.should eq(AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver)
    sentinel.span.start_byte.should eq(sentinel.span.end_byte)
    sentinel.span.start_byte.should be > 0
    revision.byte_at(sentinel.span.start_byte - 1).should eq('&'.ord.to_u8)
    revision.byte_at(sentinel.span.start_byte).should eq('.'.ord.to_u8)
  end

  AdamasV2::SyntaxTree.new(revision, arena, refs[tree.root.index], nodes)
end

private def nonempty_hash_ownership_complete_tree!(
  source : String,
  label : String,
) : {AdamasV2::SourceRevision, AdamasV2::SyntaxTree}
  revision, result = nonempty_hash_ownership_parse(source, label)
  issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{issue}"
  result.issue.should be_nil
  result.root.should_not be_nil
  {revision, result.tree.not_nil!}
end

describe "nonempty hash immutable ownership" do
  it "accepts unchanged rehoming and reverse allocation without changing pair order" do
    source = "class NonemptyHashRehomeProbe\n  def values\n    {1 => 2, 3 => 4}\n  end\nend\n"
    revision, tree = nonempty_hash_ownership_complete_tree!(source, "rehoming-control")

    [{"source-rehome", false}, {"reverse-allocation", true}].each do |label, reverse_allocation|
      clone = nonempty_hash_ownership_clone(
        tree,
        source,
        label,
        reverse_allocation: reverse_allocation
      )
      hash = clone.nodes.find do |node|
        node.kind == AdamasV2::SyntaxNodeKind::NonemptyHashLiteral &&
          nonempty_hash_ownership_text(clone.revision, node.span) == "{1 => 2, 3 => 4}"
      end.not_nil!
      hash.span.validate_for!(clone.revision)
      hash.children.size.should eq(4)
      hash.children.each_with_index do |child_ref, index|
        child = clone.resolve(child_ref)
        child.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
        child.span.validate_for!(clone.revision)
        nonempty_hash_ownership_text(clone.revision, child.span).should eq(["1", "2", "3", "4"][index])
      end
      clone.revision.id.should_not eq(revision.id)
    end
  end

  it "accepts genuine parenthesized key and value expressions after rehoming" do
    source = "class NonemptyHashNestedParenProbe\n  def values\n    {(((1))) => ((2))}\n  end\nend\n"
    _revision, tree = nonempty_hash_ownership_complete_tree!(source, "nested-paren-control")
    hash = tree.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::NonemptyHashLiteral &&
        nonempty_hash_ownership_text(tree.revision, node.span) == "{(((1))) => ((2))}"
    end.not_nil!
    hash.children.size.should eq(2)
    key = tree.resolve(hash.children[0])
    value = tree.resolve(hash.children[1])
    key.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    value.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    nonempty_hash_ownership_text(tree.revision, key.span).should eq("(((1)))")
    nonempty_hash_ownership_text(tree.revision, value.span).should eq("((2))")

    clone = nonempty_hash_ownership_clone(
      tree,
      source,
      "nested-paren-rehome-control",
      hash_spelling: "{(((1))) => ((2))}"
    )
    clone_hash = clone.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::NonemptyHashLiteral &&
        nonempty_hash_ownership_text(clone.revision, node.span) == "{(((1))) => ((2))}"
    end.not_nil!
    clone_hash.children.size.should eq(2)
    nonempty_hash_ownership_text(clone.revision, clone.resolve(clone_hash.children[0]).span).should eq("(((1)))")
    nonempty_hash_ownership_text(clone.revision, clone.resolve(clone_hash.children[1]).span).should eq("((2))")
  end

  it "rejects body nodes beneath one parenthesis in either hash role" do
    source = "class NonemptyHashSingleParenWrapperProbe\n  def values\n    {(1) => (2)}\n  end\nend\n"
    _revision, tree = nonempty_hash_ownership_complete_tree!(source, "single-paren-wrappers")

    {
      {:method_body_key_once, "method-body-under-key-paren", 0, "(1)"},
      {:function_body_value_once, "function-body-under-value-paren", 1, "(2)"},
    }.each do |mutation, label, role_index, role_text|
      rejection = expect_raises(ArgumentError) do
        nonempty_hash_ownership_clone(
          tree,
          source,
          label,
          mutation,
          hash_spelling: "{(1) => (2)}",
          expected_hash_child_index: role_index,
          expected_hash_child_text: role_text
        )
      end
      rejection.message.not_nil!.should eq("parenthesized Expressions nodes require one expression child and no payload")
    end
  end

  it "rejects body nodes beneath multiple parentheses in either hash role" do
    source = "class NonemptyHashMultipleParenWrapperProbe\n  def values\n    {(((1))) => (((2)))}\n  end\nend\n"
    _revision, tree = nonempty_hash_ownership_complete_tree!(source, "multiple-paren-wrappers")

    {
      {:function_body_key_nested, "function-body-under-nested-key-parens", 0, "(((1)))"},
      {:method_body_value_nested, "method-body-under-nested-value-parens", 1, "(((2)))"},
    }.each do |mutation, label, role_index, role_text|
      rejection = expect_raises(ArgumentError) do
        nonempty_hash_ownership_clone(
          tree,
          source,
          label,
          mutation,
          hash_spelling: "{(((1))) => (((2)))}",
          expected_hash_child_index: role_index,
          expected_hash_child_text: role_text
        )
      end
      rejection.message.not_nil!.should eq("parenthesized Expressions nodes require one expression child and no payload")
    end
  end

  it "rejects forged pair shape, metadata, identity, and non-expression children" do
    source = "class NonemptyHashTreeForgeryProbe\n  def values\n    {1 => 2, 3 => 4}\n  end\nend\n"
    _revision, tree = nonempty_hash_ownership_complete_tree!(source, "tree-forgery-controls")

    {
      {:reverse_children, "reordered-pairs"},
      {:duplicate_child, "duplicate-child-reference"},
      {:missing_last_child, "odd-child-count"},
      {:metadata, "forged-metadata"},
      {:foreign_child_arena, "foreign-child-arena"},
      {:wrong_revision, "foreign-source-revision"},
      {:method_body_child, "method-body-wrapper"},
      {:function_body_child, "function-body-wrapper"},
      {:sentinel_child, "implicit-receiver-sentinel"},
    }.each do |mutation, label|
      candidate_source = if mutation == :sentinel_child
                           source.sub("{1 => 2, 3 => 4}", "{&.=> 2, 3 => 4}")
                         else
                           source
                         end
      candidate_source.bytesize.should eq(source.bytesize), label
      expect_raises(ArgumentError) do
        nonempty_hash_ownership_clone(tree, candidate_source, label, mutation)
      end
    end
  end

  it "rejects same-length source forgeries when separators or delimiters come from decoys" do
    source = "class NonemptyHashSourceForgeryProbe\n  def values\n    {1 => 2, 3 => 4}\n  end\nend\n"
    _revision, tree = nonempty_hash_ownership_complete_tree!(source, "source-forgery-controls")

    {
      {"missing-first-arrow", source.sub("{1 => 2, 3 => 4}", "{1    2, 3 => 4}")},
      {"missing-pair-comma", source.sub("{1 => 2, 3 => 4}", "{1 => 2  3 => 4}")},
      {"first-key-newline-before-arrow", source.sub("1 => 2", "1\n=> 2")},
      {"mismatched-brace-pair", source.sub("{1 => 2, 3 => 4}", "[1 => 2, 3 => 4]")},
    }.each do |label, changed_source|
      changed_source.bytesize.should eq(source.bytesize), label
      expect_raises(ArgumentError) do
        nonempty_hash_ownership_clone(tree, changed_source, label)
      end
    end

    decoy_source = "class NonemptyHashArrowDecoyProbe\n  def values\n    {\"key=>,}\" => \"value,=>\", 3 => 4}\n  end\nend\n"
    _decoy_revision, decoy_tree = nonempty_hash_ownership_complete_tree!(decoy_source, "arrow-decoy-control")
    changed_decoy_source = decoy_source.sub("\" => \"", "\"    \"")
    changed_decoy_source.bytesize.should eq(decoy_source.bytesize)
    expect_raises(ArgumentError) do
      nonempty_hash_ownership_clone(
        decoy_tree,
        changed_decoy_source,
        "arrow-bytes-inside-strings-are-not-separators",
        hash_spelling: "{\"key=>,}\" => \"value,=>\", 3 => 4}"
      )
    end

    changed_decoy_comma_source = decoy_source.sub(", 3 => 4}", "  3 => 4}")
    changed_decoy_comma_source.bytesize.should eq(decoy_source.bytesize)
    expect_raises(ArgumentError) do
      nonempty_hash_ownership_clone(
        decoy_tree,
        changed_decoy_comma_source,
        "comma-bytes-inside-strings-are-not-separators",
        hash_spelling: "{\"key=>,}\" => \"value,=>\", 3 => 4}"
      )
    end
  end

  it "authenticates populated typed-hash suffix ownership and type order" do
    source = "{1 => 2} of Int32 => String\n"
    spelling = "{1 => 2} of Int32 => String"
    _revision, tree = nonempty_hash_ownership_complete_tree!(source, "typed-suffix-controls")
    typed_hash = tree.nodes.find do |node|
      node.kind.to_s == "TypedHashLiteral" && nonempty_hash_ownership_text(tree.revision, node.span) == spelling
    end.not_nil!
    typed_hash.children.size.should eq(3)

    unchanged = nonempty_hash_ownership_clone(
      tree,
      source,
      "typed-suffix-rehome-control",
      hash_spelling: spelling,
      target_kind_name: "TypedHashLiteral"
    )
    unchanged_hash = unchanged.nodes.find do |node|
      node.kind.to_s == "TypedHashLiteral" && nonempty_hash_ownership_text(unchanged.revision, node.span) == spelling
    end.not_nil!
    unchanged_hash.children.size.should eq(3)
    nonempty_hash_ownership_text(unchanged.revision, unchanged.resolve(unchanged_hash.children[0]).span).should eq("{1 => 2}")
    nonempty_hash_ownership_text(unchanged.revision, unchanged.resolve(unchanged_hash.children[1]).span).should eq("Int32")
    nonempty_hash_ownership_text(unchanged.revision, unchanged.resolve(unchanged_hash.children[2]).span).should eq("String")

    expect_raises(ArgumentError) do
      nonempty_hash_ownership_clone(
        tree,
        source,
        "typed-suffix-type-order-forgery",
        :typed_suffix_swap,
        hash_spelling: spelling,
        target_kind_name: "TypedHashLiteral"
      )
    end

    changed_arrow = source.sub("Int32 => String", "Int32    String")
    changed_arrow.bytesize.should eq(source.bytesize)
    expect_raises(ArgumentError) do
      nonempty_hash_ownership_clone(
        tree,
        changed_arrow,
        "typed-suffix-arrow-forgery",
        hash_spelling: spelling,
        target_kind_name: "TypedHashLiteral"
      )
    end

    changed_suffix = source.sub("of", "if")
    changed_suffix.bytesize.should eq(source.bytesize)
    expect_raises(ArgumentError) do
      nonempty_hash_ownership_clone(
        tree,
        changed_suffix,
        "typed-suffix-keyword-forgery",
        hash_spelling: spelling,
        target_kind_name: "TypedHashLiteral"
      )
    end
  end
end
