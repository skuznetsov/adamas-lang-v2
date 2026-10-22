require "../spec_helper"

private def named_call_ownership_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("named-call-ownership-spec", "mem://named-call-ownership/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def named_call_ownership_clone(
  node : AdamasV2::SyntaxNode,
  ref : AdamasV2::NodeRef = node.ref,
  kind : AdamasV2::SyntaxNodeKind = node.kind,
  span : AdamasV2::SourceSpan = node.span,
  children : Array(AdamasV2::NodeRef) = node.children,
  name : String? = node.name,
  name_span : AdamasV2::SourceSpan? = node.name_span,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    ref,
    kind,
    span,
    name,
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
    node.header_span
  )
end

private def named_call_ownership_reindex(
  tree : AdamasV2::SyntaxTree,
  source_nodes : Array(AdamasV2::SyntaxNode),
  removed : Set(Int32),
  identity : String,
) : AdamasV2::SyntaxTree
  arena = AdamasV2::ArenaId.create(tree.revision, identity)
  remapped = {} of Int32 => AdamasV2::NodeRef
  next_index = 0_i64
  source_nodes.each_with_index do |node, old_index|
    next if removed.includes?(old_index.to_i32)
    remapped[old_index.to_i32] = AdamasV2::NodeRef.new(arena, next_index)
    next_index += 1
  end

  nodes = [] of AdamasV2::SyntaxNode
  source_nodes.each_with_index do |node, old_index|
    next if removed.includes?(old_index.to_i32)
    children = node.children.reject { |child| removed.includes?(child.index.to_i32) }
      .map { |child| remapped[child.index.to_i32] }
    nodes << named_call_ownership_clone(node, remapped[old_index.to_i32], children: children)
  end
  root = remapped[tree.root.index.to_i32]
  AdamasV2::SyntaxTree.new(tree.revision, arena, root, nodes)
end

private def named_call_ownership_subtree(
  tree : AdamasV2::SyntaxTree,
  subtree_root : AdamasV2::SyntaxNode,
  identity : String,
) : AdamasV2::SyntaxTree
  retained = Set(Int32).new
  pending = [subtree_root.ref.index.to_i32]
  until pending.empty?
    index = pending.pop
    next unless retained.add?(index)
    tree.resolve(AdamasV2::NodeRef.new(tree.arena_id, index.to_i64)).children.each do |child|
      pending << child.index.to_i32
    end
  end

  arena = AdamasV2::ArenaId.create(tree.revision, identity)
  remapped = {} of Int32 => AdamasV2::NodeRef
  selected = tree.nodes.select { |node| retained.includes?(node.ref.index.to_i32) }
  selected.each_with_index do |node, new_index|
    remapped[node.ref.index.to_i32] = AdamasV2::NodeRef.new(arena, new_index.to_i64)
  end
  nodes = selected.map do |node|
    children = node.children.map { |child| remapped[child.index.to_i32] }
    named_call_ownership_clone(node, remapped[node.ref.index.to_i32], children: children)
  end
  AdamasV2::SyntaxTree.new(tree.revision, arena, remapped[subtree_root.ref.index.to_i32], nodes)
end

private def named_call_ownership_source : String
  <<-CRYSTAL
    class NamedCallOwnershipProbe
      def run
        left_value = 1
        right_value = 2
        target = Config
        outer(inner(inner_key: left_value), outer_key: right_value, third_key: left_value)
        target.configure(7, mode: 8)
      end
    end
    CRYSTAL
end

private def named_call_ownership_call(
  tree : AdamasV2::SyntaxTree,
  name : String,
  form : AdamasV2::CallForm,
) : AdamasV2::SyntaxNode
  tree.nodes.find do |node|
    node.kind.call? && node.name == name && node.call_form == form
  end.not_nil!
end

private def named_call_ownership_named_child(
  tree : AdamasV2::SyntaxTree,
  call : AdamasV2::SyntaxNode,
  name : String,
) : AdamasV2::SyntaxNode
  call.children.map { |ref| tree.resolve(ref) }
    .find { |node| node.kind.to_s == "NamedArgument" && node.name == name }.not_nil!
end

private def named_call_ownership_source_text(
  result : AdamasV2::ParseResult,
  span : AdamasV2::SourceSpan,
) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def named_call_ownership_ancestors(
  tree : AdamasV2::SyntaxTree,
  node : AdamasV2::SyntaxNode,
) : Array(AdamasV2::SyntaxNode)
  parents = Array(Int32).new(tree.nodes.size, -1)
  tree.nodes.each_with_index do |parent, parent_index|
    parent.children.each do |child|
      parents[child.index.to_i32] = parent_index.to_i32
    end
  end

  ancestors = [] of AdamasV2::SyntaxNode
  parent_index = parents[node.ref.index.to_i32]
  while parent_index >= 0
    parent = tree.nodes[parent_index]
    ancestors << parent
    parent_index = parents[parent_index]
  end
  ancestors
end

private def named_call_ownership_rejects(tree : AdamasV2::SyntaxTree, nodes : Array(AdamasV2::SyntaxNode)) : Nil
  expect_raises(ArgumentError) do
    AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
  end
end

