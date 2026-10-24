module SyntaxTreeMutationHelpers
  # Rebuild only the nodes reachable from root after applying a source-preserving
  # node mutation, assigning a fresh arena and contiguous references. This keeps
  # shape-validation tests from accidentally failing first on orphaned nodes.
  def self.rebase_reachable(
    tree : AdamasV2::SyntaxTree,
    label : String,
    &mutate : AdamasV2::SyntaxNode -> AdamasV2::SyntaxNode
  ) : AdamasV2::SyntaxTree
    rebase_reachable(tree, tree.root, label) { |node| yield node }
  end

  def self.rebase_reachable(
    tree : AdamasV2::SyntaxTree,
    root : AdamasV2::NodeRef,
    label : String,
    &mutate : AdamasV2::SyntaxNode -> AdamasV2::SyntaxNode
  ) : AdamasV2::SyntaxTree
    replacements = Hash(Int64, AdamasV2::SyntaxNode).new
    pending = [root]

    until pending.empty?
      ref = pending.pop
      unless ref.owner == tree.arena_id
        raise ArgumentError.new("reachable-tree mutation encountered a foreign node reference")
      end
      next if replacements.has_key?(ref.index)

      original = tree.resolve(ref)
      replacement = yield original
      unless replacement.ref == original.ref
        raise ArgumentError.new("reachable-tree mutation must preserve original references before rebasing")
      end
      replacements[ref.index] = replacement
      replacement.children.each { |child| pending << child }
    end

    old_indices = replacements.keys.sort
    arena = AdamasV2::ArenaId.create(tree.revision, label)
    remapped_refs = Hash(Int64, AdamasV2::NodeRef).new
    old_indices.each_with_index do |old_index, new_index|
      remapped_refs[old_index] = AdamasV2::NodeRef.new(arena, new_index.to_i64)
    end

    nodes = old_indices.map do |old_index|
      original = replacements.fetch(old_index) do
        raise ArgumentError.new("reachable-tree mutation lost node #{old_index}")
      end
      children = original.children.map do |child|
        unless child.owner == tree.arena_id && remapped_refs.has_key?(child.index)
          raise ArgumentError.new("reachable-tree mutation left a child outside the selected graph")
        end
        remapped_refs.fetch(child.index) do
          raise ArgumentError.new("reachable-tree mutation lost child reference #{child.index}")
        end
      end
      AdamasV2::SyntaxNode.new(
        remapped_refs.fetch(old_index) do
          raise ArgumentError.new("reachable-tree mutation lost node reference #{old_index}")
        end,
        original.kind,
        original.span,
        original.name,
        original.value,
        children,
        original.call_form,
        original.name_span,
        original.path_is_absolute,
        original.is_struct,
        original.is_abstract,
        original.visibility,
        original.end_span,
        original.integer_literal,
        original.block_parameters,
        original.header_span,
        original.multi_assignment_layout,
        external_parameter_name: original.external_parameter_name,
        float_literal: original.float_literal
      )
    end

    rebased_root = remapped_refs.fetch(root.index) do
      raise ArgumentError.new("reachable-tree mutation lost selected root #{root.index}")
    end
    AdamasV2::SyntaxTree.new(tree.revision, arena, rebased_root, nodes)
  end
end
