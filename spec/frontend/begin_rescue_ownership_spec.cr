require "set"
require "../spec_helper"

private def begin_rescue_owner_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("begin-rescue-owner-spec", "mem://begin-rescue-owner/#{label}", "root"),
    source.to_slice
  )
end

private def begin_rescue_owner_interpolation_open : String
  String.build { |builder| builder << '#' << '{' }
end

private def begin_rescue_owner_parent_index(nodes : Array(AdamasV2::SyntaxNode)) : Array(Int32)
  parents = Array(Int32).new(nodes.size, -1)
  nodes.each_with_index do |parent, parent_index|
    parent.children.each do |child|
      child_index = child.index.to_i32
      next unless child_index >= 0 && child_index < parents.size
      parents[child_index] = parent_index.to_i32
    end
  end
  parents
end

private def begin_rescue_owner_rebased_span(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan?,
) : AdamasV2::SourceSpan?
  span.try { |value| AdamasV2::SourceSpan.new(revision, value.start_byte, value.end_byte) }
end

private def begin_rescue_owner_rebase_nodes(
  source_nodes : Array(AdamasV2::SyntaxNode),
  revision : AdamasV2::SourceRevision,
  arena : AdamasV2::ArenaId,
  removed : Set(Int32) = Set(Int32).new,
) : Tuple(Array(AdamasV2::SyntaxNode), Hash(Int32, AdamasV2::NodeRef))
  references = {} of Int32 => AdamasV2::NodeRef
  source_nodes.each_with_index do |node, index|
    next if removed.includes?(index.to_i32)
    references[index.to_i32] = AdamasV2::NodeRef.new(arena, references.size.to_i64)
  end

  nodes = [] of AdamasV2::SyntaxNode
  source_nodes.each_with_index do |node, index|
    next if removed.includes?(index.to_i32)
    children = node.children.reject { |child| removed.includes?(child.index.to_i32) }
      .map { |child| references[child.index.to_i32] }
    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(
        parameter.name,
        AdamasV2::SourceSpan.new(revision, parameter.name_span.start_byte, parameter.name_span.end_byte)
      )
    end
    nodes << AdamasV2::SyntaxNode.new(
      references[index.to_i32],
      node.kind,
      AdamasV2::SourceSpan.new(revision, node.span.start_byte, node.span.end_byte),
      node.name,
      node.value,
      children,
      node.call_form,
      begin_rescue_owner_rebased_span(revision, node.name_span),
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      begin_rescue_owner_rebased_span(revision, node.end_span),
      node.integer_literal,
      parameters,
      begin_rescue_owner_rebased_span(revision, node.header_span)
    )
  end
  {nodes, references}
end

private def begin_rescue_owner_parsed_tree(source : String, label : String) : AdamasV2::SyntaxTree
  revision = begin_rescue_owner_revision(source, label)
  result = AdamasV2::Parser.new(revision).parse
  result.status.complete?.should be_true, result.issue.try { |issue| "#{issue.message}; range=#{issue.range.start_byte}..#{issue.range.end_byte}" }
  result.tree.not_nil!
end