describe "named call argument ownership" do
  it "publishes membership only for source-owned named arguments" do
    parsed = named_call_ownership_parse(named_call_ownership_source, "membership")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    outer = named_call_ownership_call(tree, "outer", AdamasV2::CallForm::ParenthesizedDirect)
    inner = named_call_ownership_call(tree, "inner", AdamasV2::CallForm::ParenthesizedDirect)
    receiver = named_call_ownership_call(tree, "configure", AdamasV2::CallForm::ReceiverParenthesized)
    inner_argument = named_call_ownership_named_child(tree, inner, "inner_key")
    outer_argument = named_call_ownership_named_child(tree, outer, "outer_key")
    third_argument = named_call_ownership_named_child(tree, outer, "third_key")

    tree.named_call_argument_member?(inner_argument.ref).should be_true
    tree.named_call_argument_member?(outer_argument.ref).should be_true
    tree.named_call_argument_member?(third_argument.ref).should be_true
    receiver_argument = named_call_ownership_named_child(tree, receiver, "mode")
    tree.named_call_argument_member?(receiver_argument.ref).should be_true
    tree.named_call_argument_member?(tree.resolve(receiver.children.first).ref).should be_false
    tree.named_call_argument_member?(tree.resolve(receiver.children[1]).ref).should be_false

    foreign_arena = AdamasV2::ArenaId.create(parsed.revision, "foreign-named-call-arena")
    foreign_ref = AdamasV2::NodeRef.new(foreign_arena, inner_argument.ref.index)
    expect_raises(ArgumentError) { tree.named_call_argument_member?(foreign_ref) }
  end

  it "rejects an omitted authored key and retagged key metadata at tree sealing" do
    parsed = named_call_ownership_parse(named_call_ownership_source, "key-metadata")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    inner = named_call_ownership_call(tree, "inner", AdamasV2::CallForm::ParenthesizedDirect)
    outer = named_call_ownership_call(tree, "outer", AdamasV2::CallForm::ParenthesizedDirect)
    argument = named_call_ownership_named_child(tree, inner, "inner_key")
    outer_argument = named_call_ownership_named_child(tree, outer, "outer_key")

    # Remove the authored key/value subtree and its Call edge, then reindex the
    # remaining reachable arena. The original source still contains the key.
    removed = Set(Int32).new
    pending = [argument.ref.index.to_i32]
    until pending.empty?
      index = pending.pop
      next unless removed.add?(index)
      tree.resolve(AdamasV2::NodeRef.new(tree.arena_id, index.to_i64)).children.each do |child|
        pending << child.index.to_i32
      end
    end
    omitted_nodes = tree.nodes.map do |node|
      if node.ref == inner.ref
        named_call_ownership_clone(node, children: [] of AdamasV2::NodeRef)
      else
        node
      end
    end
    expect_raises(ArgumentError) do
      named_call_ownership_reindex(tree, omitted_nodes, removed, "omitted-named-key")
    end

    retagged = named_call_ownership_clone(argument, name: "outer_key")
    named_call_ownership_rejects(
      tree,
      tree.nodes.map { |node| node.ref == argument.ref ? retagged : node }
    )

    # A valid spelling at a different source occurrence is still the wrong key
    # span for this argument.
    wrong_key_span = named_call_ownership_clone(argument, name_span: outer_argument.name_span)
    named_call_ownership_rejects(
      tree,
      tree.nodes.map { |node| node.ref == argument.ref ? wrong_key_span : node }
    )
  end

  it "rejects wrong values, full spans, and argument order while preserving arena topology" do
    parsed = named_call_ownership_parse(named_call_ownership_source, "value-span-order")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    outer = named_call_ownership_call(tree, "outer", AdamasV2::CallForm::ParenthesizedDirect)
    inner = named_call_ownership_call(tree, "inner", AdamasV2::CallForm::ParenthesizedDirect)
    argument = named_call_ownership_named_child(tree, inner, "inner_key")
    outer_argument = named_call_ownership_named_child(tree, outer, "outer_key")
    third_argument = named_call_ownership_named_child(tree, outer, "third_key")
    value = tree.resolve(argument.children.first)

    wrong_value = named_call_ownership_clone(value, name: "right_value")
    named_call_ownership_rejects(
      tree,
      tree.nodes.map { |node| node.ref == value.ref ? wrong_value : node }
    )

    # A named value may be a larger expression. Authenticate Var metadata
    # below a non-Var value root as well as a direct Var child.
    nested_source = "class NamedCallNestedValueProbe\n  def run\n    left_value = 1\n    decode(key: inner(left_value))\n  end\nend\n"
    nested_parsed = named_call_ownership_parse(nested_source, "nested-value-var")
    nested_parsed.status.should eq(AdamasV2::ParseStatus::Complete), nested_parsed.issue.try(&.message)
    nested_tree = nested_parsed.tree.not_nil!
    decode = named_call_ownership_call(nested_tree, "decode", AdamasV2::CallForm::ParenthesizedDirect)
    decode_argument = named_call_ownership_named_child(nested_tree, decode, "key")
    nested_call = nested_tree.resolve(decode_argument.children.first)
    nested_call.kind.call?.should be_true
    nested_var = nested_tree.resolve(nested_call.children.first)
    nested_var.kind.var?.should be_true
    nested_var.name.should eq("left_value")
    wrong_nested_value = named_call_ownership_clone(nested_var, name: "else_value")
    named_call_ownership_rejects(
      nested_tree,
      nested_tree.nodes.map { |node| node.ref == nested_var.ref ? wrong_nested_value : node }
    )

    wrong_full_span = AdamasV2::SourceSpan.new(
      tree.revision,
      argument.span.start_byte + 1,
      argument.span.end_byte
    )
    truncated_argument = named_call_ownership_clone(argument, span: wrong_full_span)
    named_call_ownership_rejects(
      tree,
      tree.nodes.map { |node| node.ref == argument.ref ? truncated_argument : node }
    )

    reordered_outer = named_call_ownership_clone(
      outer,
      children: [outer.children.first, third_argument.ref, outer_argument.ref]
    )
    named_call_ownership_rejects(
      tree,
      tree.nodes.map { |node| node.ref == outer.ref ? reordered_outer : node }
    )
  end

  it "rejects a nested key stolen by its enclosing Call and a forged receiver slot" do
    parsed = named_call_ownership_parse(named_call_ownership_source, "wrong-parent")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    outer = named_call_ownership_call(tree, "outer", AdamasV2::CallForm::ParenthesizedDirect)
    inner = named_call_ownership_call(tree, "inner", AdamasV2::CallForm::ParenthesizedDirect)
    inner_argument = named_call_ownership_named_child(tree, inner, "inner_key")

    # Every node stays reachable with one parent. The only owner edge changed:
    # the inner key is now listed under outer even though its source Call is inner.
    # The enclosing Call's broad child spans overlap here, so the focused owner
    # validator spec below isolates this source-ownership condition from generic
    # child-span topology validation.
    changed_inner = named_call_ownership_clone(inner, children: [] of AdamasV2::NodeRef)
    changed_outer = named_call_ownership_clone(
      outer,
      children: [outer.children.first, inner_argument.ref, outer.children[1], outer.children[2]]
    )
    moved_nodes = tree.nodes.map do |node|
      if node.ref == inner.ref
        changed_inner
      elsif node.ref == outer.ref
        changed_outer
      else
        node
      end
    end
    named_call_ownership_rejects(tree, moved_nodes)

    receiver = named_call_ownership_call(tree, "configure", AdamasV2::CallForm::ReceiverParenthesized)
    forged_receiver_order = named_call_ownership_clone(
      receiver,
      children: [receiver.children[1], receiver.children.first, receiver.children[2]]
    )
    named_call_ownership_rejects(
      tree,
      tree.nodes.map { |node| node.ref == receiver.ref ? forged_receiver_order : node }
    )
  end

  it "does not grant a method-body named-call owner to a rerooted Call subtree" do
    source = <<-CRYSTAL
      class SingleNamedCallRerootProbe
        def run
          decode(key: 1)
        end
      end
      CRYSTAL
    parsed = named_call_ownership_parse(source, "reroot-single-occurrence")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    decode = named_call_ownership_call(tree, "decode", AdamasV2::CallForm::ParenthesizedDirect)

    expect_raises(ArgumentError) do
      named_call_ownership_subtree(tree, decode, "rerooted-named-call")
    end
  end

  it "publishes source-owned root, receiver, and attached-block named calls" do
    sources = {
      {"root-direct", "decode(key: 1)\n", "decode(key: 1)", AdamasV2::CallForm::ParenthesizedDirect},
      {"root-path-receiver", "Config.decode(key: 1)\n", "Config.decode(key: 1)", AdamasV2::CallForm::ReceiverParenthesized},
      {"assignment-owned-attached-block", "class DeferredNamedCallProbe\n  def run\n    target = Config\n    result = target.work() do\n      decode(key: 1)\n    end\n  end\nend\n", "decode(key: 1)", AdamasV2::CallForm::ParenthesizedDirect},
    }
    sources.each do |label, source, call_text, call_form|
      parsed = named_call_ownership_parse(source, label)
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      tree = parsed.tree.not_nil!
      call = tree.nodes.find do |node|
        node.kind.call? && node.call_form == call_form &&
          named_call_ownership_source_text(parsed, node.span) == call_text
      end.not_nil!
      call.name.should eq("decode")
      call_start = source.byte_index("decode").not_nil!.to_i64
      call.name_span.not_nil!.start_byte.should eq(call_start)
      call.name_span.not_nil!.end_byte.should eq(call_start + "decode".bytesize.to_i64)
      call.span.start_byte.should eq(source.byte_index(call_text).not_nil!.to_i64)
      call.span.end_byte.should eq(call.span.start_byte + call_text.bytesize.to_i64)

      argument = named_call_ownership_named_child(tree, call, "key")
      argument.span.start_byte.should eq(source.byte_index("key: 1").not_nil!.to_i64)
      argument.span.end_byte.should eq(argument.span.start_byte + "key: 1".bytesize.to_i64)
      named_call_ownership_source_text(parsed, argument.span).should eq("key: 1")
      argument.name_span.not_nil!.start_byte.should eq(source.byte_index("key").not_nil!.to_i64)
      tree.nodes.select { |node| node.children.includes?(argument.ref) }.map(&.ref).should eq([call.ref])
      tree.named_call_argument_member?(argument.ref).should be_true

      if label == "assignment-owned-attached-block"
        ancestors = named_call_ownership_ancestors(tree, call)
        ancestors.any?(&.kind.block?).should be_true
        ancestors.any?(&.kind.call_with_block?).should be_true
      else
        ancestors = named_call_ownership_ancestors(tree, call)
        ancestors.any?(&.kind.method_def?).should be_false
      end
    end
  end
end

module AdamasV2
  describe "named argument value expression shape" do
    it "accepts the common expression domain while rejecting declaration, type, body, and wrapper nodes" do
      marker = "#" + "{"
      source = "consume(label: \"prefix " + marker + "name} suffix\")"
      revision = SourceRevision.capture(
        SourceUnitKey.new("named-value-shape", "mem://named-value-shape", "root"),
        source.to_slice
      )
      result = Parser.new(revision).parse
      result.status.should eq(ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      named = tree.nodes.find(&.kind.named_argument?).not_nil!
      value = tree.resolve(named.children.first)
      validator = NamedCallArgumentShapeValidator.new(revision)
      validator.validate!(SyntaxNodeShapeInput.new(revision, named, [value], [] of SyntaxNode))
      value.kind.interpolated_string?.should be_true

      {
        SyntaxNodeKind::MethodDef,
        SyntaxNodeKind::TypeName,
        SyntaxNodeKind::MethodBody,
        SyntaxNodeKind::NamedArgument,
      }.each do |forbidden_kind|
        forbidden_value = SyntaxNode.new(
          value.ref,
          forbidden_kind,
          value.span,
          value.name,
          value.value,
          value.children,
          value.call_form,
          value.name_span,
          value.path_is_absolute,
          value.is_struct,
          value.is_abstract,
          value.visibility,
          value.end_span,
          value.integer_literal,
          value.block_parameters,
          value.header_span
        )
        input = SyntaxNodeShapeInput.new(revision, named, [forbidden_value], [] of SyntaxNode)
        expect_raises(ArgumentError) { validator.validate!(input) }
      end
    end
  end
end

module AdamasV2
  def self.named_call_owner_seam_parent_index(nodes : Array(SyntaxNode)) : Array(Int32)
    parents = Array(Int32).new(nodes.size, -1)
    nodes.each_with_index do |parent, parent_slot|
      parent.children.each do |child|
        parents[child.index.to_i32] = parent_slot.to_i32
      end
    end
    parents
  end

  def self.named_call_owner_seam_clone(
    node : SyntaxNode,
    children : Array(NodeRef),
  ) : SyntaxNode
    SyntaxNode.new(
      node.ref,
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

  describe NamedCallArgumentsOwnerValidator do
    it "rejects a nested key stolen by an enclosing Call at the source-owner seam" do
      source = <<-CRYSTAL
        class NamedCallOwnerSeamProbe
          def run
            outer(inner(inner_key: 1), outer_key: 2, third_key: 3)
          end
        end
        CRYSTAL
      revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-owner-seam", "mem://named-call-owner-seam/stolen-key", "root"),
        source.to_slice
      )
      parsed = Parser.new(revision).parse
      parsed.status.should eq(ParseStatus::Complete), parsed.issue.try(&.message)
      tree = parsed.tree.not_nil!
      outer = tree.nodes.find do |node|
        node.kind.call? && node.name == "outer" && node.call_form == CallForm::ParenthesizedDirect
      end.not_nil!
      inner = tree.nodes.find do |node|
        node.kind.call? && node.name == "inner" && node.call_form == CallForm::ParenthesizedDirect
      end.not_nil!
      inner_argument = inner.children.map { |ref| tree.resolve(ref) }
        .find { |node| node.kind == SyntaxNodeKind::NamedArgument && node.name == "inner_key" }.not_nil!
      changed_inner = AdamasV2.named_call_owner_seam_clone(inner, [] of NodeRef)
      changed_outer = AdamasV2.named_call_owner_seam_clone(
        outer,
        [outer.children.first, inner_argument.ref, outer.children[1], outer.children[2]]
      )
      mutated_nodes = tree.nodes.map do |node|
        if node.ref == inner.ref
          changed_inner
        elsif node.ref == outer.ref
          changed_outer
        else
          node
        end
      end
      parent_index = AdamasV2.named_call_owner_seam_parent_index(mutated_nodes)

      # Deliberately exercise the source owner directly. The mutated nodes are
      # reachable and single-parent, but this is not a valid SyntaxTree because
      # the outer Call's child spans overlap at the stolen nested argument.
      expect_raises(ArgumentError) do
        NamedCallArgumentsOwnerValidator.new(
          revision,
          mutated_nodes,
          tree.root,
          NamedCallArgumentsSourceIndex.new(revision)
        ).validate_ownership!(parent_index)
      end
    end

    it "rejects a forged receiver slot at the source-owner seam" do
      source = <<-CRYSTAL
        class NamedCallOwnerReceiverProbe
          def run
            target = Config
            target.configure(7, mode: 8)
          end
        end
        CRYSTAL
      revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-owner-seam", "mem://named-call-owner-seam/receiver-slot", "root"),
        source.to_slice
      )
      parsed = Parser.new(revision).parse
      parsed.status.should eq(ParseStatus::Complete), parsed.issue.try(&.message)
      tree = parsed.tree.not_nil!
      call = tree.nodes.find do |node|
        node.kind.call? && node.name == "configure" && node.call_form == CallForm::ReceiverParenthesized
      end.not_nil!
      forged_call = AdamasV2.named_call_owner_seam_clone(
        call,
        [call.children[1], call.children.first, call.children[2]]
      )
      mutated_nodes = tree.nodes.map { |node| node.ref == call.ref ? forged_call : node }
      parent_index = AdamasV2.named_call_owner_seam_parent_index(mutated_nodes)

      # This malformed child ordering is passed directly to the source-owner
      # seam so generic SyntaxTree child-order validation cannot be the signal.
      expect_raises(ArgumentError) do
        NamedCallArgumentsOwnerValidator.new(
          revision,
          mutated_nodes,
          tree.root,
          NamedCallArgumentsSourceIndex.new(revision)
        ).validate_ownership!(parent_index)
      end
    end

    it "rejects a source named section interrupted by a positional argument" do
      source = "class NamedCallInterleavedProbe\n  def run\n    decode(key: 1, 2, tail: 3)\n  end\nend\n"
      revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-owner-seam", "mem://named-call-owner-seam/interleaved-source", "root"),
        source.to_slice
      )
      source_index = NamedCallArgumentsSourceIndex.new(revision)
      source_index.complete?.should be_true
      source_index.occurrences.map(&.argument_index).should eq([0, 2])
      source_index.occurrences.map(&.order_index).should eq([0, 1])
      fact = source_index.calls.find { |call| call.name_span.start_byte == source.byte_index("decode").not_nil!.to_i64 }.not_nil!
      fact.argument_count.should eq(3)

      # These are intentionally synthetic owner-seam inputs, not a parser
      # positive: the source index sees the real interleaving while the nodes
      # faithfully represent both labels, the positional middle child, their
      # exact source spans, and a valid receiver-free nominal method ancestry.
      # Thus the contiguous-suffix check is the only named-owner condition
      # that should reject this reachable, single-parent shape.
      arena = ArenaId.create(revision, "named-call-interleaved-owner")
      value_one_span = source_index.occurrences[0].value_span
      key_span = source_index.occurrences[0].name_span
      first_argument_span = source_index.occurrences[0].argument_span
      value_three_span = source_index.occurrences[1].value_span
      tail_span = source_index.occurrences[1].name_span
      tail_argument_span = source_index.occurrences[1].argument_span
      positional_start = source.byte_index(", 2,").not_nil!.to_i64 + 2
      positional_span = SourceSpan.new(revision, positional_start, positional_start + 1)
      call_span = fact.call_span
      call_name_span = fact.name_span

      value_one_ref = NodeRef.new(arena, 0_i64)
      key_argument_ref = NodeRef.new(arena, 1_i64)
      positional_ref = NodeRef.new(arena, 2_i64)
      value_three_ref = NodeRef.new(arena, 3_i64)
      tail_argument_ref = NodeRef.new(arena, 4_i64)
      call_ref = NodeRef.new(arena, 5_i64)
      method_body_ref = NodeRef.new(arena, 6_i64)
      method_signature_ref = NodeRef.new(arena, 7_i64)
      method_ref = NodeRef.new(arena, 8_i64)
      class_segment_ref = NodeRef.new(arena, 9_i64)
      class_path_ref = NodeRef.new(arena, 10_i64)
      nominal_body_ref = NodeRef.new(arena, 11_i64)
      root_ref = NodeRef.new(arena, 12_i64)

      method_start = source.byte_index("def run").not_nil!.to_i64
      method_name_start = method_start + "def ".bytesize.to_i64
      method_name_span = SourceSpan.new(revision, method_name_start, method_name_start + "run".bytesize.to_i64)
      method_end_marker = source.byte_index("\n  end\nend").not_nil!.to_i64
      method_end_span = SourceSpan.new(revision, method_end_marker + 3, method_end_marker + 6)
      class_end_span = SourceSpan.new(revision, method_end_marker + 7, method_end_marker + 10)
      class_name_start = source.byte_index("NamedCallInterleavedProbe").not_nil!.to_i64
      class_name_span = SourceSpan.new(revision, class_name_start, class_name_start + "NamedCallInterleavedProbe".bytesize.to_i64)
      method_span = SourceSpan.new(revision, method_start, method_end_span.end_byte)
      class_start = source.byte_index("class").not_nil!.to_i64
      class_span = SourceSpan.new(revision, class_start, class_end_span.end_byte)
      nodes = [
        SyntaxNode.new(value_one_ref, SyntaxNodeKind::NumberLiteral, value_one_span, nil, "1", [] of NodeRef),
        SyntaxNode.new(key_argument_ref, SyntaxNodeKind::NamedArgument, first_argument_span, "key", nil, [value_one_ref], nil, key_span),
        SyntaxNode.new(positional_ref, SyntaxNodeKind::NumberLiteral, positional_span, nil, "2", [] of NodeRef),
        SyntaxNode.new(value_three_ref, SyntaxNodeKind::NumberLiteral, value_three_span, nil, "3", [] of NodeRef),
        SyntaxNode.new(tail_argument_ref, SyntaxNodeKind::NamedArgument, tail_argument_span, "tail", nil, [value_three_ref], nil, tail_span),
        SyntaxNode.new(call_ref, SyntaxNodeKind::Call, call_span, "decode", nil, [key_argument_ref, positional_ref, tail_argument_ref], CallForm::ParenthesizedDirect, call_name_span),
        SyntaxNode.new(method_body_ref, SyntaxNodeKind::MethodBody, call_span, nil, nil, [call_ref]),
        SyntaxNode.new(method_signature_ref, SyntaxNodeKind::MethodSignature, SourceSpan.new(revision, method_start, method_name_span.end_byte), nil, nil, [] of NodeRef),
        SyntaxNode.new(
          method_ref,
          SyntaxNodeKind::MethodDef,
          method_span,
          "run",
          nil,
          [method_signature_ref, method_body_ref],
          nil,
          method_name_span,
          end_span: method_end_span
        ),
        SyntaxNode.new(class_segment_ref, SyntaxNodeKind::PathSegment, class_name_span, "NamedCallInterleavedProbe", nil, [] of NodeRef),
        SyntaxNode.new(class_path_ref, SyntaxNodeKind::Path, class_name_span, nil, nil, [class_segment_ref]),
        SyntaxNode.new(nominal_body_ref, SyntaxNodeKind::NominalBody, method_span, nil, nil, [method_ref]),
        SyntaxNode.new(root_ref, SyntaxNodeKind::ClassDef, class_span, nil, nil, [class_path_ref, nominal_body_ref], end_span: class_end_span),
      ]
      parent_index = AdamasV2.named_call_owner_seam_parent_index(nodes)
      parent_index[call_ref.index.to_i32].should eq(method_body_ref.index.to_i32)
      parent_index[method_body_ref.index.to_i32].should eq(method_ref.index.to_i32)
      parent_index[method_ref.index.to_i32].should eq(nominal_body_ref.index.to_i32)
      parent_index[nominal_body_ref.index.to_i32].should eq(root_ref.index.to_i32)
      parent_index[root_ref.index.to_i32].should eq(-1)
      parent_index.each_with_index do |parent, index|
        next if index == root_ref.index.to_i32
        parent.should be >= 0
      end

      expect_raises(ArgumentError) do
        NamedCallArgumentsOwnerValidator.new(revision, nodes, root_ref, source_index)
          .validate_ownership!(parent_index)
      end
    end
  end