module AdamasV2
  describe ExceptionHandlerSourceIndex do
    it "reports only real Begin keywords and inventories interpolation code" do
      interpolation_open = begin_rescue_owner_interpolation_open
      source = "class BeginKeywordProbe\n" +
               "  def begin\n    1\n  end\n" +
               "end\nobject.begin\n:begin\n# begin\n\"begin\"\n\"" +
               interpolation_open + "begin\n  1\nend}\"\n"
      revision = begin_rescue_owner_revision(source, "keyword-contexts")
      source_index = NamedCallArgumentsSourceIndex.new(revision)
      spans = source_index.keyword_spans("begin").not_nil!

      spans.map(&.start_byte).should eq([
        source.byte_index(interpolation_open + "begin").not_nil!.to_i64 + interpolation_open.bytesize.to_i64,
      ])
    end

    it "keeps interpolation keywords available when downstream call indexing is incomplete" do
      source = "decode(\nbegin\n"
      revision = begin_rescue_owner_revision(source, "partial-call-index")
      source_index = NamedCallArgumentsSourceIndex.new(revision)

      source_index.complete?.should be_false
      spans = source_index.keyword_spans("begin").not_nil!
      spans.map(&.start_byte).should eq([source.byte_index("begin").not_nil!.to_i64])
    end

    it "preserves incomplete call-index status for an unterminated quoted literal" do
      source = "value = \"unfinished"
      revision = begin_rescue_owner_revision(source, "unterminated-quoted-literal")
      source_index = NamedCallArgumentsSourceIndex.new(revision)

      source_index.complete?.should be_false
      source_index.keyword_spans("begin").should be_nil
    end

    it "finds Begin inside regex and percent interpolation without closing on literal braces" do
      interpolation_open = begin_rescue_owner_interpolation_open
      sources = {
        "regex-class"          => "/[" + interpolation_open + "begin\n  1\nend}]/\n",
        "percent"              => "%Q{" + interpolation_open + "begin\n  1\nend}}\n",
        "nested-regex-percent" => "value = \"" + interpolation_open +
                                  " %Q[" + interpolation_open + " /[#}]/; 0 }]; begin\n  1\nend }\"\n",
      }

      sources.each do |label, source|
        revision = begin_rescue_owner_revision(source, "interpolation-#{label}")
        spans = NamedCallArgumentsSourceIndex.new(revision).keyword_spans("begin").not_nil!
        spans.size.should eq(1), label
        spans.first.start_byte.should eq(source.byte_index("begin").not_nil!.to_i64), label
      end
    end
  end

  describe ExceptionHandlerOwnershipValidator do
    it "refuses every source Begin even when the tree has no BeginRescue tags" do
      interpolation_open = begin_rescue_owner_interpolation_open
      source = "value = \"" + interpolation_open + "begin\n  1\nend}\"\n"
      revision = begin_rescue_owner_revision(source, "source-only-begin")
      arena = AdamasV2::ArenaId.create(revision, "source-only-begin-tree")
      root = AdamasV2::NodeRef.new(arena, 0_i64)
      root_node = AdamasV2::SyntaxNode.new(
        root,
        AdamasV2::SyntaxNodeKind::Nop,
        AdamasV2::SourceSpan.new(revision, 0_i64, source.bytesize.to_i64),
        nil,
        nil,
        [] of AdamasV2::NodeRef
      )
      validator = ExceptionHandlerOwnershipValidator.new(
        revision,
        [root_node],
        root,
        ExceptionHandlerSourceIndex.new(revision)
      )

      begin_span = source.byte_index("begin").not_nil!.to_i64
      validator.first_unadmitted.should eq(root_node)
      validator.first_unadmitted_span?.not_nil!.start_byte.should eq(begin_span)
      validator.first_unadmitted_span?.not_nil!.end_byte.should eq(begin_span + 5)
      expect_raises(ArgumentError) { validator.validate_ownership!([-1_i32]) }
    end

    it "rejects orphan handler, clause, and type tags without a source-owned ExceptionHandler" do
      {
        AdamasV2::SyntaxNodeKind::BeginExpression,
        AdamasV2::SyntaxNodeKind::ExceptionHandler,
        AdamasV2::SyntaxNodeKind::RescueArm,
        AdamasV2::SyntaxNodeKind::RescueTypeList,
        AdamasV2::SyntaxNodeKind::ExceptionElseArm,
        AdamasV2::SyntaxNodeKind::ExceptionEnsureArm,
      }.each do |kind|
        source = "x"
        revision = begin_rescue_owner_revision(source, "orphan-#{kind}")
        arena = AdamasV2::ArenaId.create(revision, "orphan-tree-#{kind}")
        root_ref = AdamasV2::NodeRef.new(arena, 0_i64)
        tag_ref = AdamasV2::NodeRef.new(arena, 1_i64)
        span = AdamasV2::SourceSpan.new(revision, 0_i64, 1_i64)
        root = AdamasV2::SyntaxNode.new(
          root_ref, AdamasV2::SyntaxNodeKind::Nop, span, nil, nil, [tag_ref]
        )
        tag = AdamasV2::SyntaxNode.new(tag_ref, kind, span, nil, nil, [] of AdamasV2::NodeRef)
        validator = ExceptionHandlerOwnershipValidator.new(
          revision,
          [root, tag],
          root_ref,
          ExceptionHandlerSourceIndex.new(revision)
        )

        validator.first_unadmitted.should_not be_nil
        expect_raises(ArgumentError) { validator.validate_ownership!([-1_i32, 0_i32]) }
      end
    end

    it "rejects a BeginExpression whose body was pruned while its source extent remains" do
      source = "begin\n  1\nend\n"
      tree = begin_rescue_owner_parsed_tree(source, "begin-body-pruned")
      begin_node = tree.nodes.find(&.kind.begin_expression?).not_nil!
      begin_node.children.size.should eq(1)
      body_ref = begin_node.children.first

      removed = Set(Int32).new
      pending = [body_ref]
      while reference = pending.pop?
        index = reference.index.to_i32
        next unless removed.add?(index)
        tree.nodes[index].children.each { |child| pending << child }
      end

      arena = AdamasV2::ArenaId.create(tree.revision, "begin-body-pruned-tree")
      nodes, remapped = begin_rescue_owner_rebase_nodes(tree.nodes, tree.revision, arena, removed)
      root = remapped[tree.root.index.to_i32]
      pruned_begin = nodes.find(&.kind.begin_expression?).not_nil!
      pruned_begin.children.should be_empty
      pruned_begin.span.start_byte.should eq(begin_node.span.start_byte)
      pruned_begin.span.end_byte.should eq(begin_node.span.end_byte)
      pruned_header = pruned_begin.header_span.not_nil!
      original_header = begin_node.header_span.not_nil!
      pruned_header.start_byte.should eq(original_header.start_byte)
      pruned_header.end_byte.should eq(original_header.end_byte)
      pruned_end = pruned_begin.end_span.not_nil!
      original_end = begin_node.end_span.not_nil!
      pruned_end.start_byte.should eq(original_end.start_byte)
      pruned_end.end_byte.should eq(original_end.end_byte)

      error = expect_raises(ArgumentError) do
        AdamasV2::SyntaxTree.new(tree.revision, arena, root, nodes)
      end
      error.message.should eq("BeginExpression requires one body and exact begin/end delimiters")
    end

    it "rejects a nested BeginExpression that borrows its parent's closing end" do
      source = "begin\n  begin\n    1\n  end\nend\n"
      tree = begin_rescue_owner_parsed_tree(source, "begin-end-borrowed")
      begin_nodes = tree.nodes.select(&.kind.begin_expression?).sort_by(&.span.start_byte)
      begin_nodes.size.should eq(2)
      outer_begin = begin_nodes.first
      inner_begin = begin_nodes.last
      outer_end = outer_begin.end_span.not_nil!
      outer_end.start_byte.should_not eq(inner_begin.end_span.not_nil!.start_byte)

      arena = AdamasV2::ArenaId.create(tree.revision, "begin-end-borrowed-tree")
      nodes, remapped = begin_rescue_owner_rebase_nodes(tree.nodes, tree.revision, arena)
      root = remapped[tree.root.index.to_i32]
      inner_ref = remapped[inner_begin.ref.index.to_i32]
      nodes = nodes.map do |node|
        next node unless node.ref == inner_ref
        borrowed_span = AdamasV2::SourceSpan.new(tree.revision, node.span.start_byte, outer_end.end_byte)
        AdamasV2::SyntaxNode.new(
          node.ref,
          node.kind,
          borrowed_span,
          node.name,
          node.value,
          node.children,
          node.call_form,
          node.name_span,
          node.path_is_absolute,
          node.is_struct,
          node.is_abstract,
          node.visibility,
          outer_end,
          node.integer_literal,
          node.block_parameters,
          node.header_span
        )
      end

      error = expect_raises(ArgumentError) do
        AdamasV2::SyntaxTree.new(tree.revision, arena, root, nodes)
      end
      error.message.should eq("BeginExpression requires one body and exact begin/end delimiters")
    end

    it "rejects a Return whose value subtree was pruned while its old extent remains" do
      source = <<-CRYSTAL
      class BeginRescueReturnExtentProbe
        def run
          begin
            work
          rescue problem: Fault::Primary
            return problem
          end
        end
      end
      CRYSTAL
      tree = begin_rescue_owner_parsed_tree(source, "return-value-extent")
      return_node = tree.nodes.find(&.kind.return?).not_nil!
      return_node.children.size.should eq(1)
      removed = Set(Int32).new
      removed << return_node.children.first.index.to_i32
      arena = AdamasV2::ArenaId.create(tree.revision, "return-value-pruned-tree")
      nodes, remapped = begin_rescue_owner_rebase_nodes(tree.nodes, tree.revision, arena, removed)
      root = remapped[tree.root.index.to_i32]
      pruned_return = nodes.find(&.kind.return?).not_nil!
      pruned_return.children.should be_empty
      pruned_return.span.start_byte.should eq(return_node.span.start_byte)
      pruned_return.span.end_byte.should eq(return_node.span.end_byte)
      expect_raises(ArgumentError) do
        AdamasV2::SyntaxTree.new(tree.revision, arena, root, nodes)
      end
    end

    it "rejects a RescueTypeList tag nested under a Return expression value" do
      source = <<-CRYSTAL
      class BeginRescueNestedTypeTagProbe
        def run
          begin
            work
          rescue problem: Fault::Primary
            return Fault
          end
        end
      end
      CRYSTAL
      tree = begin_rescue_owner_parsed_tree(source, "nested-return-type-tag")
      return_node = tree.nodes.find(&.kind.return?).not_nil!
      return_node.children.size.should eq(1)
      value_node = tree.resolve(return_node.children.first)
      value_node.kind.path?.should be_true

      arena = AdamasV2::ArenaId.create(tree.revision, "nested-return-type-tag-tree")
      references = {} of Int32 => AdamasV2::NodeRef
      tree.nodes.each_with_index do |node, index|
        references[node.ref.index.to_i32] = AdamasV2::NodeRef.new(arena, index.to_i64)
      end
      type_list_ref = AdamasV2::NodeRef.new(arena, tree.nodes.size.to_i64)
      nodes = tree.nodes.map do |node|
        children = node.children.map do |child|
          if node.ref == return_node.ref && child == value_node.ref
            type_list_ref
          else
            references[child.index.to_i32]
          end
        end
        AdamasV2::SyntaxNode.new(
          references[node.ref.index.to_i32],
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
      nodes << AdamasV2::SyntaxNode.new(
        type_list_ref,
        AdamasV2::SyntaxNodeKind::RescueTypeList,
        value_node.span,
        nil,
        nil,
        [references[value_node.ref.index.to_i32]]
      )
      root = references[tree.root.index.to_i32]
      owner = ExceptionHandlerOwnershipValidator.new(
        tree.revision,
        nodes,
        root,
        ExceptionHandlerSourceIndex.new(tree.revision)
      )

      owner.first_unadmitted.should_not be_nil
      expect_raises(ArgumentError) { owner.validate_ownership!(begin_rescue_owner_parent_index(nodes)) }
    end

    it "rejects a RescueTypeList tag nested in the protected expression" do
      source = <<-CRYSTAL
      class BeginRescueProtectedTypeTagProbe
        def run
          begin
            Fault.work
          rescue problem: Fault::Primary
            return problem
          end
        end
      end
      CRYSTAL
      tree = begin_rescue_owner_parsed_tree(source, "protected-expression-type-tag")
      begin_node = tree.nodes.find { |node| node.kind.to_s == "ExceptionHandler" }.not_nil!
      protected_call = tree.resolve(begin_node.children.first)
      protected_call.kind.call?.should be_true
      receiver = tree.resolve(protected_call.children.first)
      receiver.kind.path?.should be_true

      arena = AdamasV2::ArenaId.create(tree.revision, "protected-expression-type-tag-tree")
      references = {} of Int32 => AdamasV2::NodeRef
      tree.nodes.each_with_index do |node, index|
        references[node.ref.index.to_i32] = AdamasV2::NodeRef.new(arena, index.to_i64)
      end
      type_list_ref = AdamasV2::NodeRef.new(arena, tree.nodes.size.to_i64)
      nodes = tree.nodes.map do |node|
        children = node.children.map do |child|
          if node.ref == protected_call.ref && child == receiver.ref
            type_list_ref
          else
            references[child.index.to_i32]
          end
        end
        AdamasV2::SyntaxNode.new(
          references[node.ref.index.to_i32],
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
      nodes << AdamasV2::SyntaxNode.new(
        type_list_ref,
        AdamasV2::SyntaxNodeKind::RescueTypeList,
        receiver.span,
        nil,
        nil,
        [references[receiver.ref.index.to_i32]]
      )
      owner = ExceptionHandlerOwnershipValidator.new(
        tree.revision,
        nodes,
        references[tree.root.index.to_i32],
        ExceptionHandlerSourceIndex.new(tree.revision)
      )

      owner.first_unadmitted.should_not be_nil
      expect_raises(ArgumentError) { owner.validate_ownership!(begin_rescue_owner_parent_index(nodes)) }
    end

    it "requires a real statement separator after begin in the source-backed family" do
      source = <<-CRYSTAL
      class BeginRescueSeparatorProbe
        def run
          begin
            work
          rescue problem: Fault::Primary
            return problem
          end
        end
      end
      CRYSTAL
      tree = begin_rescue_owner_parsed_tree(source, "separator-original")
      offset = source.byte_index("begin\n").not_nil!
      changed_source = source.byte_slice(0, offset) + "begin " +
                       source.byte_slice(offset + "begin\n".bytesize, source.bytesize - offset - "begin\n".bytesize)
      revision = begin_rescue_owner_revision(changed_source, "separator-horizontal-only")
      arena = AdamasV2::ArenaId.create(revision, "separator-mutated-tree")
      nodes, remapped = begin_rescue_owner_rebase_nodes(tree.nodes, revision, arena)
      root = remapped[tree.root.index.to_i32]
      owner = ExceptionHandlerOwnershipValidator.new(
        revision,
        nodes,
        root,
        ExceptionHandlerSourceIndex.new(revision)
      )

      owner.first_unadmitted.should_not be_nil
      expect_raises(ArgumentError) { owner.validate_ownership!(begin_rescue_owner_parent_index(nodes)) }
    end
  end
end