end

module AdamasV2
  describe "named-call source index decoys" do
    it "indexes complete source labels without promoting hashes, types, strings, or comments" do
      source = <<-CRYSTAL
        def f(key : Int32)
          # café named: comment_label key: comment_key
          text = "λ named: string_label key: string_key"
          receiver.run({key: key}, value: key)
          receiver.run(key: key)
          named_tuple = {named_tuple_key: 1}
          typed : Int32 = 2
          namespace::member
        end
        CRYSTAL
      revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-source-index", "mem://named-call-source-index/decoys", "root"),
        source.to_slice
      )
      index = NamedCallArgumentsSourceIndex.new(revision)

      index.complete?.should be_true
      index.calls.size.should eq(2)
      index.occurrences.size.should eq(2)
      first_call_text = "receiver.run({key: key}, value: key)"
      second_call_text = "receiver.run(key: key)"
      first_call_start = source.byte_index(first_call_text).not_nil!.to_i64
      first_call_end = first_call_start + first_call_text.bytesize.to_i64
      second_call_start = source.byte_index(second_call_text).not_nil!.to_i64
      second_call_end = second_call_start + second_call_text.bytesize.to_i64
      value_start = source.byte_index("value: key").not_nil!.to_i64
      second_key_start = second_call_start + "receiver.run(".bytesize.to_i64
      index.calls.map(&.call_span.start_byte).should eq([first_call_start, second_call_start])
      index.occurrences.map(&.name_span.start_byte).should eq([value_start, second_key_start])
      source.index(first_call_text).not_nil!.to_i64.should_not eq(first_call_start)
      first_call = index.call_at(first_call_start, first_call_end).not_nil!
      second_call = index.call_at(second_call_start, second_call_end).not_nil!

      first_call.call_span.start_byte.should eq(first_call_start)
      first_call.call_span.end_byte.should eq(first_call_end)
      first_call.call_form.should eq(CallForm::ReceiverParenthesized)
      first_call.receiver_span.try { |span| String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i]) }.should eq("receiver")
      first_call.name_span.start_byte.should eq(first_call_start + "receiver.".bytesize.to_i64)
      first_call.parentheses_span.start_byte.should eq(first_call.name_span.end_byte)
      first_call.parentheses_span.end_byte.should eq(first_call.closing_paren_span.end_byte)
      first_call.trailing_comma.should be_false

      second_call.call_span.start_byte.should eq(second_call_start)
      second_call.call_span.end_byte.should eq(second_call_end)
      second_call.call_form.should eq(CallForm::ReceiverParenthesized)
      index.call_at(first_call_start, first_call_end + 1).should be_nil

      source.index("value: key").not_nil!.to_i64.should_not eq(value_start)
      value_occurrence = index.occurrence_at(value_start).not_nil!
      value_occurrence.name.should eq("value")
      value_occurrence.call_span.should eq(first_call.call_span)
      value_occurrence.name_span.start_byte.should eq(value_start)
      value_occurrence.name_span.end_byte.should eq(value_start + "value".bytesize.to_i64)
      value_occurrence.colon_span.start_byte.should eq(value_occurrence.name_span.end_byte)
      value_occurrence.argument_span.start_byte.should eq(value_start)
      value_occurrence.argument_span.end_byte.should eq(value_start + "value: key".bytesize.to_i64)
      value_occurrence.value_span.start_byte.should eq(value_start + "value: ".bytesize.to_i64)
      String.new(revision.bytes[value_occurrence.value_span.start_byte.to_i...value_occurrence.value_span.end_byte.to_i]).should eq("key")
      value_occurrence.argument_index.should eq(1)
      value_occurrence.call_child_index.should eq(2)
      value_occurrence.order_index.should eq(0)
      value_occurrence.trailing_comma_after.should be_false

      key_occurrence = index.occurrence_at(second_key_start).not_nil!
      key_occurrence.name.should eq("key")
      key_occurrence.call_span.should eq(second_call.call_span)
      key_occurrence.argument_index.should eq(0)
      key_occurrence.call_child_index.should eq(1)
      key_occurrence.order_index.should eq(0)
      String.new(revision.bytes[key_occurrence.argument_span.start_byte.to_i...key_occurrence.argument_span.end_byte.to_i]).should eq("key: key")

      hash_key_start = source.byte_index("{key: key}").not_nil!.to_i64 + 1
      parameter_key_start = source.byte_index("f(key : Int32)").not_nil!.to_i64 + "f(".bytesize.to_i64
      named_tuple_key_start = source.byte_index("{named_tuple_key: 1}").not_nil!.to_i64 + 1
      comment_decoy_start = source.byte_index("named: comment_label").not_nil!.to_i64
      string_decoy_start = source.byte_index("named: string_label").not_nil!.to_i64
      double_colon_start = source.byte_index("namespace::member").not_nil!.to_i64 + "namespace".bytesize.to_i64
      {
        hash_key_start,
        parameter_key_start,
        named_tuple_key_start,
        comment_decoy_start,
        string_decoy_start,
        double_colon_start,
      }.each do |decoy_start|
        index.occurrence_at(decoy_start).should be_nil
      end
      # These byte offsets occur after multi-byte UTF-8 text in the comment and
      # string; codepoint-based positions would miss the exact indexed call/key.
      value_occurrence.name_span.start_byte.should eq(value_start)
      value_start.should eq(source.byte_index("value: key").not_nil!.to_i64)

      qualified_source = "class QualifiedCallDecoy\n  def run\n    receiver::run(key: 1)\n  end\nend\n"
      qualified_revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-source-index", "mem://named-call-source-index/qualified-decoy", "root"),
        qualified_source.to_slice
      )
      qualified_index = NamedCallArgumentsSourceIndex.new(qualified_revision)
      qualified_index.complete?.should be_true
      qualified_index.calls.should be_empty
      qualified_index.occurrences.should be_empty
    end

    it "does not silently omit inline named calls or confuse member end with method end" do
      inline_sources = {
        {"standalone-inline", "def inline() : Int32 decode(key: 1) end\n"},
        {"nominal-inline", "class InlineNamedProbe\n  def inline() : Int32 decode(key: 1) end\nend\n"},
      }
      inline_sources.each do |label, source|
        revision = SourceRevision.capture(
          SourceUnitKey.new("named-call-source-index", "mem://named-call-source-index/#{label}", "root"),
          source.to_slice
        )
        index = NamedCallArgumentsSourceIndex.new(revision)
        index.complete?.should be_true
        # Complete indexing must bind the inline method-body label exactly;
        # complete-with-zero facts would silently lose authored source.
        index.calls.size.should eq(1)
        index.occurrences.size.should eq(1)
        call_text = "decode(key: 1)"
        call_start = source.byte_index(call_text).not_nil!.to_i64
        call = index.call_at(call_start, call_start + call_text.bytesize.to_i64).not_nil!
        call.call_form.should eq(CallForm::ParenthesizedDirect)
        occurrence = index.occurrence_at(source.byte_index("key").not_nil!.to_i64).not_nil!
        occurrence.name.should eq("key")
        occurrence.call_span.should eq(call.call_span)
        occurrence.argument_index.should eq(0)
        occurrence.order_index.should eq(0)
        occurrence.argument_span.start_byte.should eq(source.byte_index("key").not_nil!.to_i64)
      end

      unterminated_inline_sources = {
        {"unterminated-inline", "def f() : Int32 decode(key: 1)\n"},
        {"unterminated-default-inline", "def f(value = 0) : Int32 decode(key: 1)\n"},
      }
      unterminated_inline_sources.each do |label, source|
        revision = SourceRevision.capture(
          SourceUnitKey.new("named-call-source-index", "mem://named-call-source-index/#{label}", "root"),
          source.to_slice
        )
        index = NamedCallArgumentsSourceIndex.new(revision)
        index.complete?.should be_false, "#{label} was treated as fully indexed"
        index.calls.should be_empty
        index.occurrences.should be_empty
      end

      inline_assignment_source = "def f() : Int32 x = decode(key: 1) end\n"
      inline_assignment_revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-source-index", "mem://named-call-source-index/inline-body-assignment", "root"),
        inline_assignment_source.to_slice
      )
      inline_assignment_index = NamedCallArgumentsSourceIndex.new(inline_assignment_revision)
      inline_assignment_index.complete?.should be_true
      inline_assignment_index.calls.size.should eq(1)
      inline_assignment_index.occurrences.size.should eq(1)
      call_text = "decode(key: 1)"
      call_start = inline_assignment_source.byte_index(call_text).not_nil!.to_i64
      call = inline_assignment_index.call_at(
        call_start,
        call_start + call_text.bytesize.to_i64
      ).not_nil!
      call.call_form.should eq(CallForm::ParenthesizedDirect)
      occurrence = inline_assignment_index.occurrence_at(
        inline_assignment_source.byte_index("key").not_nil!.to_i64
      ).not_nil!
      occurrence.name.should eq("key")
      occurrence.call_span.should eq(call.call_span)
      occurrence.argument_index.should eq(0)
      occurrence.order_index.should eq(0)

      inline_header_ambiguities = {
        {"generic-result", "def f() : Array(Int32) decode(key: 1) end\n"},
        {"union-result", "def f() : Int32 | Nil decode(key: 1) end\n"},
        {"nilable-result", "def f() : Int32? decode(key: 1) end\n"},
        {"grouped-result", "def f() : (Int32 | Nil) decode(key: 1) end\n"},
      }
      inline_header_ambiguities.each do |label, source|
        revision = SourceRevision.capture(
          SourceUnitKey.new("named-call-source-index", "mem://named-call-source-index/#{label}", "root"),
          source.to_slice
        )
        index = NamedCallArgumentsSourceIndex.new(revision)
        index.complete?.should be_true
        index.calls.size.should eq(label == "generic-result" ? 2 : 1)
        index.occurrences.size.should eq(1)

        call_text = "decode(key: 1)"
        call_start = source.byte_index(call_text).not_nil!.to_i64
        call = index.call_at(call_start, call_start + call_text.bytesize.to_i64).not_nil!
        call.call_span.start_byte.should eq(call_start)
        call.call_span.end_byte.should eq(call_start + call_text.bytesize.to_i64)
        call.call_form.should eq(CallForm::ParenthesizedDirect)
        call.argument_count.should eq(1)
        String.new(revision.bytes[call.name_span.start_byte.to_i...call.name_span.end_byte.to_i]).should eq("decode")

        if label == "generic-result"
          # The lexical source index also sees the balanced type application as
          # a call-shaped candidate; it has no named labels and is not method
          # header AST authority.
          type_text = "Array(Int32)"
          type_start = source.byte_index(type_text).not_nil!.to_i64
          type_call = index.call_at(type_start, type_start + type_text.bytesize.to_i64).not_nil!
          type_call.call_span.start_byte.should eq(type_start)
          type_call.call_span.end_byte.should eq(type_start + type_text.bytesize.to_i64)
          type_call.call_form.should eq(CallForm::ParenthesizedDirect)
          type_call.argument_count.should eq(1)
          String.new(revision.bytes[type_call.name_span.start_byte.to_i...type_call.name_span.end_byte.to_i]).should eq("Array")
          index.occurrences.none? { |fact| fact.call_span == type_call.call_span }.should be_true
        end

        occurrence = index.occurrence_at(source.byte_index("key").not_nil!.to_i64).not_nil!
        occurrence.name.should eq("key")
        occurrence.call_span.should eq(call.call_span)
        occurrence.call_form.should eq(CallForm::ParenthesizedDirect)
        occurrence.argument_index.should eq(0)
        occurrence.call_child_index.should eq(0)
        occurrence.order_index.should eq(0)
        String.new(revision.bytes[occurrence.argument_span.start_byte.to_i...occurrence.argument_span.end_byte.to_i]).should eq("key: 1")
        String.new(revision.bytes[occurrence.value_span.start_byte.to_i...occurrence.value_span.end_byte.to_i]).should eq("1")
      end

      # Declaration parameter parentheses are excluded, while the trailing
      # ordinary call remains an independently indexed source fact.
      root_function_source = "def empty() : Int32 end; def same() : Int32 7 end; empty()"
      root_function_revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-source-index", "mem://named-call-source-index/root-function-control", "root"),
        root_function_source.to_slice
      )
      root_function_index = NamedCallArgumentsSourceIndex.new(root_function_revision)
      root_function_index.complete?.should be_true
      root_function_index.calls.size.should eq(1)
      trailing_call = root_function_index.calls.first
      trailing_call.call_form.should eq(CallForm::ParenthesizedDirect)
      trailing_call.argument_count.should eq(0)
      empty_call_start = root_function_source.rindex("empty()").not_nil!.to_i64
      trailing_call.call_span.start_byte.should eq(empty_call_start)
      trailing_call.call_span.end_byte.should eq(empty_call_start + "empty()".bytesize.to_i64)
      String.new(root_function_revision.bytes[trailing_call.name_span.start_byte.to_i...trailing_call.name_span.end_byte.to_i]).should eq("empty")
      root_function_index.occurrences.should be_empty

      # Keep the current inline typed-scalar source forms intact as well. This
      # checks source-index completeness only; it does not add parser positives.
      inline_scalar_source = "def truth() : Bool true end; def falsity() : Bool false end; def nothing() : Nil nil end"
      inline_scalar_revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-source-index", "mem://named-call-source-index/inline-typed-scalars", "root"),
        inline_scalar_source.to_slice
      )
      inline_scalar_index = NamedCallArgumentsSourceIndex.new(inline_scalar_revision)
      inline_scalar_index.complete?.should be_true
      inline_scalar_index.calls.should be_empty
      inline_scalar_index.occurrences.should be_empty

      # Adjacent multiline methods retain exact per-call geometry. A default
      # value is a header decoy, and receiver `.end(...)` is a member call, not
      # the lexical end that closes the first method.
      sibling_source = <<-CRYSTAL
        class AdjacentNamedMethods
          def first(value = receiver.defaulted(hidden: 1))
            receiver.end(label: 2)
            decode(real: 3)
          end
          def second
            receiver.configure(mode: 4)
          end
        end
        CRYSTAL
      sibling_revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-source-index", "mem://named-call-source-index/adjacent-methods", "root"),
        sibling_source.to_slice
      )
      sibling_index = NamedCallArgumentsSourceIndex.new(sibling_revision)
      sibling_index.complete?.should be_true
      sibling_index.calls.size.should eq(4)
      sibling_index.occurrences.map(&.name).should eq(["hidden", "label", "real", "mode"])
      sibling_index.calls.map do |call|
        String.new(sibling_revision.bytes[call.name_span.start_byte.to_i...call.name_span.end_byte.to_i])
      end.should eq(["defaulted", "end", "decode", "configure"])
      call_texts = [
        "receiver.defaulted(hidden: 1)",
        "receiver.end(label: 2)",
        "decode(real: 3)",
        "receiver.configure(mode: 4)",
      ]
      call_texts.each do |call_text|
        start = sibling_source.byte_index(call_text).not_nil!.to_i64
        call = sibling_index.call_at(start, start + call_text.bytesize.to_i64).not_nil!
        call.call_span.start_byte.should eq(start)
        call.call_span.end_byte.should eq(start + call_text.bytesize.to_i64)
      end
      hidden_occurrence = sibling_index.occurrence_at(sibling_source.byte_index("hidden").not_nil!.to_i64).not_nil!
      hidden_call_start = sibling_source.byte_index(call_texts.first).not_nil!.to_i64
      hidden_call = sibling_index.call_at(hidden_call_start, hidden_call_start + call_texts.first.bytesize.to_i64).not_nil!
      hidden_occurrence.call_span.should eq(hidden_call.call_span)
      hidden_occurrence.argument_index.should eq(0)
      hidden_occurrence.call_child_index.should eq(1)
      hidden_occurrence.order_index.should eq(0)
      hidden_occurrence.trailing_comma_after.should be_false
      String.new(sibling_revision.bytes[hidden_occurrence.argument_span.start_byte.to_i...hidden_occurrence.argument_span.end_byte.to_i]).should eq("hidden: 1")
    end

    it "bounds long receiver chains, trims pre-dot whitespace, and fails closed on an unfinished literal" do
      spaced_source = <<-CRYSTAL
        def f
          target . configure(key: 1)
        end
        CRYSTAL
      spaced_revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-source-index", "mem://named-call-source-index/spaced-receiver", "root"),
        spaced_source.to_slice
      )
      spaced_index = NamedCallArgumentsSourceIndex.new(spaced_revision)
      spaced_index.complete?.should be_true
      spaced_index.calls.size.should eq(1)
      spaced_call = spaced_index.calls.first
      receiver_span = spaced_call.receiver_span.not_nil!
      String.new(spaced_revision.bytes[receiver_span.start_byte.to_i...receiver_span.end_byte.to_i]).should eq("target")

      receiver = (0...256).reduce("root") do |prefix, index|
        "#{prefix}.segment#{index}"
      end
      chained_source = "def f\n  #{receiver}.run(key: 1)\nend\n"
      chained_revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-source-index", "mem://named-call-source-index/long-receiver", "root"),
        chained_source.to_slice
      )
      chained_index = NamedCallArgumentsSourceIndex.new(chained_revision)
      chained_index.complete?.should be_true
      chained_index.calls.size.should eq(1)
      chained_index.occurrences.size.should eq(1)
      chained_receiver = chained_index.calls.first.receiver_span.not_nil!
      String.new(chained_revision.bytes[chained_receiver.start_byte.to_i...chained_receiver.end_byte.to_i]).should eq(receiver)

      # Numeric receivers share the same call geometry but must not be swallowed
      # into the number token by a permissive numeric scanner.
      numeric_receiver_source = "class NumericReceiverProbe\n  def run\n    1.configure(key: 1)\n  end\nend\n"
      numeric_revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-source-index", "mem://named-call-source-index/numeric-receiver", "root"),
        numeric_receiver_source.to_slice
      )
      numeric_index = NamedCallArgumentsSourceIndex.new(numeric_revision)
      numeric_index.complete?.should be_true
      numeric_index.calls.size.should eq(1)
      numeric_index.occurrences.size.should eq(1)
      numeric_call_start = numeric_receiver_source.byte_index("1.configure(key: 1)").not_nil!.to_i64
      numeric_call_end = numeric_call_start + "1.configure(key: 1)".bytesize.to_i64
      numeric_call = numeric_index.call_at(numeric_call_start, numeric_call_end).not_nil!
      numeric_call.call_form.should eq(CallForm::ReceiverParenthesized)
      numeric_receiver = numeric_call.receiver_span.not_nil!
      numeric_receiver.start_byte.should eq(numeric_call_start)
      numeric_receiver.end_byte.should eq(numeric_call_start + 1)
      String.new(numeric_revision.bytes[numeric_receiver.start_byte.to_i...numeric_receiver.end_byte.to_i]).should eq("1")
      numeric_key_start = numeric_receiver_source.byte_index("key: 1").not_nil!.to_i64
      numeric_index.occurrence_at(numeric_key_start).not_nil!.name.should eq("key")

      malformed_source = <<-CRYSTAL
        def f
          text = "unterminated
        end
        CRYSTAL
      malformed_revision = SourceRevision.capture(
        SourceUnitKey.new("named-call-source-index", "mem://named-call-source-index/unfinished-literal", "root"),
        malformed_source.to_slice
      )
      malformed_index = NamedCallArgumentsSourceIndex.new(malformed_revision)
      malformed_index.complete?.should be_false
      malformed_index.calls.should be_empty
      malformed_index.occurrences.should be_empty
    end
  end
end
